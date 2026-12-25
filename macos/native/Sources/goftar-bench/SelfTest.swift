// Isolated store / engine / persistence self-test, run with GOFTAR_SUPPORT_DIR pointing at a scratch directory.
import Foundation
import GoftarKit
import CTinyASR

enum SelfTest {
    static func check(_ cond: Bool, _ name: String, _ detail: String = "") throws {
        results.append(["check": name, "ok": cond, "detail": detail] as [String: Any])
        if !cond { throw EngineError("Self-test failed: \(name) \(detail)") }
    }
    nonisolated(unsafe) static var results: [[String: Any]] = []

    static func run() async throws {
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

        // 3. Real audio paths when supplied by the test script.
        let env = ProcessInfo.processInfo.environment
        if let faWav = env["GOFTAR_TEST_FA_WAV"], FileManager.default.fileExists(atPath: faWav) {
            let wav = try WAVFile.read(url: URL(fileURLWithPath: faWav))
            var lastProgress = 0.0
            let res = try await engine.transcribeFile(modelId: "fa", language: "fa", beam: 2, pcm: wav.samples, progress: { p, _ in lastProgress = max(lastProgress, p) })
            let resText = res.segments.map { $0.text }.joined(separator: "\n\n")
            try check(!res.segments.isEmpty && resText.count > 5, "Persian file transcription", resText)
            try check(lastProgress > 0.99, "file progress reached completion", String(format: "%.2f", lastProgress))
            try check(res.rtf > 0 && res.rtf < 1, "Persian RTF", String(format: "%.4f", res.rtf))
            try check(res.words.contains { $0.end > $0.start }, "word timestamps present", "\(res.words.count) words")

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
        try pstore.delete(editedProj.id)
        try check(try pstore.load(editedProj.id) == nil, "project delete cascades segments")

        // 7. Staged install, backup, rollback.
        let src = AppPaths.modelPath("fa")
        let tmp = AppPaths.stagingDir.appendingPathComponent("fa-reimport-\(UUID().uuidString).tzf")
        try FileManager.default.copyItem(at: src, to: tmp)
        let metaBefore = store.installedModel("fa")?.meta.sha256 ?? ""
        let imported = try store.importLocal(id: "fa", fileURL: tmp)
        try check(imported.sha256 == metaBefore && imported.catalogVerified, "local import verified against catalogue", String(imported.sha256.prefix(16)))
        try check(store.installedModel("fa")?.hasBackup == true, "previous working copy backed up")
        try check((try store.verify("fa")).ok, "imported copy verifies")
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

        jsonPrint(["ok": true, "checks": results.count, "failed": results.filter { ($0["ok"] as? Bool) != true }.count, "results": results])
    }
}

private extension Project {
    func cursorSettingsMatch(_ other: Project) -> Bool { cueSettings == other.cueSettings }
}
