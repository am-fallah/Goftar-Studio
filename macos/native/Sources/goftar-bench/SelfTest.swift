// Isolated store / engine / persistence self-test, run with GOFTAR_SUPPORT_DIR pointing at a scratch directory.
import Foundation
import GoftarKit
import CTinyASR
import os

enum SelfTest {
    static func check(_ cond: Bool, _ name: String, _ detail: String = "") throws {
        results.append(["check": name, "ok": cond, "detail": detail] as [String: Any])
        if !cond { throw EngineError("Self-test failed: \(name) \(detail)") }
    }
    nonisolated(unsafe) static var results: [[String: Any]] = []

    static func run() async throws {
        guard let path = ProcessInfo.processInfo.environment["GOFTAR_SUPPORT_DIR"], !path.isEmpty else {
            throw EngineError("Self-tests require an isolated GOFTAR_SUPPORT_DIR.")
        }
        results = []
        let store = ModelStore.shared
        let engine = AsrEngine.shared

        // 1. Provisioning, checksums and verification.
        let provisioned = try store.provisionBundledIfNeeded()
        try check(provisioned.contains("fa") && provisioned.contains("en-ru-uk"), "bundled packs installed", provisioned.joined(separator: ","))
        try check(store.helpersReady(), "engine helper assets present")
        for id in ["fa", "en-ru-uk"] {
            let v = try store.verify(id)
            try check(v.ok, "checksum verified: \(id)", v.detail)
            let m = store.installedModel(id)
            try check(m?.meta.catalogVerified == true, "catalogue identity: \(id)")
            try check(m?.meta.source == .bundled, "marked as bundled: \(id)")
            let tzv = AppPaths.modelPath(id).path.withCString { goftar_tzf_version($0) }
            try check(tzv >= 1 && tzv <= 7, "TZF container supported: \(id)", "TZF\(tzv)")
        }

        // 2. Model load / unload and LRU.
        let load = try await engine.loadModel("fa")
        try check(load.loadMs > 0 && load.languages.contains("fa"), "native model load", String(format: "%.1f ms, %@", load.loadMs, load.languages.joined(separator: ",")))
        try check(load.threads >= 1, "GCD threads configured", "\(load.threads)")
        _ = try await engine.loadModel("en-ru-uk")
        var loaded = engine.loadedModelIDs()
        try check(loaded.contains("fa") && loaded.contains("en-ru-uk") && loaded.count == 2, "LRU holds two packs", loaded.sorted().joined(separator: ","))
        _ = try await engine.loadModel("fa")
        loaded = engine.loadedModelIDs()
        try check(loaded.count == 2, "LRU keeps limit", loaded.sorted().joined(separator: ","))

        try check(languageCandidates(for: "fa", preferred: ["en", "fa"]) == "fa,en", "automatic detection honors the preferred installed languages")
        try check(Set(languageCandidates(for: "fa", preferred: ["xx"]).split(separator: ",")) == ["fa", "en", "ru", "uk"],
                  "unavailable preferences leave all installed detection candidates available")
        _ = try await engine.liveStart(modelId: "fa", language: "fa")
        SettingsStore.shared.update { $0.keepModelLoaded = false }
        try check(await engine.trimIdleModels() == ["fa"], "memory preferences preserve the active live pack")
        await engine.liveCancel()
        try check(await engine.trimIdleModels().isEmpty, "idle packs are released when requested")
        SettingsStore.shared.update { $0.keepModelLoaded = true }

        // 3. Real audio paths when supplied by the test script.
        let env = ProcessInfo.processInfo.environment
        if let faWav = env["GOFTAR_TEST_FA_WAV"], FileManager.default.fileExists(atPath: faWav) {
            let wav = try WAVFile.read(url: URL(fileURLWithPath: faWav))
            try meterChecks(wav.samples)
            let progress = OSAllocatedUnfairLock(initialState: 0.0)
            let res = try await engine.transcribeFile(modelId: "fa", language: "fa", beam: 2, pcm: wav.samples, progress: { p, _ in
                progress.withLock { $0 = max($0, p) }
            })
            let lastProgress = progress.withLock { $0 }
            let resText = res.segments.map { $0.text }.joined(separator: "\n\n")
            try check(!res.segments.isEmpty && resText.count > 5, "Persian file transcription", resText)
            try check(lastProgress > 0.99, "file progress reached completion", String(format: "%.2f", lastProgress))
            try check(res.rtf > 0 && res.rtf < 1, "Persian RTF", String(format: "%.4f", res.rtf))
            try check(res.words.contains { $0.end > $0.start }, "word timestamps present", "\(res.words.count) words")

            let decoded = try await AudioDecoder.decode(url: URL(fileURLWithPath: faWav))
            let source = decoded.pcm
            let end = try source.read((source.count - 128)..<source.count)
            let start = try source.read(0..<128)
            try check(source.count == wav.samples.count && start == Array(wav.samples.prefix(128)) && end == Array(wav.samples.suffix(128)), "anonymous PCM spool preserves samples and supports random reads")
            try check((try? source.read(-1..<2)) == nil && (try? source.read(0..<(source.count + 1))) == nil, "PCM reads reject invalid ranges")
            let fileOverview = try WaveformSnapshot.overview(source)
            let memoryOverview = try WaveformSnapshot.overview(PCMSource(samples: wav.samples))
            try check(fileOverview == memoryOverview && fileOverview.frames.count == 1536, "disk and memory overview agree across chunk boundaries")
            let spooled = try await engine.transcribeFile(modelId: "fa", language: "fa", beam: 2, source: source)
            try check(spooled.segments.map(\.text) == res.segments.map(\.text) &&
                      spooled.words.map(\.start) == res.words.map(\.start) &&
                      spooled.words.map(\.end) == res.words.map(\.end), "spooled and in-memory transcription agree on text and timings")
            let stopped = CancelToken()
            stopped.cancel()
            do {
                _ = try await AudioDecoder.decode(url: URL(fileURLWithPath: faWav), token: stopped)
                try check(false, "decode respects pre-cancelled jobs")
            } catch AudioError.cancelled {
                try check(true, "decode respects pre-cancelled jobs")
            }

            let lid = try await engine.detectLanguage(pcm: wav.samples, candidates: "fa,en,ar,ru")
            try check(lid?.language == "fa" && (lid?.probability ?? 0) > 0.5, "TinyLID detects Persian", String(format: "%@ %.3f", lid?.language ?? "nil", lid?.probability ?? 0))
            let speech = try await engine.speechOnly(pcm: wav.samples)
            try check(!speech.isEmpty && speech.count < wav.samples.count, "VAD speech only", "\(speech.count) of \(wav.samples.count) samples")

            // Live session fed in 100 ms chunks.
            let liveLang = try await engine.liveStart(modelId: "fa", language: "fa", beam: 2, lowCpu: false)
            var committed: [AsrWord] = []
            var partial: [AsrWord] = []
            var off = 0
            while off < wav.samples.count {
                let end = min(off + 1600, wav.samples.count)
                let ev = try await engine.livePush(Array(wav.samples[off..<end]))
                _ = AsrEngine.applyLiveEvents(ev, committed: &committed, partial: &partial)
                off = end
            }
            let fin = try await engine.liveFinish()
            _ = AsrEngine.applyLiveEvents(fin, committed: &committed, partial: &partial)
            let liveText = wordsJoined(committed.map { Word(text: $0.text, start: $0.start, end: $0.end, join: $0.join) })
            try check(liveLang == "fa" && !committed.isEmpty, "live session commit events", liveText)

            // Hold the first file progress callback open to reproduce a busy
            // queue deterministically, without timing the speed of inference.
            let gate = DispatchSemaphore(value: 0)
            let overlap = OSAllocatedUnfairLock(initialState: (started: false, timedOut: false))
            let background = Task {
                try await engine.transcribeFile(modelId: "fa", language: "fa", beam: 2, source: source) { _, _ in
                    let first = overlap.withLock { state in
                        defer { state.started = true }
                        return !state.started
                    }
                    if first, gate.wait(timeout: .now() + 4) == .timedOut {
                        overlap.withLock { $0.timedOut = true }
                    }
                }
            }
            let timeout = ContinuousClock.now.advanced(by: .seconds(5))
            while !overlap.withLock({ $0.started }) && ContinuousClock.now < timeout {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try check(overlap.withLock { $0.started }, "file callback began before live overlap")
            SettingsStore.shared.update { $0.keepModelLoaded = false; $0.maxLoadedModels = 1 }
            try check(await engine.trimIdleModels() == ["fa"], "active file owns its pack during memory trimming")
            _ = try await engine.loadModel("en-ru-uk")
            try check(Set(engine.loadedModelIDs()) == Set(["fa", "en-ru-uk"]), "eviction skips an active file pack")
            _ = try await engine.liveStart(modelId: "fa", language: "fa", beam: 2)
            var simultaneous: [AsrWord] = []
            var provisional: [AsrWord] = []
            let initial = try await engine.livePush(Array(wav.samples.prefix(1600)))
            _ = AsrEngine.applyLiveEvents(initial, committed: &simultaneous, partial: &provisional)
            gate.signal()
            try check(!overlap.withLock { $0.timedOut }, "live recognition starts while a file job is busy")
            for offset in stride(from: 1600, to: wav.samples.count, by: 1600) {
                let ev = try await engine.livePush(Array(wav.samples[offset..<min(offset+1600,wav.samples.count)]))
                _ = AsrEngine.applyLiveEvents(ev, committed: &simultaneous, partial: &provisional)
            }
            _ = AsrEngine.applyLiveEvents(try await engine.liveFinish(), committed: &simultaneous, partial: &provisional)
            let simultaneousFile = try await background.value
            try check(simultaneous == committed, "overlap preserves every recognized live word and timing")
            try check(simultaneousFile.words == res.words, "overlap preserves every file word and timing")
            try check(await engine.trimIdleModels().isEmpty, "both sessions release their packs after overlap")
            SettingsStore.shared.update { $0.keepModelLoaded = true; $0.maxLoadedModels = 2 }

            // Cancellation on the long audio when provided.
            if let longWav = env["GOFTAR_TEST_LONG_WAV"], FileManager.default.fileExists(atPath: longWav) {
                let long = try WAVFile.read(url: URL(fileURLWithPath: longWav))
                let t0 = nowMs()
                let task = Task { try await engine.transcribeFile(modelId: "fa", language: "fa", beam: 2, pcm: long.samples) }
                try await Task.sleep(nanoseconds: 350_000_000)
                engine.cancelCurrentTranscription()
                let trigger = nowMs()
                do {
                    _ = try await task.value
                    try check(false, "cancellation interrupts transcription", "transcription finished before cancellation")
                } catch is CancellationError {
                    try check(true, "cancellation interrupts transcription", String(format: "returned %.0f ms after cancel request (started %.0f ms before)", nowMs() - trigger, trigger - t0))
                }
            }
        } else {
            results.append(["check": "audio checks skipped (GOFTAR_TEST_FA_WAV not set)", "ok": true, "detail": ""] as [String: Any])
        }

        // 4. Unload / reload memory safety.
        await engine.unloadAll()
        try check(engine.loadedModelIDs().isEmpty, "all models unload cleanly")
        _ = try await engine.loadModel("fa")

        // 5. Exporters.
        let words = [AsrWord(text: "سلام", start: 0.2, end: 0.6), AsrWord(text: "دنیا", start: 0.65, end: 1.2), AsrWord(text: "Hello", start: 1.3, end: 1.8), AsrWord(text: "2026", start: 1.85, end: 2.2)]
        let segs = segmentsFromWords(words)
        let project = Project(name: "Self test", kind: .audio, sourceName: "sample.wav", duration: 2.3, language: LanguageInfo(asr: "fa"), modelId: "fa", quality: .balanced, segments: segs, snippet: makeSnippet(segs))
        for f in ExportFormat.allCases {
            var o = ExportOptions(); o.format = f; o.baseName = "sample"
            let text = Exporters.render(project, o)
            try check(!text.isEmpty, "export \(f.rawValue)", "\(text.count) chars")
        }
        var srtOpts = ExportOptions(); srtOpts.format = .srt
        let srt = Exporters.render(project, srtOpts)
        try check(srt.contains("-->") && srt.contains("00:00:00,200"), "SRT timestamps", srt.replacingOccurrences(of: "\n", with: " | "))
        var pd = ExportOptions(); pd.format = .txt; pd.persianDigits = true; pd.timestamps = false
        let txt = Exporters.render(project, pd)
        try check(txt.contains("۲۰۲۶") && txt.contains("سلام"), "Persian digits transform", txt.trimmingCharacters(in: .whitespacesAndNewlines))
        var origOpts = ExportOptions(); origOpts.format = .txt; origOpts.original = true
        var editedProj = project
        editedProj.segments[0] = updateSegmentText(editedProj.segments[0], newText: "سلام ویرایش‌شده")
        let editedTxt = Exporters.render(editedProj, ExportOptions())
        let origTxt = Exporters.render(editedProj, origOpts)
        try check(editedTxt.contains("ویرایش‌شده") && !origTxt.contains("ویرایش‌شده") && origTxt.contains("دنیا"), "edited vs original export")
        try check(editedProj.segments[0].originalText == segs[0].originalText && editedProj.segments[0].edited && editedProj.segments[0].timing == "approx", "edit keeps original text separate")

        // 6. SQLite persistence including untouched original ASR text.
        let pstore = ProjectStore.shared
        editedProj.snippet = makeSnippet(editedProj.segments)
        try pstore.save(editedProj)
        let loadedProject = try pstore.load(editedProj.id)
        try check(loadedProject != nil, "SQLite project load")
        try check(loadedProject?.segments.count == editedProj.segments.count, "segment rows persisted", "\(loadedProject?.segments.count ?? -1)")
        try check(loadedProject?.segments[0].text == "سلام ویرایش‌شده" && loadedProject?.segments[0].originalText == segs[0].originalText, "user edit and original ASR text stored in separate columns")
        try check(loadedProject?.cursorSettingsMatch(editedProj) == true, "cue settings persisted")
        try check(pstore.editedSegmentCount() >= 1, "edited segment counter", "\(pstore.editedSegmentCount())")
        try check(pstore.all().contains { $0.id == editedProj.id }, "project listed")
        try check(loadedProject?.mediaAudioIndex == nil, "legacy projects have no forced audio track")
        editedProj.mediaAudioIndex = 2
        try pstore.save(editedProj)
        try check(try pstore.load(editedProj.id)?.mediaAudioIndex == 2, "audio selection survives a SQLite round trip")
        editedProj.mediaAudioIndex = nil
        try pstore.save(editedProj)
        try check(try pstore.load(editedProj.id)?.mediaAudioIndex == nil, "cleared audio selection does not resurface")
        try pstore.delete(editedProj.id)
        try check(try pstore.load(editedProj.id) == nil, "project delete cascades segments")

        // 7. Staged install, backup, rollback.
        let src = AppPaths.modelPath("fa")
        let tmp = AppPaths.stagingDir.appendingPathComponent("fa-reimport-\(UUID().uuidString).tzf")
        try FileManager.default.copyItem(at: src, to: tmp)
        let metaBefore = store.installedModel("fa")?.meta.sha256 ?? ""
        let damaged = AppPaths.stagingDir.appendingPathComponent("damaged-\(UUID().uuidString).tzf.gz")
        try Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3, 0]).write(to: damaged)
        defer { try? FileManager.default.removeItem(at: damaged) }
        let staging = try FileManager.default.contentsOfDirectory(atPath: AppPaths.stagingDir.path).sorted()
        var rejected = false
        do { _ = try store.importLocal(id: "fa", fileURL: damaged) }
        catch ModelStoreError.incompatible { rejected = true }
        try check(try rejected && FileManager.default.contentsOfDirectory(atPath: AppPaths.stagingDir.path).sorted() == staging,
                  "damaged gzip import removes only its private staging file")
        try check(try store.verify("fa").ok && store.installedModel("fa")?.meta.sha256 == metaBefore,
                  "damaged gzip import leaves the installed pack intact")
        let imported = try store.importLocal(id: "fa", fileURL: tmp)
        try check(imported.sha256 == metaBefore && imported.catalogVerified, "local import verified against catalogue", String(imported.sha256.prefix(16)))
        try check(store.installedModel("fa")?.hasBackup == true, "previous working copy backed up")
        try check((try store.verify("fa")).ok, "imported copy verifies")
        // Simulate the metadata of a newer pack, without contacting upstream.
        var futureMeta = imported
        futureMeta.catalogVerified = false
        futureMeta.source = .downloaded
        futureMeta.upstreamRevision = "newer-manual-update"
        try store.writeMeta(futureMeta)
        try store.provisionBundledIfNeeded()
        try check(store.readMeta("fa")?.upstreamRevision == futureMeta.upstreamRevision,
                  "first-launch provisioning preserves a manually updated pack")
        try store.writeMeta(imported)
        let backupPath = AppPaths.backupPath("fa")
        let fm = FileManager.default
        try Data("damaged backup".utf8).write(to: backupPath, options: .atomic)
        var refused = false
        do { _ = try store.rollback("fa") } catch ModelStoreError.hashMismatch { refused = true }
        try check(refused && (try store.verify("fa")).ok && store.readMeta("fa")?.source == .imported,
                  "rollback rejects a damaged backup before replacing the current pack")
        try fm.removeItem(at: backupPath)
        try fm.copyItem(at: tmp, to: backupPath)

        // Exercise a failed metadata write in this isolated test directory.
        let record = AppPaths.modelMetaPath("fa")
        let savedRecord = try Data(contentsOf: record)
        let fileID = try fm.attributesOfItem(atPath: src.path)[.systemFileNumber] as? NSNumber
        try fm.removeItem(at: record)
        try fm.createDirectory(at: record, withIntermediateDirectories: false)
        refused = false
        do { _ = try store.rollback("fa") } catch { refused = true }
        let restoredID = try fm.attributesOfItem(atPath: src.path)[.systemFileNumber] as? NSNumber
        try fm.removeItem(at: record)
        try savedRecord.write(to: record, options: .atomic)
        try check(refused && fileID != nil && fileID == restoredID && store.installedModel("fa")?.hasBackup == true,
                  "failed sidecar write restores the previous file and retains the backup")
        refused = false
        do { _ = try store.importLocal(id: "fa", fileURL: AppPaths.modelPath("en-ru-uk")) }
        catch ModelStoreError.incompatible { refused = true }
        try check(refused && store.readMeta("fa")?.sha256 == metaBefore, "wrong catalogue language refused before activation")
        let rolled = try store.rollback("fa")
        try check(rolled.sha256 == metaBefore && store.installedModel("fa")?.hasBackup == false, "rollback restores previous version", String(rolled.sha256.prefix(16)))
        try check((try store.verify("fa")).ok, "restored copy verifies after rollback")
        try? FileManager.default.removeItem(at: tmp)

        // 8. Settings persistence and localisation tables.
        SettingsStore.shared.update { $0.theme = .dark; $0.uiLanguage = .fa; $0.editorFontSize = 18; $0.useThreads = true }
        let saved = try Data(contentsOf: AppPaths.settingsFile)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: saved)
        try check(decoded.theme == .dark && decoded.uiLanguage == .fa && decoded.editorFontSize == 18, "settings persisted to disk")
        try check(L10n.shared.has("nav.live") && L10n.shared.string("nav.live", .fa) != "nav.live", "English and Persian strings loaded", "\(L10n.shared.languageCount.en)/\(L10n.shared.languageCount.fa)")

        // 9. Phase Three: clipboard profiles, waveform envelope, backup archive, responsive layout,
        // localisation, undo snapshots.
        try phaseThreeChecks(project: project)

        jsonPrint(["ok": true, "checks": results.count, "failed": results.filter { ($0["ok"] as? Bool) != true }.count, "results": results])
    }
}

private extension Project {
    func cursorSettingsMatch(_ other: Project) -> Bool { cueSettings == other.cueSettings }
}

final class UndoBox: NSObject, @unchecked Sendable {
    var value: Project
    let um = UndoManager()
    init(_ p: Project) {
        value = p
        um.groupsByEvent = false
    }
    func record(_ newValue: Project, action: String) {
        let old = value
        value = newValue
        um.beginUndoGrouping()
        um.registerUndo(withTarget: self) { t in
            let redo = t.value
            t.value = old
            t.um.setActionName(action)
            t.um.registerUndo(withTarget: t) { t2 in t2.value = redo }
        }
        um.setActionName(action)
        um.endUndoGrouping()
    }
}

extension SelfTest {
    static func phaseThreeChecks(project base: Project) throws {
        // --- Clipboard profiles ---
        var p = base
        p.offset = 2.0
        p.segments = [
            Segment(id: "seg-a", start: 1.0, end: 3.0, text: "سلام\u{200C}دنیا، Hello 2026!", words: [Word(text: "سلام\u{200C}دنیا،", start: 1.0, end: 2.0), Word(text: "Hello", start: 2.0, end: 2.5), Word(text: "2026!", start: 2.5, end: 3.0)], paraBreakBefore: false),
            Segment(id: "seg-b", start: 3.5, end: 5.0, text: "خط\nدوم  Test", words: [Word(text: "خط", start: 3.5, end: 4.0), Word(text: "دوم", start: 4.0, end: 4.5), Word(text: "Test", start: 4.5, end: 5.0)], paraBreakBefore: false)
        ]
        p.segments[0].speaker = "گوینده ۱"
        p.segments[0].edited = true
        p.segments[0].originalText = "متن اصلی"
        p.cues = [Cue(id: "cue-custom", start: 0, end: 9, text: "CUSTOM CUE")]
        p.cueSettings = CueSettings()
        let originalSnapshot = p

        // Default Copy is clean edited text without timestamps or speaker prefixes.
        let clean = TranscriptClipboard.render(project: p, kind: .cleanText)
        try check(clean == "سلام\u{200C}دنیا، Hello 2026!\nخط\nدوم  Test\n", "copy: clean text preserves edited text, ZWNJ, mixed script, whitespace and paragraph breaks", clean.debugDescription)
        try check(!clean.contains("00:00:0") && !clean.contains("گوینده") && !clean.contains("CUSTOM"), "copy: clean text has no timestamps, speaker labels or cues")
        try check(clean.contains("سلام\u{200C}دنیا") && clean.contains("Hello 2026!"), "copy: Persian ZWNJ and mixed Latin/digits survive verbatim")

        let paragraphs = TranscriptClipboard.render(project: p, kind: .paragraphs)
        try check(paragraphs == "سلام\u{200C}دنیا، Hello 2026!\n\nخط\nدوم  Test\n", "copy: paragraphs separated by one blank line", paragraphs.debugDescription)
        let continuous = TranscriptClipboard.render(project: p, kind: .continuous)
        try check(continuous == "سلام\u{200C}دنیا، Hello 2026! خط دوم Test", "copy: continuous collapses whitespace and preserves ZWNJ", continuous.debugDescription)
        try check(!continuous.contains("\n") && continuous.unicodeScalars.contains { $0.value == 0x200C }, "copy: continuous has no line breaks and preserves ZWNJ")

        let timed = TranscriptClipboard.render(project: p, kind: .timestamps)
        try check(timed.contains("[00:00:03] سلام\u{200C}دنیا") && timed.contains("[00:00:05] خط"), "copy: timestamps apply project offset", timed.replacingOccurrences(of: "\n", with: " | "))
        let withSpeakers = TranscriptClipboard.render(project: p, kind: .speakers)
        try check(withSpeakers.hasPrefix("گوینده ۱: سلام\u{200C}دنیا") && withSpeakers.contains("\nخط"), "copy: speaker labels only on labelled paragraphs", withSpeakers.replacingOccurrences(of: "\n", with: " | "))
        try check(TranscriptClipboard.hasSpeakers(p), "copy: speakers detected when present")

        var unlabelled = p
        unlabelled.segments[0].speaker = nil
        try check(!TranscriptClipboard.hasSpeakers(unlabelled), "copy: speakers not detected when absent")
        let noSpeakerCopy = TranscriptClipboard.render(project: unlabelled, kind: .speakers)
        try check(!noSpeakerCopy.contains(":") && noSpeakerCopy == TranscriptClipboard.render(project: unlabelled, kind: .cleanText), "copy: speaker profile does not invent labels")

        let md = TranscriptClipboard.render(project: p, kind: .markdown)
        try check(md.contains("# ") && md.contains("**گوینده ۱** سلام\u{200C}دنیا"), "copy: Markdown reuses exporter with bold speaker")

        // Expected literal times are independent of all Goftar formatters.
        var precise = Project(name: "Timeline", kind: .audio, sourceName: "", duration: 3602,
            segments: [Segment(start: 2.024, end: 4.51, text: "One", words: [], paraBreakBefore: true)])
        precise.cues = [Cue(start: 0.18, end: 1.42, text: "Test"),
                        Cue(start: 2.0237837837837835, end: 4.51, text: "One")]
        let preciseSRT = TranscriptClipboard.render(project: precise, kind: .srt)
        try check(preciseSRT.contains("00:00:00,180 --> 00:00:01,420") &&
                  preciseSRT.contains("00:00:02,024 --> 00:00:04,510"), "Exact SRT milliseconds after one second")
        try check(TranscriptClipboard.render(project: precise, kind: .vtt).contains("00:00:02.024 --> 00:00:04.510"),
                  "Exact WebVTT milliseconds")
        try check(TranscriptClipboard.render(project: precise, kind: .sbv).contains("0:00:02.024,0:00:04.510"),
                  "Exact SBV milliseconds")
        var csv = ExportOptions()
        csv.format = .csv
        csv.timestamps = true
        let formatted = Exporters.render(precise, csv)
        try check(formatted.contains("00:00:02.024") && formatted.contains("00:00:04.510"), "Exact CSV milliseconds")
        try check(Subtitles.formatTimestamp(3599.9998, separator: ",") == "01:00:00,000" &&
                  formatTimestamp(59.9998, separator: ".") == "00:01:00.000" &&
                  formatTimestampShort(61.125, separator: ".") == "01:01.125", "Consistent editor and exporter carry")
        try check(precise.wordCount == 1, "Untokenized paragraphs count their displayed words")
        precise.cues = []
        try check(!TranscriptClipboard.render(project: precise, kind: .srt).contains("-->"), "Deleted captions stay deleted")
        let manual = Segment(start: 0, end: 0, text: "متن", words: [], paraBreakBefore: true)
        let estimated = Subtitles.buildCues([manual, manual], settings: CueSettings())
        try check(estimated.count == 2 && estimated[1].start >= estimated[0].end && estimated[1].end > estimated[1].start,
                  "Untimed captions receive editable, consecutive reading intervals")

        // Subtitle copy equals the exporter serializers and keeps custom cues for the full transcript.
        for kind in [TranscriptCopyKind.srt, .vtt, .sbv] {
            let o = TranscriptClipboard.options(for: kind)
            let expected = Exporters.render(p, o)
            let got = TranscriptClipboard.render(project: p, kind: kind)
            try check(got == expected, "copy: \(kind.rawValue) equals exporter output", "\(got.count) chars")
            try check(!got.isEmpty, "copy: \(kind.rawValue) non-empty")
        }
        let srtFull = TranscriptClipboard.render(project: p, kind: .srt)
        try check(srtFull.contains("CUSTOM CUE") && srtFull.contains("-->"), "copy: full SRT honours project custom cues")
        let vttFull = TranscriptClipboard.render(project: p, kind: .vtt)
        try check(vttFull.hasPrefix("WEBVTT"), "copy: WebVTT header present")
        let sbvFull = TranscriptClipboard.render(project: p, kind: .sbv)
        let sbvRange = sbvFull.range(of: #"\d+:\d\d:\d\d\.\d{3},\d+:\d\d:\d\d\.\d{3}"#, options: .regularExpression)
        try check(sbvRange != nil && sbvFull.contains("CUSTOM CUE"), "copy: SBV uses comma timestamps", sbvFull.replacingOccurrences(of: "\n", with: " | "))

        // Subset copy drops project-wide custom cues and only contains the requested paragraphs.
        let subset = TranscriptClipboard.render(project: p, kind: .cleanText, segments: [p.segments[0]])
        try check(subset == "سلام\u{200C}دنیا، Hello 2026!\n", "copy: selected paragraphs only", subset.debugDescription)
        let subsetSRT = TranscriptClipboard.render(project: p, kind: .srt, segments: [p.segments[0]])
        try check(!subsetSRT.contains("CUSTOM CUE") && subsetSRT.contains("سلام\u{200C}دنیا"), "copy: subset SRT ignores project custom cues")

        // Single paragraph copies (hover button / paragraph context menu).
        try check(TranscriptClipboard.renderSegment(p.segments[0], kind: .cleanText) == "سلام\u{200C}دنیا، Hello 2026!", "copy: paragraph plain text")
        try check(TranscriptClipboard.renderSegment(p.segments[0], kind: .timestamps) == "[00:00:01] سلام\u{200C}دنیا، Hello 2026!", "copy: paragraph timestamp")
        try check(TranscriptClipboard.renderSegment(p.segments[0], kind: .speakers) == "گوینده ۱: سلام\u{200C}دنیا، Hello 2026!", "copy: paragraph speaker")
        try check(TranscriptClipboard.renderSegment(p.segments[1], kind: .continuous) == "خط دوم Test", "copy: paragraph continuous collapses line breaks")
        let segSRT = TranscriptClipboard.renderSegment(p.segments[0], kind: .srt)
        try check(segSRT.contains("-->") && segSRT.contains("سلام\u{200C}دنیا") && !segSRT.contains("CUSTOM"), "copy: paragraph SRT", segSRT.replacingOccurrences(of: "\n", with: " | "))
        try check(TranscriptClipboard.renderSegment(p.segments[1], kind: .markdown) == "خط\nدوم  Test", "copy: paragraph Markdown without speaker is plain text")

        // Original vs edited and no silent normalization or digit conversion.
        let originalCopy = TranscriptClipboard.render(project: p, kind: .cleanText, original: true)
        try check(originalCopy.contains("متن اصلی") && !originalCopy.contains("Hello 2026!"), "copy: original profile uses untouched ASR text", originalCopy.debugDescription)
        var arabic = p
        arabic.cues = nil
        arabic.offset = 0
        arabic.segments = [Segment(id: "seg-ar", start: 0, end: 1, text: "كتاب عربي ۱۲۳ و 456", words: [], paraBreakBefore: false)]
        let rawCopy = TranscriptClipboard.render(project: arabic, kind: .cleanText)
        try check(rawCopy.contains("كتاب عربي") && rawCopy.contains("۱۲۳") && rawCopy.contains("456"), "copy: no silent Persian letter/digit normalization", rawCopy)
        let arabicSrt = TranscriptClipboard.render(project: arabic, kind: .srt)
        try check(arabicSrt.contains("كتاب عربي") && arabicSrt.contains("۱۲۳"), "copy: subtitle text stays verbatim", arabicSrt.replacingOccurrences(of: "\n", with: " | "))

        // Rendering never mutates the stored project.
        try check(p == originalSnapshot, "copy: stored transcript and cues are unchanged after every profile")
        try check(p.cues?.first?.text == "CUSTOM CUE" && p.segments[0].text == "سلام\u{200C}دنیا، Hello 2026!", "copy: stored text and cues intact")

        // --- Waveform envelope ---
        var wf = WaveformLevels(capacity: 16)
        try check(wf.targetLevel(rms: 0) == 0 && wf.targetLevel(rms: 0.001) == 0, "waveform: true silence maps to zero")
        try check(wf.targetLevel(rms: 0.2) > 0.5 && wf.targetLevel(rms: 10) <= 1, "waveform: level clamped to 1")
        for _ in 0..<40 { wf.ingest(rms: 0, peak: 0) }
        try check(wf.bars.count == 16 && wf.bars.allSatisfy { $0 == 0 }, "waveform: silence stays flat and capacity is bounded")
        let speech = wf.ingest(rms: 0.2, peak: 0.4)
        try check(speech > 0.3 && speech <= 1, "waveform: speech rises", String(format: "%.3f", speech))
        let decay1 = wf.ingest(rms: 0, peak: 0)
        let decay2 = wf.ingest(rms: 0, peak: 0)
        try check(decay1 > 0 && decay1 < speech && decay2 <= decay1, "waveform: peak decays smoothly", "\(decay1) -> \(decay2)")
        for _ in 0..<80 { _ = wf.ingest(rms: 0, peak: 0) }
        try check(wf.bars.last == 0 && wf.bars.allSatisfy { $0 == 0 }, "waveform: settles to exact zero after silence")
        wf.reset()
        try check(wf.bars.isEmpty, "waveform: reset clears history")
        var wfPCM = WaveformLevels(capacity: 320)
        wfPCM.ingest(samples: [Float](repeating: 0, count: 512 * 6))
        try check(wfPCM.bars.count == 6 && wfPCM.bars.allSatisfy { $0 == 0 }, "waveform: silent PCM produces zero bars")
        var sine: [Float] = []
        for i in 0..<(512 * 12) { sine.append(0.3 * sin(Float(i) * 2 * .pi / 64)) }
        let analysed = WaveformLevels.analyze(samples: sine)
        try check(analysed.count == 12, "waveform: analyze splits into 512-sample windows", "\(analysed.count)")
        let expectedRMS = Float(0.3 / sqrt(2.0))
        try check(abs(analysed[0].rms - expectedRMS) < 0.01 && abs(analysed[0].peak - 0.3) < 0.01, "waveform: RMS and peak from PCM", String(format: "rms=%.3f peak=%.3f", analysed[0].rms, analysed[0].peak))
        var wfSine = WaveformLevels(capacity: 64)
        wfSine.ingest(samples: sine)
        try check(wfSine.bars.count == 12 && (wfSine.bars.max() ?? 0) > 0.5 && wfSine.bars.allSatisfy { $0 >= 0 && $0 <= 1 }, "waveform: real PCM maps to bounded bars")
        wfSine.ingest(samples: [Float](repeating: 0, count: 512 * 3))
        try check(wfSine.bars.suffix(3).allSatisfy { $0 > 0 && $0 < (wfSine.bars.max() ?? 0) }, "waveform: trailing silence shows decay, not noise")

        // --- Backup archive ---
        let encoded = try ProjectArchiveCodec.encode(p, date: Date(timeIntervalSince1970: 1_800_000_000))
        try check(encoded.contains("goftar.project-archive.v1") && encoded.contains("CUSTOM CUE"), "archive: schema and cues encoded")
        let decodedArchive = try ProjectArchiveCodec.decode(encoded)
        try check(decodedArchive.project.name == p.name && decodedArchive.project.segments.count == 2 && decodedArchive.project.segments[0].speaker == "گوینده ۱", "archive: round trip keeps metadata and speakers")
        try check(decodedArchive.project.segments[0].text == "سلام\u{200C}دنیا، Hello 2026!" && decodedArchive.project.segments[0].originalText == "متن اصلی" && decodedArchive.project.cues?.first?.text == "CUSTOM CUE", "archive: edited text, original text and cues survive")
        func decodeError(_ text: String) -> String {
            do { _ = try ProjectArchiveCodec.decode(text); return "none" } catch { return error.localizedDescription }
        }
        try check(decodeError("") == ProjectArchiveError.empty.localizedDescription, "archive: empty file rejected", decodeError(""))
        try check(decodeError("{\"hello\":1}") == ProjectArchiveError.invalidFormat.localizedDescription, "archive: foreign JSON rejected", decodeError("{\"hello\":1}"))
        try check(decodeError(encoded.replacingOccurrences(of: "goftar.project-archive.v1", with: "goftar.project-archive.v9")).contains("unsupported schema"), "archive: unknown schema rejected")

        var dirty = p
        dirty.segments.append(Segment(id: "seg-a", start: -4, end: -9, text: "clamped", words: [], paraBreakBefore: false))
        dirty.segments[1].start = 8
        dirty.segments[1].end = 2
        dirty.segments[1].speaker = "   "
        dirty.mediaPath = "/definitely/not/a/real/file-\(UUID().uuidString).wav"
        dirty.sourcePath = "/tmp/source.wav"
        dirty.status = .transcribing
        dirty.offset = 99_999
        dirty.name = "  "
        let restored = ProjectArchiveCodec.restoredCopy(from: ProjectArchive(project: dirty), date: Date(timeIntervalSince1970: 1_800_000_100), nameSuffix: " (imported)")
        try check(restored.id != dirty.id && restored.id.hasPrefix("prj-"), "archive: restored project gets fresh ID")
        try check(restored.name == "Imported transcript", "archive: blank name replaced", restored.name)
        try check(Set(restored.segments.map { $0.id }).count == restored.segments.count && restored.segments.filter { $0.id == "seg-a" }.count == 1, "archive: duplicate segment IDs are replaced")
        try check(restored.segments[2].start == 0 && restored.segments[2].end == 0, "archive: negative timings clamped")
        try check(restored.segments[1].start == 8 && restored.segments[1].end == 8, "archive: inverted timings repaired")
        try check(restored.segments[1].speaker == nil, "archive: blank speaker cleared")
        try check(restored.mediaPath == nil && restored.sourcePath == nil, "archive: missing media path dropped")
        try check(restored.status == .ready && restored.offset == 3600, "archive: status normalized and offset clamped")
        try check(restored.cues?.first?.text == "CUSTOM CUE", "archive: cues preserved")
        let restoredDup = ProjectArchiveCodec.restoredCopy(from: ProjectArchive(project: dirty), nameSuffix: " (imported)")
        try check(restoredDup.name.hasSuffix(" (imported)") == false && restoredDup.name == "Imported transcript", "archive: blank name not suffixed")
        try check(dirty.segments.count == 3 && dirty.mediaPath != nil, "archive: source project unchanged by restore validation")
        var named = p
        named.name = "Backup"
        named.mediaPath = nil
        try check(ProjectArchiveCodec.restoredCopy(from: ProjectArchive(project: named), nameSuffix: " (imported)").name == "Backup (imported)", "archive: name suffix used for named projects")

        // --- Responsive layout invariants ---
        try check(LibraryColumns.forWidth(940) == .wide && LibraryColumns.forWidth(939.9) == .medium, "layout: wide/medium library breakpoint")
        try check(LibraryColumns.forWidth(800) == .medium && LibraryColumns.forWidth(799.9) == .compact, "layout: medium/compact library breakpoint")
        try check(LibraryColumns.wide.columnCount == 7 && LibraryColumns.medium.columnCount == 6 && LibraryColumns.compact.columnCount == 4, "layout: column counts by width")
        try check(LibraryColumns.medium.type == false && LibraryColumns.medium.words && LibraryColumns.medium.language, "layout: type column drops first")
        try check(LibraryColumns.compact.words == false && LibraryColumns.compact.language == false && LibraryColumns.compact.duration && LibraryColumns.compact.modified, "layout: compact keeps duration and modified")
        try check(LibraryColumns.compact.secondaryWidth == LibraryColumns.durationWidth + LibraryColumns.modifiedWidth, "layout: compact secondary width")
        try check(LibraryColumns.wide.secondaryWidth == LibraryColumns.wordsWidth + LibraryColumns.durationWidth + LibraryColumns.languageWidth + LibraryColumns.typeWidth + LibraryColumns.modifiedWidth, "layout: wide secondary width")
        try check(StudioLayout.clampedSidebarWidth(-10) == 180 && StudioLayout.clampedSidebarWidth(500) == 320, "layout: sidebar clamp")
        try check(StudioLayout.clampedSidebarWidth(.nan) == StudioLayout.sidebarDefaultWidth && StudioLayout.clampedSidebarWidth(240.4) == 240, "layout: sidebar rounding and NaN")
        try check(StudioLayout.contentWidth(windowWidth: 1000, sidebarWidth: 212, collapsed: false) == 782, "layout: content width at minimum window", "\(StudioLayout.contentWidth(windowWidth: 1000, sidebarWidth: 212, collapsed: false))")
        try check(StudioLayout.contentWidth(windowWidth: 1100, sidebarWidth: 212, collapsed: false) == 882, "layout: medium library at 1100 window")
        try check(StudioLayout.contentWidth(windowWidth: 1000, sidebarWidth: 300, collapsed: false) == 694, "layout: compact toolbar at widest sidebar")
        try check(StudioLayout.contentWidth(windowWidth: 1000, sidebarWidth: 212, collapsed: true) == 940, "layout: collapsed sidebar widens content to wide library")
        try check(StudioLayout.contentWidth(windowWidth: 1000, sidebarWidth: 212, collapsed: false) >= StudioLayout.libraryMediumFilterMinWidth, "layout: segmented filter fits default content width")
        try check(StudioLayout.contentWidth(windowWidth: 1000, sidebarWidth: 300, collapsed: false) < StudioLayout.libraryMediumFilterMinWidth, "layout: filter collapses to menu below 740")
        try check(LibraryColumns.forWidth(StudioLayout.contentWidth(windowWidth: 1000, sidebarWidth: 212, collapsed: false)) == .compact, "layout: minimum window uses compact columns")
        try check(LibraryColumns.forWidth(StudioLayout.contentWidth(windowWidth: 1000, sidebarWidth: 212, collapsed: true)) == .wide, "layout: collapsed minimum window shows all columns")
        try check(StudioLayout.studioInspectorMinWidth == 900 && StudioLayout.modelsInspectorMinWidth == 680, "layout: inspector breakpoints")

        // --- Localisation parity and copy menu keys ---
        let counts = L10n.shared.languageCount
        try check(counts.en == counts.fa && counts.en >= 552, "l10n: en/fa key parity", "\(counts.en)/\(counts.fa)")
        for kind in TranscriptCopyKind.allCases {
            let key = kind.titleKey
            try check(L10n.shared.has(key) && L10n.shared.string(key, .fa) != key && L10n.shared.string(key, .en) != key, "l10n: \(key) present in en and fa")
        }
        for key in ["copy.paragraph", "copy.paragraphAs", "copy.selected", "copy.selectedAs", "copy.transcriptAs", "copy.menu", "copy.menuHelp", "copy.exportHelp", "copy.original", "copy.none", "copy.done.text", "copy.done.timestamps", "copy.done.speakers", "copy.done.markdown", "copy.done.subtitles", "copy.done.export", "live.paused", "live.pausedNote", "settings.reduceMotionNote", "library.rowMenu", "nav.resize"] {
            try check(L10n.shared.has(key) && L10n.shared.string(key, .fa) != key, "l10n: phase three key \(key) present")
        }

        // --- Undo snapshots through the shared UndoManager stack ---
        let box = UndoBox(base)
        let editedProject = p
        box.record(editedProject, action: "Edit Transcript")
        try check(box.value == editedProject && box.value != base, "undo: snapshot differs from base")
        try check(box.um.canUndo && box.um.undoActionName == "Edit Transcript", "undo: action name registered", box.um.undoActionName)
        box.um.undo()
        try check(box.value == base, "undo: restores previous transcript snapshot")
        try check(box.um.canRedo, "undo: redo becomes available")
        box.um.redo()
        try check(box.value == editedProject, "undo: redo restores edited transcript")
        let noop = UpdateSnapshot(base, base)
        try check(noop.shouldRecord == false && UpdateSnapshot(base, editedProject).shouldRecord == true, "undo: no-op edits are skipped")
    }
}

/// Mirrors AppState.updateSelectedProject's snapshot decision: only register undo when the project changed.
struct UpdateSnapshot {
    let before: Project
    let after: Project
    init(_ before: Project, _ after: Project) { self.before = before; self.after = after }
    var shouldRecord: Bool { before != after }
}


extension SelfTest {
    static func meterChecks(_ pcm: [Float]) throws {
        let step = WaveformLevels.liveWindow
        func measured(_ pcm: [Float], stride count: Int) -> WaveformSnapshot {
            var meter = WaveformLevels()
            for i in stride(from: 0, to: pcm.count, by: count) {
                meter.ingest(samples: Array(pcm[i..<min(i + count, pcm.count)]), barSamples: step)
            }
            return meter.snapshot
        }
        let source = pcm
        let single = measured(pcm, stride: pcm.count)
        try check(single == measured(pcm, stride: 1371) && single == measured(pcm, stride: 217), "live meter independent of callback boundaries")
        try check(single.end == pcm.count / step && single.frames.count == 512 && single.start > 0, "fixed 10 ms meter retains bounded history")
        try check(source == pcm, "visual analysis leaves PCM intact")
        let peaks = [Float(0.012), 1, 3].map { gain in
            measured(pcm.map { $0 * gain }, stride: 941).frames.map(\.crest).max() ?? 0
        }
        try check(peaks[0] > 0.1 && peaks[0] < peaks[1] && peaks[1] < peaks[2] && peaks[2] <= 1, "quiet, ordinary and loud speech have distinct visual peaks", "\(peaks)")
        let silence = measured([Float](repeating: 0, count: 15_997), stride: 941)
        try check(silence.frames.allSatisfy { $0 == .silence }, "meter does not animate digital silence")
        let noise = measured([Float](repeating: 0.003, count: 64_000), stride: 1341)
        try check(noise.frames.suffix(100).allSatisfy { $0 == .silence }, "stationary -50 dB floor settles")
        let clipped = measured([Float](repeating: -2, count: 32_000) + [.nan, .infinity] + [Float](repeating: 0, count: 24_000), stride: 779)
        try check(clipped.frames.allSatisfy { (0...1).contains($0.crest) && $0.level <= $0.crest && $0.peak <= 1 } &&
                  clipped.frames.last == .silence, "clipped and non-finite visual samples remain bounded and decay")
        var pulse = [Float](repeating: 0, count: 100_000)
        pulse[77_123] = 0.95
        let overview = try WaveformSnapshot.overview(PCMSource(samples: pulse), bins: 100)
        try check(overview.frames.enumerated().allSatisfy { ($0.offset == 77) == ($0.element.crest > 0) },
                  "overview places a single peak in its actual time bin")
        try check(try WaveformSnapshot.overview(PCMSource(samples: [])).frames.isEmpty, "empty input has no completed waveform")
        try check(try WaveformSnapshot.overview(PCMSource(samples: [0.2])).frames.count == 1, "one-sample overview is bounded")
    }
}
