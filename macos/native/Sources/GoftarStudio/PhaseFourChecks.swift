#if GOFTAR_REVIEW
// Runs only against a fresh, explicitly chosen test support directory. Tests use
// a private named pasteboard, real SQLite and file I/O, and no microphone input.
import SwiftUI
import AppKit
import GoftarKit
import SQLite3

@MainActor
final class PhaseFourChecks {
    let app: AppState
    let out: URL
    let fixtures: URL
    let media: URL
    var checks: [String] = []
    var screens: [String] = []
    var window: NSWindow { SnapshotRunner.mainWindow()! }

    init(_ app: AppState, _ out: URL, fixtures: URL, media: URL) {
        self.app = app
        self.out = out
        self.fixtures = fixtures
        self.media = media
    }

    static func run(_ app: AppState, out: URL, mode: String) async {
        let env = ProcessInfo.processInfo.environment
        guard let a = env["GOFTAR_FIXTURE_DIR"], let b = env["GOFTAR_TEST_MEDIA"],
              let support = env["GOFTAR_SUPPORT_DIR"], !support.isEmpty,
              AppPaths.supportDir.lastPathComponent.hasPrefix("gui-"),
              app.projects.isEmpty, SnapshotRunner.mainWindow() != nil else {
            print("Use a new gui- test directory and the local fixture paths.")
            exit(2)
        }
        let qa = PhaseFourChecks(app, out, fixtures: URL(fileURLWithPath: a), media: URL(fileURLWithPath: b))
        do {
            try await qa.wait("First launch provisions both language packs") {
                !app.modelsProvisioning && Set(app.installedModels.map(\.id)) == ["fa", "en-ru-uk"]
            }
            try qa.check(AudioDecoder.bundledReaderAvailable, "The app resolves its nested reader")
            try qa.check(try app.projectStore.all().isEmpty, "Fresh library")
            for art in Ink.allCases {
                for scheme in [ColorScheme.light, .dark] {
                    let one = art.image(scheme: scheme, scale: 1)
                    let two = art.image(scheme: scheme, scale: 2)
                    try qa.check(one?.width == 360 && one?.height == 200 && two?.width == 720 && two?.height == 400,
                                 "\(art.rawValue) at 1x and 2x in \(scheme)")
                }
            }
            try qa.check(LegalTexts.items.allSatisfy { LegalTexts.text($0.file).count > 300 }, "All bundled licence texts are readable")
            app.applySettings { $0.uiLanguage = .en; $0.theme = .light; $0.reduceMotion = true }
            await qa.size()
            switch mode {
            case "phase4-live": try await qa.live()
            case "phase4-recovery": try await qa.recovery()
            case "phase4-metrics": try await qa.metrics()
            case "phase4-settings": try await qa.settings()
            case "phase4-studio": try await qa.studio()
            case "phase4-models": try await qa.models()
            case "phase4-surfaces": try await qa.surfaces()
            default: throw EngineError("Unknown review check")
            }
            try qa.check(AppInfo.isReviewBundle && qa.window.frameAutosaveName.isEmpty && AppState.legacyStartScreen == nil,
                         "Isolated runs use separate SwiftUI defaults and disable AppKit frame autosaving")
            app.transcriptPasteboard.releaseGlobally()
            let evidence: [String: Any] = ["passed": qa.checks.count, "checks": qa.checks, "windows": qa.screens,
                "mode": mode, "input": "local files and fixture PCM", "microphoneActivated": false,
                "backingScale": qa.window.backingScaleFactor]
            try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
                .write(to: out.appendingPathComponent("checks.json"))
            print("Native checks passed \(qa.checks.count) · \(qa.screens.count) captures")
        } catch {
            print("Native check failed after \(qa.checks.count)", error, app.errorMessage ?? "")
            exit(1)
        }
    }

    func check(_ ok: Bool, _ name: String) throws {
        if !ok { throw EngineError(name) }
        checks.append(name)
    }

    func wait(_ name: String, timeout: Int = 20, _ condition: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !condition() && start.duration(to: .now) < .seconds(timeout) {
            await SnapshotRunner.sleep(20)
        }
        try check(condition(), name)
    }

    func size(_ width: CGFloat = 1360, _ height: CGFloat = 900, collapsed: Bool = false,
              sidebar: CGFloat = 212) async {
        app.sidebarCollapsed = collapsed
        app.setSidebarWidth(sidebar)
        window.setFrame(NSRect(x: 60, y: 40, width: width, height: height), display: true)
        await SnapshotRunner.sleep(200)
    }

    func snap(_ name: String, after ms: UInt64 = 210) async throws {
        app.toast = nil
        await SnapshotRunner.sleep(ms)
        SnapshotRunner.captureNow(to: out, name: name)
        let file = out.appendingPathComponent(name + ".png")
        guard let rep = NSBitmapImageRep(data: try Data(contentsOf: file)) else { throw EngineError("Missing window capture " + name) }
        let expected = Int(window.frame.width * window.backingScaleFactor)
        guard rep.pixelsWide == expected else { throw EngineError("Unexpected width for " + name) }
        screens.append(name)
    }

    func appearance(_ theme: ThemeMode, _ lang: UILanguage) async {
        app.applySettings { $0.uiLanguage = lang; $0.theme = theme; $0.persianDigits = lang == .fa }
        await SnapshotRunner.sleep(180)
    }

    func testTrigger(_ enable: Bool) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(AppPaths.databaseURL.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw EngineError("Unable to open the isolated SQLite file")
        }
        defer { sqlite3_close(db) }
        let sql = enable ?
            "CREATE TRIGGER test_fail BEFORE INSERT ON projects BEGIN SELECT RAISE(ABORT, 'Isolated test write failure'); END" :
            "DROP TRIGGER test_fail"
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw EngineError("Test trigger failed") }
    }

    // The test runner launches this copy with one interrupted disposable take.
    func recovery() async throws {
        try check(app.recoveries.count == 1 && app.showRecovery, "Launch offers the interrupted take")
        try check(app.liveStatus == .ready && app.take.input == nil, "Recovery never starts microphone capture")
        try await wait("Recovery is a native sheet") { self.window.attachedSheet != nil }
        for (scheme, language) in [(ThemeMode.light, UILanguage.en), (.dark, .fa)] {
            await appearance(scheme, language)
            let name = "recovery-\(scheme.rawValue)-\(language.rawValue)"
            await SnapshotRunner.captureAux(to: out, name: name, classNameContains: "sheet")
            try check(FileManager.default.fileExists(atPath: out.appendingPathComponent(name + ".png").path),
                      "Recovery sheet captured in \(language.rawValue)")
            screens.append(name)
        }
        app.postponeRecordings()
        try await wait("Postponement closes the sheet") { self.window.attachedSheet == nil }
        await app.discoverRecordings()
        try check(app.showRecovery && app.recoveries.count == 1, "Postponement allows reopening")
        app.postponeRecordings()
    }

    func live() async throws {
        app.go(.live)
        try check(app.waveformStyle == .goftar && app.liveWaveform == .empty &&
                  app.take.input == nil && app.liveStatus == .ready, "Ready uses no recording source")
        try await snap("live-ready-light-en")
        await appearance(.dark, .en)
        try await snap("live-ready-dark-en")
        await appearance(.dark, .fa)
        try await snap("live-ready-dark-fa")
        await size(1000, 660, sidebar: 320)
        try await snap("live-ready-min-dark-fa")
        await appearance(.light, .en)
        await size(1000, 660, collapsed: true)
        try await snap("live-ready-min-light-en-collapsed")
        await size()
        await appearance(.system, .en)
        for dark in [false, true] {
            // Exercise the inherited appearance without changing macOS preferences.
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await snap(dark ? "live-system-dark" : "live-system-light", after: 380)
            try check(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (dark ? .darkAqua : .aqua),
                      "System appearance follows the inherited app appearance \(dark ? "dark" : "light")")
        }
        NSApp.appearance = nil
        await appearance(.light, .en)
        // Keep a different Library project selected throughout the pending take.
        let other = Project(name: "Other project", kind: .audio, sourceName: "", duration: 0)
        try app.projectStore.save(other)
        app.refreshProjects()
        app.selectedProjectID = other.id
        let wav = try await AudioDecoder.decode(url: fixtures.appendingPathComponent("audio/fa-scientists.wav"))
        let pcm = try wav.pcm.read(0..<wav.pcm.count)
        app.liveQuality = .accurate
        try await app.startFixture(language: "fa")
        var observedPartial = false
        for offset in stride(from: 0, to: pcm.count, by: 1600) {
            try await app.feedMeasuredFixture(Array(pcm[offset..<min(pcm.count, offset + 1600)]))
            if !observedPartial, app.liveWordCounts.provisional >= 2 {
                try check(app.liveWordCounts.committed + app.liveWordCounts.provisional > 0, "Provisional text contributes visible counts")
                try await snap("live-provisional-light-en")
                observedPartial = true
            }
            if offset == 80_000 {
                await appearance(.dark, .fa)
                try await snap("live-active-dark-fa")
                app.pauseLive()
                let before = app.liveWaveform
                app.pushFixture([1, 0, -1])
                try check(app.liveWaveform == before && app.take.count == 81_600, "Paused state freezes and rejects late capture")
                try await snap("live-paused-dark-fa")
                await size(1000, 660, collapsed: true)
                try await snap("live-paused-min-dark-fa-collapsed")
                app.resumeFixture()
            }
        }
        try check(observedPartial, "TinyASR returned provisional speech")
        try check(app.fixturePCMMatches(pcm) && abs(app.liveElapsed - 6.6) < 0.001, "All fixture samples delivered, in order, at the original rate")
        // A directory occupying the requested output path forces a real failed write.
        let destination = app.take.file
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        app.stopLive()
        try check(app.liveStatus == .processing, "Processing starts immediately on stop")
        try await wait("Short Persian fixture completed") { self.app.liveStatus == .completed }
        try check(app.hasPendingTake && app.liveStorageError != nil && app.liveSavedProjectID == nil, "A failed WAV write cannot report success")
        try check(await app.saveLiveTake() == nil, "Saving refuses an unavailable audio file")
        try check(!app.discardLiveTake() && app.hasPendingTake, "Discard never deletes a directory occupying the pending file path")
        try FileManager.default.removeItem(at: destination)
        try testTrigger(true)
        let failed = await app.saveLiveTake()
        try testTrigger(false)
        try check(failed == nil && app.liveSavedProjectID == nil && app.hasPendingTake && app.fixturePCMMatches(pcm), "Rollback retains the audio and pending take")
        try check(try app.projectStore.all().count == 1, "The failed transaction did not insert the take")
        try check(app.liveStorageError == app.t("live.saveError"), "The file succeeded and the failed database transaction is visible")
        try await snap("live-save-failure-min-dark-fa")
        app.newTake()
        try check(app.pendingTakeAction == .newRecording && app.hasPendingTake, "A new take requests a decision before discarding")
        app.pendingTakeAction = nil
        guard let pending = app.liveProject else { throw EngineError("Missing take") }
        try check(pending.quality == .accurate && pending.wordCount > 0, "Take uses the chosen quality and committed words")
        try check(app.outputProject?.id == pending.id && app.outputProject?.id != other.id, "Pending output cannot target another selection")
        for kind in TranscriptCopyKind.allCases {
            let expected = TranscriptClipboard.render(project: pending, kind: kind)
            let copied = app.copyTranscript(kind: kind, confirm: false)
            try check(copied && app.transcriptPasteboard.string(forType: .string) == expected, "Pending pasteboard \(kind.rawValue)")
        }
        try check(app.copySelectedExport() && app.transcriptPasteboard.string(forType: .string) == TranscriptClipboard.render(project: pending, kind: .cleanText),
                  "One-click copy matches plain text")
        for format in ExportFormat.allCases {
            let actual = app.renderSelectedExport(format: format)
            try check(actual?.text == Exporters.render(pending, app.exportOptions(format: format)), "Pending export \(format.rawValue)")
        }
        try check(try app.projectStore.all().count == 1, "Copy and export do not silently persist a take")
        guard let id = await app.saveLiveTake() else { throw EngineError("Successful retry expected " + (app.liveStorageError ?? "")) }
        let again = await app.saveLiveTake()
        try check(id == again && id == pending.id && !app.hasPendingTake, "Retry and repeated saves are idempotent")
        try check(try app.projectStore.load(id)?.segments == pending.segments, "Committed SQLite segments match")
        try check(!app.discardLiveTake() && FileManager.default.fileExists(atPath: destination.path), "A saved take cannot be discarded")
        await size()
        try await snap("live-saved-dark-fa")
        await appearance(.light, .en)
        try await snap("live-saved-light-en")
        await app.openLiveInStudio()
        try check(app.screen == .studio && app.selectedProjectID == id, "Studio opens the saved recording, not an earlier selection")
        app.go(.live)
        app.newTake()

        // A second clean take demonstrates a pending result without a save error.
        try await app.startFixture(language: "fa")
        let second = app.take.file
        try check(second != destination, "Take filenames cannot collide within the same second")
        for i in stride(from: 0, to: pcm.count, by: 1200) {
            try await app.feedMeasuredFixture(Array(pcm[i..<min(i + 1200, pcm.count)]))
        }
        try await snap("live-active-light-en")
        app.stopLive()
        try await wait("Second take completes without saving") { self.app.liveStatus == .completed }
        try check(app.liveStorageError == nil && app.liveError == nil && app.hasPendingTake, "Pending status follows the database, not the WAV write")
        try await snap("live-unsaved-light-en")
        await appearance(.dark, .fa)
        await size(1000, 660, sidebar: 320)
        try await snap("live-unsaved-min-dark-fa")
        try check(app.discardLiveTake() && !FileManager.default.fileExists(atPath: second.path), "Discard removes only the unsaved file")
        try check(FileManager.default.fileExists(atPath: destination.path), "Earlier saved recording remains intact")
        try await app.startFixture(language: "auto")
        try await app.feedMeasuredFixture(Array(pcm.prefix(40_000)))
        app.interruptFixture(app.t("live.routeChanged"))
        try await wait("Interrupted short auto take settled") { self.app.liveStatus == .completed }
        try check(app.liveProject?.duration == 2.5 && app.liveError != nil && app.liveProject?.wordCount ?? 0 > 0,
                  "Auto-detection flushes buffered speech below three seconds")
        try check(app.discardLiveTake(), "Discard recovered take")
        try await app.startFixture(language: "fa")
        try await app.feedMeasuredFixture(Array(pcm.prefix(1200)))
        app.stopLive()
        try await wait("Sub-half-second take presents recovery") { self.app.liveStatus == .nosignal }
        try await snap("live-short-min-dark-fa")
        try check(app.discardLiveTake(), "Discard removes a short take only after an explicit decision")
        // Layout-only states. No system permission or device is changed.
        app.liveStatus = .denied
        try await snap("live-permission-min-dark-fa")
        app.resetLiveState()
        await size()
        app.liveStatus = .listening
        app.liveWaveform = SnapshotRunner.fixtureWaveform(fixtureDir: fixtures.path)
        app.liveElapsed = 6.6
        let words = SnapshotRunner.fixtureWords()
        app.liveCommitted = words.committed
        app.livePartial = ["در", "این", "پژوهش", "از", "James", "Webb", "استفاده", "شد."].map { AsrWord(text: $0, start: 5, end: 6) }
        try await snap("live-mixed-dark-fa")
        app.liveStatus = .processing
        try await snap("live-processing-dark-fa")
        app.resetLiveState()
        await appearance(.light, .en)
        app.liveStatus = .error
        try await snap("live-error-light-en")
        app.resetLiveState()
        app.deleteProject(other.id)
    }
}
#endif
