#if GOFTAR_REVIEW
// Deterministic in-app window snapshots for visual QA (no screen-recording permission needed).
// Activated with: GoftarStudio --snapshot <dir> [--snapshot-mode core|persian|states|phase3|all]
import SwiftUI
import AppKit
import GoftarKit

@MainActor
enum SnapshotRunner {
    static func sleep(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }

    static func mainWindow() -> NSWindow? {
        NSApp.windows.first(where: {
            $0.isVisible && $0.contentView != nil && $0.sheetParent == nil && !$0.className.lowercased().contains("popover")
                && $0.frame.width >= 900
        }) ?? NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.sheetParent == nil })
    }

    static func snapshotView(_ view: NSView) -> NSBitmapImageRep? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    static func captureNow(to dir: URL, name: String) {
        guard let window = mainWindow(), let view = window.contentView else { return }
        window.displayIfNeeded()
        guard let rep = snapshotView(view), let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: dir.appendingPathComponent(name + ".png"))
    }

    static func capture(to dir: URL, name: String, after delay: UInt64 = 140) async {
        AppDelegate.sharedState?.toast = nil
        await sleep(delay)
        captureNow(to: dir, name: name)
    }

    /// Captures a visible sheet or popover window's own content view.
    static func captureAux(to dir: URL, name: String, classNameContains: String? = nil) async {
        await sleep(450)
        let aux = NSApp.windows.first(where: { w in
            guard w.isVisible, w.contentView != nil, w !== mainWindow() else { return false }
            if let needle = classNameContains { return w.className.lowercased().contains(needle) || (w.sheetParent != nil && needle == "sheet") }
            return w.sheetParent != nil || w.className.lowercased().contains("popover")
        })
        guard let window = aux, let view = window.contentView else { return }
        window.displayIfNeeded()
        guard let rep = snapshotView(view), let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: dir.appendingPathComponent(name + ".png"))
    }

    static func setSidebar(_ app: AppState, collapsed: Bool) async {
        var guardCount = 0
        while app.sidebarCollapsed != collapsed && guardCount < 4 {
            app.toggleSidebar()
            await sleep(260)
            guardCount += 1
        }
        await sleep(240)
    }

    static func setWindow(_ w: CGFloat, _ h: CGFloat) async {
        if let window = mainWindow() {
            window.setFrame(NSRect(x: 60, y: 40, width: w, height: h), display: true)
        }
        await sleep(420)
    }

    static func run(dir: String, mode: String) async {
        guard let app = AppDelegate.sharedState else { exit(1) }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if mode.hasPrefix("phase4") {
            await PhaseFourChecks.run(app, out: out, mode: mode)
            exit(0)
        }
        #if GOFTAR_COMPARISON
        if mode == "waves" || mode == "wave-stills" || mode == "motion" {
            await captureWaveforms(app, out: out, mode: mode)
            exit(0)
        }
        #endif
        await sleep(900)

        await setWindow(1360, 900)
        await sleep(300)

        let env = ProcessInfo.processInfo.environment
        let fixtureDir = env["GOFTAR_FIXTURE_DIR"] ?? Bundle.main.bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("web/tests/fixtures").path
        await ensureSampleData(app, fixtureDir: fixtureDir)
        let preferred = app.projects.first(where: { $0.name.contains("long-fa") })?.id
            ?? app.projects.first(where: { $0.name.contains("fa-scientists") })?.id
            ?? app.projects.first?.id
        if app.selectedProjectID == nil { app.selectedProjectID = preferred }

        let doCore = mode == "core" || mode == "all"
        let doPersian = mode == "persian" || mode == "all"
        let doStates = mode == "states" || mode == "all"
        let doPhase3 = mode == "phase3" || mode == "all"

        if mode == "menu" {
            app.applySettings { $0.uiLanguage = .en; $0.theme = .light }
            let preferred = app.projects.first(where: { $0.name.contains("long-fa") })?.id ?? app.projects.first?.id
            if let id = preferred { app.openProject(id) }
            app.go(.studio)
            await sleep(600)
            await captureCopyMenu(app, to: out)
            exit(0)
        }

        if doCore {
            for scheme in [ThemeMode.light, .dark] {
                app.applySettings { $0.uiLanguage = .en; $0.theme = scheme }
                await sleep(350)
                for screen in [Screen.live, .media, .studio, .library, .models, .settings] {
                    let before = Set(app.projects.map { $0.id })
                    let keepSelection = app.selectedProjectID
                    await prepare(app, screen: screen, fixtureDir: fixtureDir)
                    app.toast = nil
                    app.go(screen)
                    if screen == .settings { app.settingsSection = .general }
                    await sleep(650)
                    if screen == .media { await sleep(1100) }
                    await capture(to: out, name: "\(screen.rawValue)-\(scheme == .light ? "light" : "dark")-en")
                    if screen == .media {
                        cleanupJobs(app)
                        await dropProjects(app, notIn: before)
                        app.selectedProjectID = keepSelection
                        app.toast = nil
                        await sleep(200)
                    }
                }
                // About section in dark
                if scheme == .dark {
                    app.toast = nil
                    app.go(.settings); app.settingsSection = .about
                    await sleep(500)
                    await capture(to: out, name: "settings-about-dark-en")
                }
            }
        }

        if doPersian {
            for scheme in [ThemeMode.light, .dark] {
                app.applySettings { $0.uiLanguage = .fa; $0.theme = scheme }
                await sleep(450)
                for screen in [Screen.live, .studio, .library, .models, .settings, .media] {
                    let before = Set(app.projects.map { $0.id })
                    let keepSelection = app.selectedProjectID
                    await prepare(app, screen: screen, fixtureDir: fixtureDir)
                    app.toast = nil
                    app.go(screen)
                    if screen == .settings { app.settingsSection = scheme == .light ? .general : .appearance }
                    await sleep(700)
                    if screen == .media { await sleep(1100) }
                    await capture(to: out, name: "\(screen.rawValue)-\(scheme == .light ? "light" : "dark")-fa")
                    if screen == .media {
                        cleanupJobs(app)
                        await dropProjects(app, notIn: before)
                        app.selectedProjectID = keepSelection
                        app.toast = nil
                        await sleep(200)
                    }
                }
            }
        }

        if doStates {
            app.applySettings { $0.uiLanguage = .en; $0.theme = .light }
            await sleep(300)
            // Appearance, privacy, diagnostics, storage settings
            for (section, name) in [(SettingsSection.appearance, "appearance"), (.subtitles, "subtitles"), (.storage, "storage"), (.privacy, "privacy"), (.diagnostics, "diagnostics")] {
                app.toast = nil
                app.go(.settings); app.settingsSection = section
                await sleep(600)
                await capture(to: out, name: "settings-\(name)-light-en")
            }
            // Studio subtitles tab and original view
            if let p = app.selectedProject {
                app.openProject(p.id)
                app.studioTab = .subtitles
                await sleep(650)
                await capture(to: out, name: "studio-subtitles-light-en")
                app.studioTab = .transcript
                app.findOpen = true
                await sleep(500)
                await capture(to: out, name: "studio-find-light-en")
                app.findOpen = false
            }
            // Library grid and search
            app.go(.library); app.libraryLayout = .grid
            await sleep(600)
            await capture(to: out, name: "library-grid-light-en")
            app.libraryLayout = .list
            // Live done state with a real take if seed provided
            app.go(.live)
            await sleep(400)
            // Reduced width responsive snapshot
            if let window = mainWindow() {
                window.setFrame(NSRect(x: 60, y: 40, width: 1040, height: 720), display: true)
                app.go(.studio)
                await sleep(700)
                await capture(to: out, name: "studio-narrow-light-en")
                app.toggleSidebar()
                await sleep(600)
                await capture(to: out, name: "studio-collapsed-light-en")
                app.toggleSidebar()
                window.setFrame(NSRect(x: 60, y: 40, width: 1360, height: 900), display: true)
            }
        }

        if doPhase3 {
            await runPhase3(app, out: out, fixtureDir: fixtureDir)
        }

        // Restore a neutral state before exit
        app.applySettings { $0.uiLanguage = .en; $0.theme = .system }
        await sleep(200)
        FileHandle.standardOutput.write(Data("snapshot-done\n".utf8))
        exit(0)
    }

    // MARK: Phase Three responsive, state and clipboard coverage

    static func runPhase3(_ app: AppState, out: URL, fixtureDir: String) async {
        app.applySettings { $0.uiLanguage = .en; $0.theme = .light; $0.reduceMotion = false }
        await setSidebar(app, collapsed: false)
        app.setSidebarWidth(212)
        app.toast = nil
        app.libraryLayout = .list
        app.libraryQuery = ""
        app.libraryFilter = .all
        await setWindow(1360, 900)
        await sleep(350)

        // --- Library width sweep + sidebar states (English light) ---
        if let p = app.projects.first(where: { $0.name.contains("long-fa") }) ?? app.projects.first { app.selectedProjectID = p.id }
        app.go(.library)
        await sleep(500)
        await capture(to: out, name: "p3-library-wide-light-en")

        // Sidebar resized to its maximum and persisted into ui-state on release-equivalent call.
        app.setSidebarWidth(300)
        await sleep(450)
        await capture(to: out, name: "p3-library-sidebar300-light-en")
        app.setSidebarWidth(212)

        await setWindow(1120, 780)   // content 902 → medium columns, compact filter menu
        await capture(to: out, name: "p3-library-medium-light-en")

        await setWindow(1000, 660)   // minimum window: content 782 → compact columns
        await capture(to: out, name: "p3-library-min-light-en")

        // Compact toolbar: minimum window with the widest sidebar leaves content 694 (< 740).
        app.setSidebarWidth(300)
        await sleep(450)
        await capture(to: out, name: "p3-library-min-sidebar300-light-en")
        app.setSidebarWidth(212)
        await sleep(350)

        await setSidebar(app, collapsed: true)   // collapsed at minimum size: content 940 → wide columns
        await capture(to: out, name: "p3-library-min-collapsed-light-en")
        await setSidebar(app, collapsed: false)

        // Sidebar collapsed at the default size
        await setWindow(1360, 900)
        await setSidebar(app, collapsed: true)
        await capture(to: out, name: "p3-library-collapsed-light-en")
        await setSidebar(app, collapsed: false)

        // Empty library and no-results states
        app.toast = nil
        let allProjects = app.projects
        app.projects = []
        await sleep(500)
        await capture(to: out, name: "p3-library-empty-light-en")
        app.projects = allProjects
        await sleep(300)
        app.libraryQuery = "zzzz-no-match"
        await sleep(450)
        await capture(to: out, name: "p3-library-noresults-light-en")
        app.libraryQuery = ""

        // Grid at minimum window
        await setWindow(1000, 660)
        app.libraryLayout = .grid
        await sleep(500)
        await capture(to: out, name: "p3-library-grid-min-light-en")
        app.libraryLayout = .list
        await setWindow(1360, 900)

        // Persian RTL library: normal and narrow, light and dark
        app.applySettings { $0.uiLanguage = .fa; $0.theme = .light }
        app.libraryLayout = .list
        await sleep(550)
        await capture(to: out, name: "p3-library-wide-light-fa")
        await setWindow(1000, 660)
        await capture(to: out, name: "p3-library-min-light-fa")
        await setSidebar(app, collapsed: true)
        await capture(to: out, name: "p3-library-min-collapsed-light-fa")
        await setSidebar(app, collapsed: false)
        await setWindow(1360, 900)
        app.applySettings { $0.theme = .dark }
        await sleep(550)
        await capture(to: out, name: "p3-library-wide-dark-fa")
        app.applySettings { $0.uiLanguage = .en; $0.theme = .light }
        await sleep(450)

        // --- Settings recording (input device picker) + appearance (Reduce Motion) ---
        app.go(.settings); app.settingsSection = .recording
        await sleep(550)
        await capture(to: out, name: "p3-settings-recording-light-en")
        app.settingsSection = .appearance
        await sleep(450)
        await capture(to: out, name: "p3-settings-appearance-light-en")
        app.applySettings { $0.uiLanguage = .fa; $0.theme = .dark }
        app.settingsSection = .recording
        await sleep(550)
        await capture(to: out, name: "p3-settings-recording-dark-fa")
        app.applySettings { $0.uiLanguage = .en; $0.theme = .light }
        await sleep(350)

        // --- Models at minimum window (inspector collapses) ---
        await setWindow(1000, 660)
        app.go(.models)
        await sleep(550)
        await capture(to: out, name: "p3-models-min-light-en")
        await setWindow(1360, 900)

        // --- Media empty state ---
        app.go(.media)
        let savedJobs = app.jobs
        app.jobs = []
        await sleep(500)
        await capture(to: out, name: "p3-media-empty-light-en")
        app.jobs = savedJobs
        await sleep(250)

        // --- Live states: idle, recording, paused, processing, completed, denied, error ---
        app.go(.live)
        await sleep(450)
        await simulateLive(app, state: "idle", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-idle-light-en")

        await simulateLive(app, state: "listening", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-recording-light-en")

        await simulateLive(app, state: "paused", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-paused-light-en")

        await simulateLive(app, state: "processing", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-processing-light-en")

        await simulateLive(app, state: "completed", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-completed-light-en")

        await simulateLive(app, state: "denied", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-denied-light-en")

        await simulateLive(app, state: "error", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-error-light-en")

        // Dark + Persian recording state
        app.applySettings { $0.uiLanguage = .fa; $0.theme = .dark }
        await sleep(400)
        await simulateLive(app, state: "listening", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-recording-dark-fa")
        await simulateLive(app, state: "paused", fixtureDir: fixtureDir)
        await capture(to: out, name: "p3-live-paused-dark-fa")
        await simulateLive(app, state: "idle", fixtureDir: fixtureDir)
        app.applySettings { $0.uiLanguage = .en; $0.theme = .light }
        await sleep(350)

        // --- Studio responsive, selection and Persian RTL ---
        let preferred = app.projects.first(where: { $0.name.contains("long-fa") })?.id
            ?? app.projects.first(where: { $0.name.contains("fa-scientists") })?.id
            ?? app.projects.first?.id
        if let id = preferred { app.openProject(id) }
        app.toast = nil
        app.go(.studio)
        await sleep(550)
        if let p = app.selectedProject, let first = p.segments.first {
            app.selectSegment(first.id, toggle: false)
            await sleep(400)
            await capture(to: out, name: "p3-studio-selected-light-en")
            app.clearSegmentSelection()
            app.selectSegment(first.id, toggle: false)
            if p.segments.count > 1 { app.selectSegment(p.segments[1].id, toggle: true) }
            await sleep(400)
            await capture(to: out, name: "p3-studio-multiselect-light-en")
            app.clearSegmentSelection()
        }

        // Persian Studio normal + narrow + minimum
        app.applySettings { $0.uiLanguage = .fa; $0.theme = .light }
        await sleep(500)
        if let p = app.selectedProject, let first = p.segments.first {
            app.selectSegment(first.id, toggle: false)
        }
        await capture(to: out, name: "p3-studio-wide-light-fa")
        app.clearSegmentSelection()
        await setWindow(1000, 660)
        await setWindow(1040, 720)
        await capture(to: out, name: "p3-studio-narrow-light-fa")
        await setWindow(1000, 660)
        await capture(to: out, name: "p3-studio-min-light-fa")
        // Inspector popover in the narrow layout
        app.inspectorPopoverVisible = true
        await captureAux(to: out, name: "p3-studio-inspector-popover-light-fa")
        app.inspectorPopoverVisible = false
        await sleep(300)
        // Collapsed sidebar at minimum width widens Studio enough for the inline inspector.
        await setSidebar(app, collapsed: true)
        await capture(to: out, name: "p3-studio-min-collapsed-light-fa")
        await setSidebar(app, collapsed: false)
        // Dark Persian Studio wide
        await setWindow(1360, 900)
        app.applySettings { $0.theme = .dark }
        await sleep(500)
        await capture(to: out, name: "p3-studio-wide-dark-fa")
        app.applySettings { $0.uiLanguage = .en; $0.theme = .light }
        await sleep(450)

        // --- Copy menu (native NSMenu, captured while open) ---
        await captureCopyMenu(app, to: out)

        // --- Sheets: Export composer, About, Licences ---
        await setWindow(1360, 900)
        app.exportFormat = .srt
        app.exportSheet = true
        await captureAux(to: out, name: "p3-export-sheet-light-en", classNameContains: "sheet")
        app.exportSheet = false
        await sleep(350)
        app.showAbout = true
        await captureAux(to: out, name: "p3-about-sheet-light-en", classNameContains: "sheet")
        app.showAbout = false
        await sleep(350)
        app.showLicences = true
        await captureAux(to: out, name: "p3-licences-sheet-light-en", classNameContains: "sheet")
        app.showLicences = false
        await sleep(300)
    }

    static func fixtureWords() -> (committed: [AsrWord], partial: [AsrWord]) {
        let sentences = [
            "به گفته دانشمندان، انفجار ناشی از این برخورد بسیار گسترده بود.",
            "این رویداد در فاصلهٔ بسیار دوری از زمین رخ داده و پژوهشگران با تلسکوپ‌های جدید آن را ثبت کرده‌اند.",
            "نتیجهٔ این مشاهده می‌تواند درک ما از شکل‌گیری کهکشان‌ها را برای سال‌ها تغییر دهد."
        ]
        var out: [AsrWord] = []
        var t = 0.4
        for s in sentences {
            for w in s.split(separator: " ") {
                out.append(AsrWord(text: String(w), start: t, end: t + 0.34))
                t += 0.36
            }
        }
        let split = max(0, out.count - 5)
        return (Array(out.prefix(split)), Array(out.suffix(from: split)))
    }

    static func fixtureWaveform(fixtureDir: String) -> WaveformSnapshot {
        let url = URL(fileURLWithPath: fixtureDir + "/audio/fa-scientists.wav")
        guard let decoded = try? AudioDecoder.decodeFileSyncPreview(url: url) else { return .empty }
        var levels = WaveformLevels()
        levels.ingest(samples: decoded, barSamples: WaveformLevels.liveWindow)
        return levels.snapshot
    }

    static func simulateLive(_ app: AppState, state: String, fixtureDir: String) async {
        app.capture.stop()
        let (committed, partial) = fixtureWords()
        let bars = fixtureWaveform(fixtureDir: fixtureDir)
        app.liveLanguageOption = "fa"
        app.liveQuality = .balanced
        app.liveError = nil
        switch state {
        case "idle":
            app.resetLiveState()
        case "listening":
            app.liveWaveform = bars
            app.liveCommitted = Array(committed.prefix(committed.count - 6))
            app.livePartial = partial
            app.liveElapsed = 41.6
            app.liveSavedProjectID = nil
            app.liveStatus = .listening
        case "paused":
            app.liveWaveform = bars
            app.liveCommitted = Array(committed.prefix(committed.count - 6))
            app.livePartial = partial
            app.liveElapsed = 41.6
            app.liveSavedProjectID = nil
            app.liveStatus = .paused
        case "processing":
            app.liveWaveform = bars
            app.liveCommitted = committed
            app.livePartial = []
            app.liveElapsed = 47.2
            app.liveSavedProjectID = nil
            app.liveStatus = .processing
        case "completed":
            app.liveWaveform = bars
            app.liveCommitted = committed
            app.livePartial = []
            app.liveElapsed = 47.2
            app.liveSavedProjectID = app.projects.first(where: { $0.name.contains("fa-scientists") })?.id ?? app.projects.first?.id
            app.liveStatus = .completed
        case "denied":
            app.resetLiveState()
            app.liveStatus = .denied
            app.liveError = AudioError.microphoneDenied.localizedDescription
        case "error":
            app.resetLiveState()
            app.liveStatus = .error
            app.liveError = app.tOr("live.noSignalBody", "No signal was captured. Check the selected input and try again.", "سیگنالی دریافت نشد. ورودی انتخاب‌شده را بررسی کنید و دوباره تلاش کنید.")
        default:
            app.resetLiveState()
        }
        app.toast = nil
        await sleep(420)
    }

    // MARK: Native Copy menu capture

    /// Shows a native AppKit NSMenu mirroring the app's "Copy Transcript As" submenu (same localized
    /// titles, shortcut combinations and speaker-label enablement as AppCommands / TranscriptCopyMenuItems),
    /// captures the system-rendered menu window while it tracks, and composites it over the current
    /// window snapshot. The SwiftUI dropdown itself cannot be rendered offscreen, so the mirror uses the
    /// same data the shipping menu binds. macOS renders the menu panel (items, shortcuts, glass backdrop)
    /// in an "NSGlassEffectWindow" that can be captured as its own process window without screen-recording
    /// permission, but only while the desktop session is unlocked and active; on a locked session
    /// CGWindowListCreateImage returns a black image.
    static func captureCopyMenu(_ app: AppState, to out: URL) async {
        app.toast = nil
        await sleep(250)
        guard let window = mainWindow(), let view = window.contentView, let baseRep = snapshotView(view) else { return }
        let menu = NSMenu(title: "")
        menu.autoenablesItems = false
        let shortcuts: [TranscriptCopyKind: (String, NSEvent.ModifierFlags)] = [
            .cleanText: ("c", [.command, .shift]),
            .paragraphs: ("c", [.command, .option]),
            .continuous: ("c", [.command, .option, .shift]),
            .timestamps: ("t", [.command, .shift]),
            .speakers: ("s", [.command, .shift]),
            .markdown: ("m", [.command, .shift]),
            .srt: ("s", [.command, .option]),
            .vtt: ("v", [.command, .option]),
            .sbv: ("b", [.command, .option])
        ]
        let hasSpeakers = app.selectedProject.map { TranscriptClipboard.hasSpeakers($0) } ?? false
        let kinds = TranscriptCopyKind.allCases
        for (i, kind) in kinds.enumerated() {
            let item = NSMenuItem(title: app.t(kind.titleKey), action: nil, keyEquivalent: shortcuts[kind]?.0 ?? "")
            item.keyEquivalentModifierMask = shortcuts[kind]?.1 ?? []
            item.isEnabled = kind != .speakers || hasSpeakers
            if i == 0 || kind == .markdown { menu.addItem(.separator()) }
            menu.addItem(item)
        }
        let point = NSPoint(x: view.bounds.width - 460, y: view.isFlipped ? 46 : view.bounds.height - 46)
        var panelWindow: NSWindow?
        var panelImage: CGImage?
        let timer = Timer(timeInterval: 0.65, repeats: false) { _ in
            let menuWindows = NSApp.windows.filter { w in
                w.isVisible && w !== window && w.contentView != nil && w.frame.width < window.frame.width * 0.8 && w.frame.width > 80
            }
            // Prefer the glass panel window: it contains the rendered items and shadows.
            panelWindow = menuWindows.first(where: { $0.className.contains("GlassEffect") })
                ?? menuWindows.max(by: { $0.frame.width < $1.frame.width })
            if let pw = panelWindow {
                panelImage = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(pw.windowNumber), [.boundsIgnoreFraming, .bestResolution])
            }
            menu.cancelTracking()
        }
        RunLoop.main.add(timer, forMode: .common)
        _ = menu.popUp(positioning: nil, at: point, in: view)
        timer.invalidate()
        await sleep(220)

        let outURL = out.appendingPathComponent("p3-studio-copy-menu-light-en.png")
        guard let baseCG = baseRep.cgImage, let shot = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: baseRep.pixelsWide, pixelsHigh: baseRep.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let ctx = NSGraphicsContext(bitmapImageRep: shot) else {
            if let data = baseRep.representation(using: .png, properties: [:]) { try? data.write(to: outURL) }
            return
        }
        let pxW = CGFloat(baseRep.pixelsWide), pxH = CGFloat(baseRep.pixelsHigh)
        let scale = pxW / window.frame.width
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        let full = NSRect(x: 0, y: 0, width: pxW, height: pxH)
        NSImage(cgImage: baseCG, size: full.size).draw(in: full)
        if let mw = panelWindow, let img = panelImage {
            let iw = CGFloat(img.width), ih = CGFloat(img.height)
            let dx = (mw.frame.minX - window.frame.minX) * scale
            let dyTop = (window.frame.maxY - mw.frame.maxY) * scale
            let rect = NSRect(x: dx, y: pxH - dyTop - ih, width: iw, height: ih)
            NSImage(cgImage: img, size: NSSize(width: iw, height: ih)).draw(in: rect)
        }
        NSGraphicsContext.restoreGraphicsState()
        if let data = shot.representation(using: .png, properties: [:]) {
            try? data.write(to: outURL)
        }
    }

    static func ensureSampleData(_ app: AppState, fixtureDir: String) async {
        var waitedProvision = 0
        while (app.modelsProvisioning || app.installedModels.count < 2) && waitedProvision < 100 { await sleep(100); waitedProvision += 1 }
        if app.projects.isEmpty {
            let files = ["audio/fa-scientists.wav", "audio/en-islands.wav", "generated/long-fa.wav", "generated/video-fa.mp4"]
            let urls = files.map { URL(fileURLWithPath: fixtureDir + "/" + $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty {
                app.addMediaURLs(urls)
                var waited = 0
                while waited < 1800 {
                    await sleep(250); waited += 1
                    let active = app.jobs.contains { $0.status.isActive || $0.status == .queued }
                    if !active && !app.queueProcessing && app.projects.count >= urls.count { break }
                    if !active && !app.queueProcessing && waited > 20 { break }
                }
                app.refreshProjects()
            }
        }
        if app.selectedProjectID == nil { app.selectedProjectID = app.projects.first?.id }
    }

    static func dropProjects(_ app: AppState, notIn before: Set<String>) async {
        app.refreshProjects()
        for p in app.projects where !before.contains(p.id) { app.deleteProject(p.id) }
        app.refreshProjects()
    }

    static func prepare(_ app: AppState, screen: Screen, fixtureDir: String) async {
        if screen == .studio {
            let preferred = app.projects.first(where: { $0.name.contains("long-fa") })?.id
                ?? app.projects.first(where: { $0.name.contains("fa-scientists") })?.id
                ?? app.projects.first?.id
            if let id = preferred { app.selectedProjectID = id }
        }
        if screen == .media, app.jobs.isEmpty {
            let files = ["\(fixtureDir)/audio/fa-scientists.wav", "\(fixtureDir)/audio/en-islands.wav", "\(fixtureDir)/generated/video-fa.mp4", "\(fixtureDir)/generated/meeting-2tracks.mkv"]
            let urls = files.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty { app.addMediaURLs(urls) }
        }
    }

    static func cleanupJobs(_ app: AppState) {
        for j in app.jobs where j.status.isActive || j.status == .queued { app.cancelJob(j.id) }
        app.jobs.removeAll()
        app.refreshProjects()
    }

    static func selfTest() async {
        guard let app = AppDelegate.sharedState else { exit(1) }
        var report: [String] = []
        report.append("screen=\(app.screen.rawValue)")
        report.append("projects=\(app.projects.count)")
        report.append("installed=\(app.installedModels.map { $0.id }.joined(separator: ","))")
        report.append("strings=\(L10n.shared.languageCount.en)/\(L10n.shared.languageCount.fa)")
        report.append("db=\(AppPaths.databaseURL.path)")
        report.append("devices=\(app.inputDevices.count)")
        FileHandle.standardOutput.write(Data((report.joined(separator: "\n") + "\n").utf8))
        exit(0)
    }
}

extension AudioDecoder {
    /// Screenshot helper only: synchronously decodes short fixture WAV PCM so simulated Live states use real amplitudes.
    static func decodeFileSyncPreview(url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        guard data.count > 12 else { return [] }
        func u16(_ o: Int) -> Int { Int(UInt16(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt16.self) })) }
        func u32(_ o: Int) -> Int { Int(UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) })) }
        var off = 12
        var formatTag = 1, channels = 1, bitsPerSample = 16
        var dataStart = 0, dataSize = 0
        while off + 8 <= data.count {
            let id = String(bytes: data[off..<(off + 4)], encoding: .ascii) ?? ""
            let size = u32(off + 4)
            if id == "fmt " {
                formatTag = u16(off + 8); channels = max(1, u16(off + 10)); bitsPerSample = u16(off + 22)
            } else if id == "data" {
                dataStart = off + 8; dataSize = min(size, data.count - dataStart); break
            }
            off += 8 + size + (size & 1)
        }
        guard dataSize > 0 else { return [] }
        var out: [Float] = []
        if formatTag == 3 && bitsPerSample == 32 {
            let frames = dataSize / (4 * channels)
            out.reserveCapacity(frames)
            for f in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels {
                    let raw = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: dataStart + (f * channels + c) * 4, as: UInt32.self) }
                    sum += Float(bitPattern: UInt32(littleEndian: raw))
                }
                out.append(sum / Float(channels))
            }
        } else if formatTag == 1 && bitsPerSample == 16 {
            let frames = dataSize / (2 * channels)
            out.reserveCapacity(frames)
            for f in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels {
                    let raw = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: dataStart + (f * channels + c) * 2, as: UInt16.self) }
                    sum += Float(Int16(bitPattern: UInt16(littleEndian: raw))) / 32768.0
                }
                out.append(sum / Float(channels))
            }
        }
        return out
    }
}
#endif
