// Isolated test process. All audio comes from an immutable public test fixture.
// Only the Python parent terminates this process, after verifying the PID.
import AppKit
import GoftarKit
import CryptoKit
import Darwin

@MainActor @main
struct RecordingChecks {
    static func main() {
        let host = NSApplication.shared
        host.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        host.run()
    }

    static func check(_ ok: Bool, _ label: String) throws {
        if !ok { throw EngineError(label) }
    }

    static func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while !condition() {
            if ContinuousClock.now >= deadline { throw EngineError("Timeout") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func run() async throws {
        guard AppPaths.hasExplicitSupportPath, AppPaths.supportDir.lastPathComponent.hasPrefix("gui-recording-"),
              FileManager.default.fileExists(atPath: AppPaths.supportDir.appendingPathComponent("disposable").path),
              let fixture = ProcessInfo.processInfo.environment["GOFTAR_TEST_FA_WAV"] else { throw EngineError("Isolation") }
        let app = AppState()
        try await until { !app.modelsProvisioning }
        try check(app.liveStatus == .ready && app.take.input == nil, "No automatic capture")
        let audio = try await AudioDecoder.decode(url: URL(fileURLWithPath: fixture))
        let sample = try audio.pcm.read(0..<audio.pcm.count)
        try check(sample.count == 105_600, "Expected 6.6 s fixture")
        let mode = CommandLine.arguments[1]
        switch mode {
        case "recording", "paused", "stopping", "completed", "committed", "auto":
            try await produce(app, sample, stage: mode)
        case "converting": try await convert(sample)
        case "recover", "reprocess", "later", "discard", "cancel", "export", "conflict",
             "fallback", "bad-log", "protected", "full":
            try await recover(app, sample, mode)
        case "unreadable":
            try check(!app.showRecovery && app.recoveries.isEmpty && app.postponedRecovery &&
                      app.errorMessage == app.t("recovery.unavailable"), "Report unreadable files without deleting them")
        case "saved", "empty":
            try check(!app.showRecovery && app.recoveries.isEmpty && !app.postponedRecovery, "No duplicate recovery")
            try check(app.projects.count == (mode == "saved" ? 1 : 0), "Expected Library rows")
            if let p = app.projects.first {
                try check(FileManager.default.fileExists(atPath: p.mediaPath ?? ""), "Saved audio intact")
            }
        case "failures": try await failures(app, sample)
        case "refinement": try await refinement(app, sample)
        case "speech", "silence", "gap":
            try await measure(app, sample, mode, Int(CommandLine.arguments[2])!)
        default: throw EngineError("Unknown mode")
        }
        print("PASS", mode)
    }

    // Signal only after all repeatable assertions for this stage. Never send
    // termination signals from this process, or use a name-based process lookup.
    static func marker(_ count: Int) {
        print("READY", getpid(), count)
        fflush(stdout)
    }

    static func produce(_ app: AppState, _ sample: [Float], stage: String) async throws {
        app.liveQuality = .accurate
        try await app.startFixture(language: stage == "auto" ? "auto" : "fa")
        let locked = try RecordingJournal.interrupted(store: app.projectStore)
        try check(locked.items.isEmpty && !locked.unreadable, "Never offer an active take")
        guard let journal = app.take.input?.journal else { throw EngineError("Writer") }
        let audio = stage == "auto" ? Array(sample.prefix(40_000)) : sample + sample
        try await app.feedMeasuredFixture(audio)
        try check(app.fixturePCMMatches(audio), "Float PCM unchanged")
        if stage != "auto" {
            let committed = try journal.committedWords()
            try check(!committed.isEmpty && app.liveCommitted == committed, "Committed words and timestamps checkpointed")
        }
        var sent = audio.count
        switch stage {
        case "recording":
            // Do not wait for the worker. Measure unsynced and queued samples
            // lost to a forced kill during a burst of 10 fresh tap deliveries.
            for i in 0..<10 {
                try check(app.pushFixture(Array(sample[(i * 1600)..<(i * 1600 + 1600)])), "Tap accepted")
                sent += 1600
            }
        case "paused":
            app.pauseLive()
            try check(!app.pushFixture([1]) && app.liveStatus == .paused, "Late callback rejected")
        case "stopping":
            app.stopLive()
            try check(app.liveStatus == .processing, "Finalizing")
        case "committed", "completed":
            app.stopLive()
            try await until { app.liveStatus == .completed }
            try check(try journal.committedWords() == app.liveCommitted && app.liveStorageError == nil, "Final words durable")
            if stage == "committed" {
                // Simulate the narrow window between COMMIT and directory retirement.
                guard let p = app.liveProject else { throw EngineError("Missing finished project") }
                try app.projectStore.save(p, insertOnly: true)
            }
        default: break
        }
        marker(sent)
        try await Task.sleep(for: .seconds(60))
        throw EngineError("Parent failed to terminate disposable child")
    }

    static func options() -> RecordingSettings {
        RecordingSettings(requestedLanguage: "fa", candidates: nil, language: "fa", model: "fa",
                          quality: .accurate, lowCPU: false, cues: CueSettings())
    }

    static func convert(_ sample: [Float]) async throws {
        let journal = try RecordingJournal.create(id: UUID(), settings: options())
        for i in 0..<200 { try journal.append(sample, at: i * sample.count) }
        try journal.synchronize()
        marker(sample.count * 200)
        try journal.prepareWAV()
        throw EngineError("Conversion ended before the parent observed the temporary WAV")
    }

    static func recover(_ app: AppState, _ sample: [Float], _ action: String) async throws {
        guard app.showRecovery, app.recoveries.count == 1, let take = app.recoveries.first else {
            throw EngineError("No recovery sheet: " + (app.errorMessage ?? ""))
        }
        let count = take.source.count
        if action == "fallback" {
            try check(take.missingSettings && take.settings.requestedLanguage == "auto" &&
                      take.settings.quality == .balanced, "Explicit fallback for damaged metadata")
        } else {
            try check(take.settings.quality == .accurate && take.settings.model == "fa", "Recover transcription settings")
        }
        for start in stride(from: 0, to: count, by: sample.count) {
            let n = min(sample.count, count - start)
            try check(try take.source.read(start..<start+n).elementsEqual(sample.prefix(n)), "Contiguous original PCM")
        }
        let restoreText = action == "recover" || action == "fallback"
        let words = restoreText ? try take.journal.committedWords() : []
        let id = take.id
        switch action {
        case "bad-log":
            await app.resolveRecovery(id, .recover)
            try check(app.recoveryError == app.t("recovery.invalidText") && app.showRecovery && app.projects.isEmpty,
                      "Invalid checkpoints leave audio available for export and reprocessing")
            return
        case "protected":
            try check(app.projects.count == 1, "Existing project in Library")
            for operation in [RecoveryWork.recover, .discard] {
                await app.resolveRecovery(id, operation)
                try check(app.recoveryError != nil && app.showRecovery, "Protect referenced audio")
                try check(try app.projectStore.all().count == 1, "Never duplicate a committed project")
            }
            return
        case "full":
            let output = AppPaths.supportDir.deletingLastPathComponent().appendingPathComponent("Recovered.wav")
            let original = Data("Previous export".utf8)
            try original.write(to: output)
            var old = rlimit()
            try check(getrlimit(RLIMIT_FSIZE, &old) == 0, "Read file size limit")
            var small = old
            small.rlim_cur = 65_536
            let previous = signal(SIGXFSZ, SIG_IGN)
            defer {
                _ = setrlimit(RLIMIT_FSIZE, &old)
                signal(SIGXFSZ, previous)
            }
            try check(setrlimit(RLIMIT_FSIZE, &small) == 0, "Constrain WAV writes")
            for operation in [RecoveryWork.export, .recover] {
                await app.resolveRecovery(id, operation, destination: output)
                try check(app.recoveryError != nil && app.showRecovery && app.projects.isEmpty, "Keep source after failed write")
            }
            try check(try Data(contentsOf: output) == original, "Failed export preserves previous destination")
            try check(try take.journal.sampleCount() == count, "Failed conversion retains every sample")
            return
        case "later":
            app.postponeRecordings()
            try check(!app.showRecovery && app.postponedRecovery, "Deferred")
        case "export":
            let output = AppPaths.supportDir.deletingLastPathComponent().appendingPathComponent("Recovered.wav")
            await app.resolveRecovery(id, .export, destination: take.journal.directory.appendingPathComponent("audio.f32"))
            try check(app.recoveryError != nil && app.showRecovery, "No export over managed data")
            await app.resolveRecovery(id, .export, destination: output)
            try check(app.recoveryNotice != nil && app.showRecovery, "Export keeps original")
        case "discard":
            await app.resolveRecovery(id, .discard)
            try check(!app.showRecovery && app.projects.isEmpty, "Confirmed discard")
        case "cancel":
            let worker = Task { await app.resolveRecovery(id, .reprocess) }
            while app.recoveryToken == nil && app.recoveryError == nil { await Task.yield() }
            app.recoveryToken?.cancel()
            await worker.value
            try check(app.showRecovery && app.projects.isEmpty, "Cancellation keeps source")
        case "conflict":
            let other = Project(id: take.journal.projectID, name: "Existing edit", kind: .audio,
                                sourceName: "", duration: 0)
            try app.projectStore.save(other)
            await app.resolveRecovery(id, .recover)
            try check(app.recoveryError != nil && app.showRecovery, "Never overwrite another project")
            try check(try app.projectStore.load(other.id)?.name == other.name, "Existing edit unchanged")
            return
        default:
            let operation: RecoveryWork = restoreText ? .recover : .reprocess
            await app.resolveRecovery(id, operation)
            guard !app.showRecovery, app.projects.count == 1,
                  let p = try app.projectStore.load(take.journal.projectID) else {
                throw EngineError("Save: " + (app.recoveryError ?? "pending"))
            }
            try check(p.duration == take.source.duration && p.quality == take.settings.quality, "Saved timing and quality")
            if restoreText {
                try check(p.segments.flatMap(\.words) == segmentsFromWords(words).flatMap(\.words), "Exact words, joins and timestamps")
            } else {
                try check(p.wordCount > 0 && p.refined, "Fresh recognition")
            }
            await app.resolveRecovery(id, operation)
            try check(try app.projectStore.all().count == 1, "Duplicate action ignored")
        }
        try check(app.recoveryError == nil, app.recoveryError ?? "Recovery error")
        print("AUDIO", count, "WORDS", words.count)
    }

    static func failures(_ app: AppState, _ sample: [Float]) async throws {
        // A suspended disk worker makes the queue boundary deterministic.
        for constrained in [false, true] {
            let disk = DispatchQueue(label: "test.slow-disk")
            let journal = try RecordingJournal.create(id: UUID(), settings: options())
            do {
                try journal.checkSpace(samples: 0, availableBytes: 8 * 1024 * 1024 - 1)
                throw EngineError("Low space accepted before capture")
            } catch RecordingIssue.space {}
            let input = RecordingInput(journal: journal, queue: disk, availableBytes: constrained ? 8 * 1024 * 1024 : nil)
            let id = UUID()
            input.activate(id)
            disk.suspend()
            let prefix = Array(sample.prefix(16_000))
            let first = input.submit(prefix, id: id)
            let second = input.submit(prefix, id: id)
            let extra = !constrained && input.submit([1], id: id)
            disk.resume()
            try check(first && second && !extra, "Two-second hard cap")
            input.finish()
            var last: RecordingInput.Update?
            for await event in input.updates { last = event }
            try check(last?.issue == (constrained ? .space : .backlog), "Explicit storage error")
            try check(last?.count == (constrained ? 16_000 : 32_000), "Prefix retained without splicing")
            try check(!input.submit([0], id: id), "Failure seals input")
            try journal.discard(store: app.projectStore)
        }

        // Real kernel short write with a per-process file limit. Does not
        // change disk capacity or affect other processes.
        try await app.startFixture(language: "fa")
        try await app.feedMeasuredFixture(Array(sample.prefix(32_000)))
        var old = rlimit()
        try check(getrlimit(RLIMIT_FSIZE, &old) == 0, "Read file size limit")
        let savedSignal = signal(SIGXFSZ, SIG_IGN)
        var small = old
        small.rlim_cur = 32_800 * 4 + 3
        try check(setrlimit(RLIMIT_FSIZE, &small) == 0, "Install test file size limit")
        try check(app.pushFixture(Array(sample[32_000..<33_600])), "Accepted short write input")
        _ = await app.take.input?.written()
        try check(setrlimit(RLIMIT_FSIZE, &old) == 0, "Restore test limit")
        signal(SIGXFSZ, savedSignal)
        try await until { app.liveStatus == .completed }
        try check(app.liveError != nil && app.hasPendingTake, "Write error stops capture visibly")
        try check(app.fixturePCMMatches(Array(sample.prefix(app.take.count))), "Only intact prefix used")
        try check((32_000...32_800).contains(app.take.count), "No partial Float32 sample")
        print("WRITE_PREFIX", app.take.count)
        try check(await app.saveLiveTake() != nil, "Store recovered prefix")
        try check(try RecordingJournal.interrupted(store: app.projectStore).items.isEmpty, "No orphan")
    }

    nonisolated static func memory() -> [String: Double] {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func mib(_ bytes: UInt64) -> Double { (Double(bytes) / 1048576 * 10).rounded() / 10 }
        return ["rss": mib(info.resident_size), "footprint": mib(SystemInfo.peakFootprintBytes()), "peakRSS": mib(UInt64(usage.ru_maxrss))]
    }
    static func digest(_ url: URL) throws -> String {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        var h = SHA256()
        while let block = try autoreleasepool(invoking: { try f.read(upToCount: 65536) }), !block.isEmpty { h.update(data: block) }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // Measure the real recovery path separately from live input. The sampler
    // runs off the UI thread, including during synchronous transcript export.
    static func refinement(_ app: AppState, _ sample: [Float]) async throws {
        let seconds = 3600
        let id = UUID()
        let settings = options()
        try await Task.detached {
            let journal = try RecordingJournal.create(id: id, settings: settings)
            for start in stride(from: 0, to: seconds * 16_000, by: sample.count) {
                try journal.append(Array(sample.prefix(seconds * 16_000 - start)), at: start)
            }
            try journal.synchronize()
        }.value
        await app.discoverRecordings()
        guard let item = app.recoveries.first, item.id == id else { throw EngineError("Missing hour of speech") }
        var rows: [[String: Any]] = []
        func measure(_ name: String, _ operation: () async throws -> Void) async throws {
            let initial = memory()
            let sampler = Task.detached { () -> (Double, [Double]) in
                var peak = 0.0, samples = [Double]()
                var next = ContinuousClock.now
                while !Task.isCancelled {
                    let rss = memory()["rss"]!
                    peak = max(peak, rss)
                    if ContinuousClock.now >= next {
                        samples.append(rss)
                        next = ContinuousClock.now.advanced(by: .seconds(10))
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                return (peak, samples)
            }
            defer { sampler.cancel() }
            try await operation()
            let end = memory()
            sampler.cancel()
            let (peak, samples) = await sampler.value
            let high = max(peak, initial["rss"]!, end["rss"]!)
            rows.append(["phase": name, "before": initial, "after": end, "sampledPeakRSSMiB": high,
                         "rssMiBEvery10s": samples])
            print(name, "peak", high, "process peak", end["peakRSS"]!)
            fflush(stdout)
        }
        let output = AppPaths.supportDir.deletingLastPathComponent().appendingPathComponent("Recovered.wav")
        try await measure("exportAudio") {
            await app.resolveRecovery(id, .export, destination: output)
            try check(app.recoveryNotice != nil && app.showRecovery, "Export keeps source")
        }
        let hash = try digest(output)
        try await measure("prepareWAV") {
            try await Task.detached { try item.journal.prepareWAV() }.value
        }
        try check(try digest(item.journal.mediaURL) == hash, "Finalized audio matches export")
        try await measure("reprocess") {
            await app.resolveRecovery(id, .reprocess)
            try check(!app.showRecovery && app.recoveryError == nil, app.recoveryError ?? "Reprocessing failed")
        }
        guard let project = app.selectedProject, project.id == item.journal.projectID,
              project.refined, project.duration == Double(seconds), project.quality == .accurate,
              project.wordCount > 0, try digest(item.journal.mediaURL) == hash else { throw EngineError("Refinement") }
        try await until { app.playback.hasAudio }
        try await measure("exportTranscript") {
            var options = ExportOptions()
            options.format = .json
            options.includeWords = true
            let text = Exporters.render(project, options)
            try check(text.contains("goftar.export.v1") && text.contains("words"), "Transcript JSON")
            try text.write(to: output.deletingPathExtension().appendingPathExtension("json"), atomically: true, encoding: .utf8)
        }
        let report: [String: Any] = ["duration": seconds, "rows": rows, "wavSHA256": hash, "wordCount": project.wordCount]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    }

    // Optional accelerated soak test. Keep only the short repeating source in memory.
    static func measure(_ app: AppState, _ sample: [Float], _ mode: String, _ seconds: Int) async throws {
        try check((15...10_800).contains(seconds), "Test duration")
        app.liveQuality = .balanced
        try await app.startFixture(language: "fa")
        let start = Date()
        var rows: [[String:Any]] = []
        func record(_ phase: String, _ amount: Double) {
            let item = memory()
            rows.append(["positionSeconds":amount, "phase":phase, "memoryMiB":item, "elapsed":Date().timeIntervalSince(start), "words":app.liveCommitted.count])
            print(phase, amount, item, "words",app.liveCommitted.count)
            fflush(stdout)
        }
        record("start",0)
        let silent = [Float](repeating: 0, count: 1600)
        for i in 0..<(seconds * 10) {
            let off = i % 66 * 1600
            let quiet = mode == "silence" || (mode == "gap" && i >= 66 && i < seconds*10-66)
            let data = quiet ? silent : Array(sample[off..<off+1600])
            try await app.feedMeasuredFixture(data)
            if (i+1) % 3000 == 0 || [99,599].contains(i) { record("input",Double(i+1)/10) }
        }
        record("beforeStop",Double(seconds))
        let stop = Date()
        app.stopLive()
        var stopPeak = 0.0
        while app.liveStatus == .processing {
            stopPeak = max(stopPeak, memory()["rss"]!)
            try await Task.sleep(for: .milliseconds(5))
        }
        record("completed",Double(seconds))
        guard app.liveStatus == .completed, app.hasPendingTake, app.liveStorageError == nil, app.liveError == nil,
              abs(app.liveElapsed - Double(seconds)) < 0.0001 else { throw EngineError("Finish failed: \(app.liveError ?? "") \(app.liveStorageError ?? "")") }
        let elapsed = Date().timeIntervalSince(stop)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let words = try encoder.encode(app.liveCommitted)
        let wordDigest = SHA256.hash(data: words).map { String(format: "%02x", $0) }.joined()
        let audioDigest = try digest(app.take.file)
        guard let id = await app.saveLiveTake(), let p = try app.projectStore.load(id) else { throw EngineError("Save failed") }
        record("saved",p.duration)
        let report: [String:Any] = ["mode":mode, "duration":seconds, "rows":rows, "stopSeconds":elapsed,"stopPeakRSSMiB":stopPeak, "wordsSHA256":wordDigest, "wavSHA256":audioDigest, "wordCount":app.liveCommitted.count, "lastWordEnd":app.liveCommitted.last?.end ?? 0]
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:CommandLine.arguments[3]))
        try check(p.duration == Double(seconds), "Round-trip sample count")
        try check(!FileManager.default.fileExists(atPath: RecordingJournal.root.appendingPathComponent(app.take.id.uuidString).path), "Saved journal removed")
        print("WALL", Date().timeIntervalSince(start))
    }
}
