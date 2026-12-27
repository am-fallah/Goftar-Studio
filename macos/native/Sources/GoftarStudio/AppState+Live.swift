// The recording clock, waveform and inference cursor advance only when audio
// has reached the journal. Editing an unrelated project cannot save a take.
import Foundation
import AppKit
import GoftarKit

enum TakeAction: String, Identifiable {
    case discard, newRecording, startRecording
    var id: String { rawValue }
}

@MainActor
final class LiveTakeSession {
    let id = UUID()
    var captureID = UUID()
    var input: RecordingInput?
    var options: RecordingSettings?
    var count = 0
    var readPosition = 0
    var sessionReady = false
    var modelFailed = false
    var checkpointFailed = false
    var observing: Task<Void, Never>?
    var draining: Task<Void, Never>?
    var detecting: Task<Void, Never>?
    var project: Project?
    var file: URL { AppPaths.mediaDir.appendingPathComponent("take-\(id.uuidString).wav") }
}

extension AppState {
    var liveProject: Project? {
        guard liveStatus == .completed else { return nil }
        if let id = liveSavedProjectID { return projects.first { $0.id == id } ?? take.project }
        return take.project
    }

    var hasPendingTake: Bool {
        (liveStatus == .completed || liveStatus == .nosignal) && liveSavedProjectID == nil && take.project != nil
    }

    var outputProject: Project? { screen == .live ? liveProject : selectedProject }

    var liveWordCounts: (committed: Int, provisional: Int) {
        if let p = liveProject { return (p.wordCount, 0) }
        func count(_ words: [AsrWord]) -> Int {
            words.reduce(into: 0) { n, w in
                if !w.isBreakToken && !w.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { n += 1 }
            }
        }
        return (count(liveCommitted), count(livePartial))
    }

    func resetLiveState() {
        guard !liveStatus.isActive, !hasPendingTake, !liveSaving else { return }
        capture.stop()
        take.observing?.cancel()
        take.draining?.cancel()
        take.detecting?.cancel()
        take = LiveTakeSession()
        liveWaveform = .empty
        liveCommitted = []
        livePartial = []
        liveElapsed = 0
        liveError = nil
        liveStorageError = nil
        liveSavedProjectID = nil
        liveDetectedLanguage = nil
        liveStatus = .ready
    }

    func languageChoices() -> [(id: String, label: String)] {
        var items: [(id: String, label: String)] = [("auto", t("live.auto"))]
        var seen = Set<String>()
        let models = installedModels.compactMap(\.model).sorted { $0.id == "fa" && $1.id != "fa" }
        for lang in models.flatMap(\.langs) where seen.insert(lang.code).inserted {
            let label = lang.code == "fa" ? "فارسی" : lang.code == "en" ? "English" : (isRTL ? lang.native : lang.en)
            items.append((lang.code, label))
        }
        return items
    }

    func pickModel(forLanguage language: String) -> String {
        if language == "fa" && installedModels.contains(where: { $0.id == "fa" }) { return "fa" }
        return installedModels.first(where: { m in m.model?.langs.contains(where: { $0.code == language }) == true })?.id
            ?? installedModels.first?.id ?? settings.lastModel
    }

    func beginNewLiveRecording() {
        guard !liveStatus.isActive, !liveSaving, !modelsInTransition, !showRecovery, !scanningRecovery else { return }
        if hasPendingTake {
            pendingTakeAction = .startRecording
            return
        }
        resetLiveState()
        liveStatus = .starting
        Task { await startCapture(resuming: false) }
    }

    private func prepareRecording(language: String) async throws {
        let current = take
        let fallback = installedModels.first(where: { $0.id == settings.lastModel }) ?? installedModels.first
        let model = language == "auto" ? fallback?.id ?? "fa" : pickModel(forLanguage: language)
        current.options = RecordingSettings(
            requestedLanguage: language,
            candidates: languageCandidates(for: model, preferred: settings.preferredLanguages),
            language: language == "auto" ? fallback?.model?.langs.first?.code ?? "fa" : language,
            model: model, quality: liveQuality, lowCPU: settings.liveLowCpu, cues: settings.cueSettings)
        if language != "auto" { try await startSession(language: language) }
        guard let options = current.options else { throw RecordingIssue.unavailable }
        let id = current.id
        let journal = try await Task.detached(priority: .userInitiated) {
            try RecordingJournal.create(id: id, settings: options)
        }.value
        let input = RecordingInput(journal: journal)
        current.input = input
        let stream = input.updates
        current.observing = Task { [weak self, weak current] in
            for await update in stream {
                guard let self, let current, current === self.take else { break }
                self.receive(update)
            }
        }
    }

    private func startSession(language: String) async throws {
        let current = take
        guard var options = current.options else { throw RecordingIssue.unavailable }
        let model = pickModel(forLanguage: language)
        guard installedModels.contains(where: { $0.id == model && $0.model?.langs.contains(where: { $0.code == language }) == true }) else {
            throw EngineError(t("media.missingModel"))
        }
        options.model = model
        options.language = try await engine.liveStart(modelId: model, language: language,
                                                      beam: options.quality.beam, lowCpu: options.lowCPU)
        guard current === take, !Task.isCancelled else { throw CancellationError() }
        current.options = options
        current.sessionReady = true
        engineLoaded = engine.loadedModelIDs()
    }

    private func startCapture(resuming: Bool) async {
        let current = take
        let id = UUID()
        current.captureID = id
        refreshInputDevices()
        do {
            if !resuming { try await prepareRecording(language: liveLanguageOption) }
            guard current === take, current.captureID == id, let input = current.input else { return }
            input.activate(id)
            try await capture.start(
                deviceUID: settings.inputDeviceUID,
                onChunk: { input.submit($0, id: id) },
                onError: { input.interrupt($0, id: id) }
            )
            if current === take, current.captureID == id, liveStatus == .starting { liveStatus = .listening }
        } catch {
            guard current === take, current.captureID == id else { return }
            capture.stop()
            liveError = error.localizedDescription
            if resuming {
                current.input?.pause()
                liveStatus = .paused
                return
            }
            current.input?.finish()
            await current.observing?.value
            if current.count > 0 {
                liveStatus = .processing
                await finishLive()
                return
            }
            await engine.liveCancel()
            engineLoaded = await engine.trimIdleModels()
            current.sessionReady = false
            await removeEmptyJournal()
            if case AudioError.microphoneDenied = error { liveStatus = .denied } else { liveStatus = .error }
        }
    }

    private func removeEmptyJournal() async {
        guard let journal = take.input?.journal else { return }
        await Task.detached { [projectStore] in
            if (try? journal.sampleCount()) == 0 { try? journal.discard(store: projectStore) }
        }.value
        take.input = nil
    }

    private func receive(_ update: RecordingInput.Update) {
        if update.count > take.count {
            take.count = update.count
            liveElapsed = Double(update.count) / 16_000
            liveWaveform = update.waveform
            if take.sessionReady { drainLive() }
            else if update.count >= 48_000 { startAutoDetect() }
        }
        if let issue = update.issue {
            liveError = issue.localizedDescription
            if liveStatus == .starting || liveStatus == .listening || liveStatus == .paused {
                finishCapture()
            }
        }
    }

    private func startAutoDetect() {
        let current = take
        guard !current.sessionReady, current.detecting == nil, !current.modelFailed,
              let options = current.options, options.requestedLanguage == "auto",
              let journal = current.input?.journal else { return }
        let source = journal.source(through: current.count)
        current.detecting = Task { [weak self] in
            defer { current.detecting = nil }
            guard let self else { return }
            do {
                let sample = try await Task.detached { try source.read(0..<min(source.count, 48_000)) }.value
                let detection = try? await engine.detectLanguage(pcm: sample, candidates: options.candidates)
                guard !Task.isCancelled, self.take === current else { return }
                try await startSession(language: detection?.language ?? options.language)
                liveDetectedLanguage = detection?.language
                current.options?.detected = detection?.language
                if let resolved = current.options {
                    do { try await Task.detached { try journal.update(resolved) }.value }
                    catch { liveStorageError = t("recording.checkpoint") }
                }
                // The cursor is still at zero. No copy of the pre-roll is required.
                drainLive()
            } catch {
                current.modelFailed = true
                liveError = error.localizedDescription
            }
        }
    }

    private func applyLive(_ events: [LiveEvent]) async {
        guard !events.isEmpty else { return }
        // Provisional words never enter the recovery log. Avoid copying and
        // re-segmenting the complete transcript on a partial-only update.
        guard events.contains(where: { $0.isCommit || $0.isReplace }) else {
            if let last = events.last(where: \.isPartial) { livePartial = (last.open ?? []) + (last.tail ?? []) }
            return
        }
        _ = AsrEngine.applyLiveEvents(events, committed: &liveCommitted, partial: &livePartial)
        guard !take.checkpointFailed, let journal = take.input?.journal else { return }
        do {
            try await Task.detached(priority: .userInitiated) { try journal.checkpoint(events) }.value
        } catch {
            take.checkpointFailed = true
            liveStorageError = t("recording.checkpoint")
        }
    }

    private func drainLive() {
        let current = take
        guard current.sessionReady, !current.modelFailed, current.draining == nil,
              current.readPosition < current.count, let journal = current.input?.journal else { return }
        current.draining = Task { [weak self] in
            defer { current.draining = nil }
            guard let self else { return }
            while current.readPosition < current.count, !Task.isCancelled {
                let end = min(current.readPosition + 16_000, current.count)
                do {
                    let events = try await engine.livePush(source: journal.source(through: end),
                                                           range: current.readPosition..<end)
                    guard self.take === current else { return }
                    current.readPosition = end
                    await applyLive(events)
                } catch {
                    current.modelFailed = true
                    liveError = error.localizedDescription
                    return
                }
            }
        }
    }

    func pauseLive() {
        guard liveStatus == .listening else { return }
        take.captureID = UUID()
        take.input?.pause()
        capture.stop()
        liveStatus = .paused
    }

    func resumeLive() {
        guard liveStatus == .paused else { return }
        liveStatus = .starting
        if !take.modelFailed { liveError = nil }
        Task { await startCapture(resuming: true) }
    }

    func stopLive() {
        guard liveStatus == .listening || liveStatus == .paused else { return }
        finishCapture()
    }

    private func finishCapture() {
        take.captureID = UUID()
        liveStatus = .processing
        take.input?.finish()
        capture.stop()
        Task { await finishLive() }
    }

    private func finishLive() async {
        let current = take
        // Wait for the writer's final fence, then drain every remaining sample
        // before asking TinyASR to refine the final open sentence.
        await current.observing?.value
        if !current.sessionReady && current.count >= 8_000 { startAutoDetect() }
        await current.detecting?.value
        drainLive()
        await current.draining?.value
        if current.sessionReady {
            do { await applyLive(try await engine.liveFinish()) }
            catch {
                current.modelFailed = true
                liveError = error.localizedDescription
                await engine.liveCancel()
            }
        }
        current.sessionReady = false
        engineLoaded = await engine.trimIdleModels()
        livePartial = []
        guard current.count > 0, let journal = current.input?.journal, var options = current.options else {
            await removeEmptyJournal()
            liveStatus = liveError == nil ? .nosignal : .error
            return
        }

        let source = journal.source(through: current.count)
        liveElapsed = source.duration
        options.refined = !current.modelFailed && current.readPosition == current.count
        current.options = options
        let words = liveCommitted
        let result = await Task.detached(priority: .userInitiated) { [options] in
            let metadataOK = (try? journal.update(options)) != nil
            let overview = (try? WaveformSnapshot.overview(source)) ?? .empty
            return (overview, segmentsFromWords(words), metadataOK)
        }.value
        if !result.2 { liveStorageError = t("recording.checkpoint") }
        liveWaveform = result.0
        current.project = recordingProject(journal: journal, options: options, duration: source.duration, segments: result.1)
        do { try await Task.detached(priority: .userInitiated) { try journal.prepareWAV() }.value }
        catch { liveStorageError = t("live.writeError") }
        liveStatus = current.count < 8_000 && liveError == nil ? .nosignal : .completed
    }

    func recordingProject(journal: RecordingJournal, options: RecordingSettings,
                          duration: Double, segments: [Segment]) -> Project {
        let df = DateFormatter()
        df.locale = Locale(identifier: settings.uiLanguage.localeIdentifier)
        df.dateFormat = isRTL ? "d MMM، HH:mm" : "MMM d, HH:mm"
        let name = t("live.projectName", ["time": df.string(from: options.started)])
        return Project(
            id: journal.projectID, name: name, createdAt: options.started, updatedAt: Date(),
            kind: .recording, sourceName: name + ".wav", mediaPath: journal.mediaURL.path, duration: duration,
            language: LanguageInfo(asr: options.language, detected: options.detected),
            modelId: options.model, quality: options.quality, refined: options.refined,
            segments: segments, cueSettings: options.cues, status: .ready, snippet: makeSnippet(segments)
        )
    }

    @discardableResult
    func saveLiveTake() async -> String? {
        guard liveStatus == .completed || liveStatus == .nosignal, !liveSaving else { return nil }
        if let id = liveSavedProjectID { return id }
        guard var project = take.project, let journal = take.input?.journal else { return nil }
        liveSaving = true
        defer { liveSaving = false }
        do {
            project.updatedAt = Date()
            try await Task.detached(priority: .userInitiated) { [projectStore, project] in
                try journal.save(project, store: projectStore)
            }.value
            take.project = project
            take.input = nil
            liveStorageError = nil
            liveSavedProjectID = project.id
            liveStatus = .completed
            refreshProjects()
            return project.id
        } catch {
            liveStorageError = t(error is ProjectStoreError ? "live.saveError" : "live.writeError")
            return nil
        }
    }

    func openLiveInStudio() async {
        guard let id = await saveLiveTake() else { return }
        openProject(id)
    }

    func newTake() {
        guard !liveStatus.isActive, !liveSaving else { return }
        if hasPendingTake { pendingTakeAction = .newRecording } else { resetLiveState() }
    }

    func resolveTakeAction(_ action: TakeAction, save: Bool) async {
        guard hasPendingTake, !liveSaving else { return }
        if save {
            guard await saveLiveTake() != nil else { return }
            resetLiveState()
        } else if !discardLiveTake() {
            return
        }
        if action == .startRecording { beginNewLiveRecording() }
    }

    @discardableResult
    func discardLiveTake() -> Bool {
        guard hasPendingTake, !liveSaving else { return false }
        guard let journal = take.input?.journal else { return false }
        do {
            try journal.discard(store: projectStore)
            take.input = nil
            take.project = nil
            resetLiveState()
            return true
        } catch {
            liveStorageError = error.localizedDescription
            return false
        }
    }

    #if GOFTAR_REVIEW
    // No microphone access or permission requests on these fixture paths.
    func startFixture(language: String) async throws {
        guard !hasPendingTake, !liveStatus.isActive, !liveSaving, !showRecovery else { throw EngineError("Unresolved take") }
        resetLiveState()
        liveLanguageOption = language
        liveStatus = .starting
        try await prepareRecording(language: language)
        take.input?.activate(take.captureID)
        liveStatus = .listening
    }

    @discardableResult
    func pushFixture(_ samples: [Float]) -> Bool {
        take.input?.submit(samples, id: take.captureID) ?? false
    }

    func feedMeasuredFixture(_ samples: [Float]) async throws {
        guard let input = take.input else { throw EngineError("No recording") }
        for start in stride(from: 0, to: samples.count, by: 1600) {
            let frame = Array(samples[start..<min(start + 1600, samples.count)])
            guard pushFixture(frame) else { throw EngineError("Fixture admission failed") }
            let expected = await input.written()
            while take.count < expected && liveStatus == .listening { await Task.yield() }
            await take.draining?.value
        }
    }

    func fixturePCMMatches(_ samples: [Float]) -> Bool {
        guard let journal = take.input?.journal, take.count == samples.count else { return false }
        let source = journal.source(through: take.count)
        for start in stride(from: 0, to: source.count, by: 16_000) {
            let range = start..<min(source.count, start + 16_000)
            guard let actual = try? source.read(range), actual.elementsEqual(samples[range]) else { return false }
        }
        return true
    }

    func resumeFixture() {
        guard liveStatus == .paused else { return }
        take.input?.activate(take.captureID)
        liveStatus = .listening
    }

    func interruptFixture(_ reason: String) { take.input?.interrupt(reason, id: take.captureID) }
    #endif
}
