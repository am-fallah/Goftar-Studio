// Deterministic in-app window snapshots for visual QA (no screen-recording permission needed).
// Activated with: GoftarStudio --snapshot <dir> [--snapshot-mode core|persian|states|all]
import SwiftUI
import AppKit
import GoftarKit

@MainActor
enum SnapshotRunner {
    static func sleep(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }

    static func capture(to dir: URL, name: String) {
        AppDelegate.sharedState?.toast = nil
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.sheetParent == nil }),
              let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: dir.appendingPathComponent(name + ".png"))
    }

    static func run(dir: String, mode: String) async {
        guard let app = AppDelegate.sharedState else { exit(1) }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await sleep(900)

        if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) {
            window.setFrame(NSRect(x: 60, y: 40, width: 1360, height: 900), display: true)
        }
        await sleep(300)

        let env = ProcessInfo.processInfo.environment
        let fixtureDir = env["GOFTAR_FIXTURE_DIR"] ?? "../web/tests/fixtures"
        await ensureSampleData(app, fixtureDir: fixtureDir)
        let preferred = app.projects.first(where: { $0.name.contains("long-fa") })?.id
            ?? app.projects.first(where: { $0.name.contains("fa-scientists") })?.id
            ?? app.projects.first?.id
        if app.selectedProjectID == nil { app.selectedProjectID = preferred }

        let doCore = mode == "core" || mode == "all"
        let doPersian = mode == "persian" || mode == "all"
        let doStates = mode == "states" || mode == "all"

        if doCore {
            for scheme in [ThemeMode.light, .dark] {
                app.applySettings { $0.uiLanguage = .en; $0.theme = scheme }
                await sleep(350)
                for screen in [Screen.live, .media, .studio, .library, .models, .settings] {
                    let before = Set(app.projects.map { $0.id })
                    let keepSelection = app.selectedProjectID
                    await prepare(app, screen: screen, fixtureDir: fixtureDir)
                    app.go(screen)
                    if screen == .settings { app.settingsSection = .general }
                    await sleep(650)
                    if screen == .media { await sleep(1100) }
                    capture(to: out, name: "\(screen.rawValue)-\(scheme == .light ? "light" : "dark")-en")
                    if screen == .media {
                        cleanupJobs(app)
                        await dropProjects(app, notIn: before)
                        app.selectedProjectID = keepSelection
                        await sleep(200)
                    }
                }
                // About section in dark
                if scheme == .dark {
                    app.go(.settings); app.settingsSection = .about
                    await sleep(500)
                    capture(to: out, name: "settings-about-dark-en")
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
                    app.go(screen)
                    if screen == .settings { app.settingsSection = scheme == .light ? .general : .appearance }
                    await sleep(700)
                    if screen == .media { await sleep(1100) }
                    capture(to: out, name: "\(screen.rawValue)-\(scheme == .light ? "light" : "dark")-fa")
                    if screen == .media {
                        cleanupJobs(app)
                        await dropProjects(app, notIn: before)
                        app.selectedProjectID = keepSelection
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
                app.go(.settings); app.settingsSection = section
                await sleep(600)
                capture(to: out, name: "settings-\(name)-light-en")
            }
            // Studio subtitles tab and original view
            if let p = app.selectedProject {
                app.openProject(p.id)
                app.studioTab = .subtitles
                await sleep(650)
                capture(to: out, name: "studio-subtitles-light-en")
                app.studioTab = .transcript
                app.findOpen = true
                await sleep(500)
                capture(to: out, name: "studio-find-light-en")
                app.findOpen = false
            }
            // Library grid and search
            app.go(.library); app.libraryLayout = .grid
            await sleep(600)
            capture(to: out, name: "library-grid-light-en")
            app.libraryLayout = .list
            // Live done state with a real take if seed provided
            app.go(.live)
            await sleep(400)
            // Reduced width responsive snapshot
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) {
                window.setFrame(NSRect(x: 60, y: 40, width: 1040, height: 720), display: true)
                app.go(.studio)
                await sleep(700)
                capture(to: out, name: "studio-narrow-light-en")
                app.toggleSidebar()
                await sleep(600)
                capture(to: out, name: "studio-collapsed-light-en")
                app.toggleSidebar()
                window.setFrame(NSRect(x: 60, y: 40, width: 1360, height: 900), display: true)
            }
        }

        // Restore a neutral state before exit
        app.applySettings { $0.uiLanguage = .en; $0.theme = .system }
        await sleep(200)
        FileHandle.standardOutput.write(Data("snapshot-done\n".utf8))
        exit(0)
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
        FileHandle.standardOutput.write(Data((report.joined(separator: "\n") + "\n").utf8))
        exit(0)
    }
}
