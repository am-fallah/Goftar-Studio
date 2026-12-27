// An interrupted take is resolved only by a successful Library transaction or
// a confirmed discard. Export, cancellation and postponement leave it intact.
import Foundation
import AppKit
import GoftarKit
import UniformTypeIdentifiers

enum RecoveryWork: String {
    case recover = "recovery.working"
    case reprocess = "recovery.processing"
    case export = "recovery.exporting"
    case discard = "live.discard"
}

extension AppState {
    func discoverRecordings() async {
        guard !scanningRecovery, !showRecovery, !liveStatus.isActive, !hasPendingTake else { return }
        scanningRecovery = true
        defer { scanningRecovery = false }
        do {
            let result = try await Task.detached(priority: .userInitiated) { [projectStore] in
                try RecordingJournal.interrupted(store: projectStore)
            }.value
            recoveries = result.items
            recoveryNotice = nil
            recoveryError = nil
            postponedRecovery = result.unreadable
            if result.unreadable { errorMessage = t("recovery.unavailable") }
            showRecovery = !recoveries.isEmpty
        } catch {
            postponedRecovery = true
            errorMessage = t("recovery.unavailable")
        }
    }

    func postponeRecordings() {
        guard recoveryWork == nil else { return }
        postponedRecovery = true
        showRecovery = false
        recoveries.removeAll() // release leases, keep all audio and checkpoints
    }

    func chooseRecoveredAudioDestination() {
        guard recoveryWork == nil, let recording = recoveries.first else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = t("recovery.exportName") + ".wav"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await resolveRecovery(recording.id, .export, destination: url) }
    }

    func resolveRecovery(_ id: UUID, _ action: RecoveryWork, destination: URL? = nil) async {
        guard recoveryWork == nil, let item = recoveries.first, item.id == id else { return }
        recoveryWork = action
        recoveryError = nil
        recoveryNotice = nil
        defer { recoveryWork = nil }
        let journal = item.journal
        do {
            switch action {
            case .export:
                guard let destination else { return }
                try await Task.detached(priority: .userInitiated) { try journal.export(to: destination) }.value
                recoveryNotice = t("recovery.exported")
                return
            case .discard:
                try await Task.detached { [projectStore] in try journal.discard(store: projectStore) }.value
            case .recover, .reprocess:
                let project: Project
                if action == .reprocess {
                    guard !modelsInTransition, !liveStatus.isActive, !queueProcessing, activeJobCount == 0 else {
                        throw EngineError(t("recovery.wait"))
                    }
                    project = try await reprocessRecording(item)
                } else {
                    let segments: [Segment]
                    do {
                        segments = try await Task.detached {
                            segmentsFromWords(try journal.committedWords())
                        }.value
                    } catch { throw EngineError(t("recovery.invalidText")) }
                    project = recordingProject(journal: journal, options: item.settings,
                                               duration: item.source.duration, segments: segments)
                }
                try await Task.detached(priority: .userInitiated) { [projectStore] in
                    try journal.save(project, store: projectStore)
                }.value
                refreshProjects()
                showToast(t("recovery.recovered"))
                if recoveries.count == 1 { openProject(project.id) }
            }
            recoveries.removeFirst()
            showRecovery = !recoveries.isEmpty
        } catch is CancellationError {
            // The original journal is still the authoritative take.
        } catch {
            recoveryError = error is ProjectStoreError ? t("live.saveError") : error.localizedDescription
        }
    }

    private func reprocessRecording(_ item: InterruptedRecording) async throws -> Project {
        let token = CancelToken()
        recoveryToken = token
        defer { recoveryToken = nil }
        var options = item.settings
        do {
            if options.requestedLanguage == "auto", options.detected == nil {
                let sample = try await Task.detached {
                    try item.source.read(0..<min(item.source.count, 48_000))
                }.value
                if let guess = try? await engine.detectLanguage(pcm: sample, candidates: options.candidates) {
                    options.language = guess.language
                    options.detected = guess.language
                    options.model = pickModel(forLanguage: guess.language)
                }
            }
            guard installedModel(options.model) != nil else { throw EngineError(t("recovery.missingModel")) }
            let result = try await engine.transcribeFile(modelId: options.model, language: options.language,
                                                         beam: options.quality.beam, source: item.source, token: token)
            options.language = result.language
            options.refined = true
            engineLoaded = await engine.trimIdleModels()
            if token.isCancelled { throw CancellationError() }
            return recordingProject(journal: item.journal, options: options,
                                    duration: item.source.duration, segments: result.segments)
        } catch {
            engineLoaded = await engine.trimIdleModels()
            throw error
        }
    }
}
