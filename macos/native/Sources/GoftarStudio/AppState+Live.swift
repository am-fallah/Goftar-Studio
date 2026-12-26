// A take owns its captured PCM, inference tasks and pending file. The editor's
// selected project and its debounce timer are intentionally independent.
import Foundation
import AppKit
import GoftarKit

enum TakeAction: String, Identifiable {
    case discard, newRecording, startRecording
    var id: String { rawValue }
}

@MainActor
final class LiveTakeSession {
    var captureID = UUID()
    var pcm: [Float] = []
    var pending: [[Float]] = []
    var meter = WaveformLevels()
    var sessionReady = false
    var model = "fa"
    var language = "fa"
    var modelFailed = false
    var draining: Task<Void, Never>?
    var detecting: Task<Void, Never>?
    var project: Project?
    var file = AppPaths.mediaDir.appendingPathComponent("take-\(UUID().uuidString).wav")
}

extension AppState {
    var liveProject: Project? {
        guard liveStatus == .completed else { return nil }
        if let id = liveSavedProjectID { return projects.first { $0.id == id } ?? take.project }
        return take.project
    }

    var hasPendingTake: Bool {
        liveStatus == .completed && liveSavedProjectID == nil && take.project != nil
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
        guard !hasPendingTake, !liveSaving else { return }
        capture.stop()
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
        guard !liveStatus.isActive, !liveSaving, !modelsInTransition else { return }
        if hasPendingTake {
            pendingTakeAction = .startRecording
            return
        }
        resetLiveState()
        liveStatus = .starting
        Task { await startCapture(resuming: false) }
    }

    private func startSession(language: String) async throws {
        let model = pickModel(forLanguage: language)
        guard installedModels.contains(where: { m in m.id == model && m.model?.langs.contains(where: { $0.code == language }) == true }) else {
            throw EngineError(t("media.missingModel"))
        }
        let current = take
        current.model = model
        current.language = language
        let resolved = try await engine.liveStart(modelId: model, language: language, beam: liveQuality.beam, lowCpu: settings.liveLowCpu)
        guard current === take, !Task.isCancelled else { throw CancellationError() }
        current.language = resolved
        current.sessionReady = true
        engineLoaded = engine.loadedModelIDs()
    }

    private func startCapture(resuming: Bool) async {
        let current = take
        let id = UUID()
        current.captureID = id
        refreshInputDevices()
        do {
            if !resuming, liveLanguageOption != "auto" { try await startSession(language: liveLanguageOption) }
            guard current === take, id == current.captureID else { return }
            try await capture.start(
                deviceUID: settings.inputDeviceUID,
                onChunk: { [weak self] chunk in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.take.captureID == id else { return }
                        self.handleLiveChunk(chunk)
                    }
                },
                onError: { [weak self] message in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.take.captureID == id else { return }
                        self.handleCaptureFailure(message)
                    }
                }
            )
            if current === take, current.captureID == id, liveStatus == .starting { liveStatus = .listening }
        } catch {
            guard current === take, current.captureID == id else { return }
            capture.stop()
            if resuming && !current.pcm.isEmpty {
                liveError = error.localizedDescription
                liveStatus = .paused
                return
            }
            await engine.liveCancel()
            engineLoaded = await engine.trimIdleModels()
            current.sessionReady = false
            liveError = error.localizedDescription
            if case AudioError.microphoneDenied = error { liveStatus = .denied } else { liveStatus = .error }
        }
    }

    private func handleCaptureFailure(_ message: String) {
        guard liveStatus == .starting || liveStatus == .listening || liveStatus == .paused else { return }
        liveError = message
        finishCapture()
    }

    private func handleLiveChunk(_ chunk: [Float]) {
        guard (liveStatus == .listening || liveStatus == .starting), !chunk.isEmpty else { return }
        take.pcm.append(contentsOf: chunk)
        liveElapsed = Double(take.pcm.count) / 16_000
        take.meter.ingest(samples: chunk, barSamples: WaveformLevels.liveWindow)
        liveWaveform = take.meter.snapshot
        if take.sessionReady {
            take.pending.append(chunk)
            drainLive()
        } else if take.pcm.count >= 48_000 {
            startAutoDetect()
        }
    }

    private func startAutoDetect() {
        guard !take.sessionReady, take.detecting == nil, !take.modelFailed else { return }
        let current = take
        let sample = Array(current.pcm.prefix(480_000))
        let candidate = installedModels.first(where: { $0.id == settings.lastModel }) ?? installedModels.first
        let candidates = languageCandidates(for: candidate?.id ?? "fa", preferred: settings.preferredLanguages)
        current.detecting = Task { [weak self] in
            defer { current.detecting = nil }
            guard let self else { return }
            let detection = try? await engine.detectLanguage(pcm: sample, candidates: candidates)
            guard !Task.isCancelled, self.take === current else { return }
            let language = detection?.language ?? candidate?.model?.langs.first?.code ?? "fa"
            do {
                try await startSession(language: language)
                liveDetectedLanguage = detection?.language
                // Include every sample that arrived while identification ran.
                current.pending.append(current.pcm)
                drainLive()
            } catch {
                current.modelFailed = true
                liveError = error.localizedDescription
            }
        }
    }

    private func applyLive(_ events: [LiveEvent]) {
        guard !events.isEmpty else { return }
        _ = AsrEngine.applyLiveEvents(events, committed: &liveCommitted, partial: &livePartial)
    }

    private func drainLive() {
        guard take.draining == nil else { return }
        let current = take
        current.draining = Task { [weak self] in
            defer { current.draining = nil }
            guard let self else { return }
            while !current.pending.isEmpty, !Task.isCancelled {
                let chunk = current.pending.removeFirst()
                do {
                    let events = try await engine.livePush(chunk)
                    guard self.take === current else { return }
                    applyLive(events)
                } catch {
                    current.modelFailed = true
                    liveError = error.localizedDescription
                }
            }
        }
    }

    func pauseLive() {
        guard liveStatus == .listening else { return }
        take.captureID = UUID()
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
        capture.stop()
        liveStatus = .processing
        Task { await finishLive() }
    }

    private func finishLive() async {
        let current = take
        if !current.sessionReady && liveLanguageOption == "auto" && current.pcm.count >= 8_000 {
            // Short auto-language takes may end before the three-second trigger.
            startAutoDetect()
        }
        await current.detecting?.value
        await current.draining?.value
        if current.sessionReady {
            do {
                let events = try await engine.liveFinish()
                applyLive(events)
            } catch {
                current.modelFailed = true
                liveError = error.localizedDescription
            }
        }
        current.sessionReady = false
        engineLoaded = await engine.trimIdleModels()
        livePartial = []
        liveElapsed = Double(current.pcm.count) / 16_000
        guard current.pcm.count >= 8_000 else {
            liveStatus = liveError == nil ? .nosignal : .error
            return
        }

        let segments = segmentsFromWords(liveCommitted)
        let stamp = Date()
        let df = DateFormatter()
        df.locale = Locale(identifier: settings.uiLanguage.localeIdentifier)
        df.dateFormat = isRTL ? "d MMM، HH:mm" : "MMM d, HH:mm"
        let name = t("live.projectName", ["time": df.string(from: stamp)])
        let project = Project(
            name: name, createdAt: stamp, updatedAt: stamp, kind: .recording, sourceName: name + ".wav",
            sourcePath: nil, mediaPath: current.file.path, duration: liveElapsed,
            language: LanguageInfo(asr: current.language, detected: liveDetectedLanguage, confidence: nil),
            modelId: current.model, quality: liveQuality, refined: !current.modelFailed,
            offset: 0, segments: segments, cues: nil, cueSettings: settings.cueSettings,
            status: .ready, snippet: makeSnippet(segments)
        )
        let source = PCMSource(samples: current.pcm)
        liveWaveform = await Task.detached { (try? WaveformSnapshot.overview(source)) ?? .empty }.value
        current.project = project
        do { try await ensureTakeFile() }
        catch { liveStorageError = t("live.writeError") }
        liveStatus = .completed
    }

    private func ensureTakeFile() async throws {
        let url = take.file
        let samples = take.pcm
        guard !samples.isEmpty else { throw AudioError.storage }
        try await Task.detached(priority: .userInitiated) {
            try AppPaths.ensure()
            let size = 44 + samples.count * 2
            // URL can cache a missing or previously occupied destination.
            // Query the file system after each atomic rename, including a retry.
            func complete() -> Bool {
                guard let info = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
                return info[.type] as? FileAttributeType == .typeRegular && (info[.size] as? NSNumber)?.intValue == size
            }
            if complete() { return }
            try WAVWriter.write(samples: samples, to: url)
            guard complete() else { throw AudioError.storage }
        }.value
    }

    @discardableResult
    func saveLiveTake() async -> String? {
        guard liveStatus == .completed, !liveSaving else { return nil }
        if let id = liveSavedProjectID { return id }
        guard var project = take.project else { return nil }
        liveSaving = true
        defer { liveSaving = false }
        do {
            try await ensureTakeFile()
            project.updatedAt = Date()
            let value = project
            try await Task.detached(priority: .userInitiated) { [projectStore] in try projectStore.save(value) }.value
            // Only a completed SQLite transaction is a save. Retain the PCM and
            // the same project ID on every failure so retry cannot duplicate it.
            take.project = project
            take.pcm.removeAll()
            liveStorageError = nil
            liveSavedProjectID = project.id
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
        let url = take.file.standardizedFileURL
        guard url.deletingLastPathComponent().path == AppPaths.mediaDir.standardizedFileURL.path,
              !projects.contains(where: { $0.mediaPath == url.path }) else { return false }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let info = try FileManager.default.attributesOfItem(atPath: url.path)
                guard info[.type] as? FileAttributeType == .typeRegular else { throw AudioError.storage }
                try FileManager.default.removeItem(at: url)
            }
            take.project = nil
            resetLiveState()
            return true
        } catch {
            liveStorageError = error.localizedDescription
            return false
        }
    }

    #if GOFTAR_REVIEW
    // Route fixture PCM through the actual live session and state transitions.
    // These entry points cannot request permission or activate a microphone.
    func startFixture(language: String) async throws {
        guard !hasPendingTake, !liveStatus.isActive, !liveSaving else { throw EngineError("Unresolved take") }
        resetLiveState()
        liveLanguageOption = language
        liveStatus = .starting
        if language != "auto" { try await startSession(language: language) }
        liveStatus = .listening
    }

    func pushFixture(_ samples: [Float]) { handleLiveChunk(samples) }
    func resumeFixture() { if liveStatus == .paused { liveStatus = .listening } }
    func interruptFixture(_ reason: String) { handleCaptureFailure(reason) }
    #endif
}
