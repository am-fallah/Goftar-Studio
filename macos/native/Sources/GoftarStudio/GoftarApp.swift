// Application entry point, native menus and lifecycle hooks.
import SwiftUI
import AppKit
import GoftarKit
import UniformTypeIdentifiers

@main
struct GoftarStudioApp: App {
    private var _delegate = SwiftUI.NSApplicationDelegateAdaptor<AppDelegate>(AppDelegate.self)
    private var _app: SwiftUI.StateObject<AppState>
    private var app: AppState { _app.wrappedValue }

    init() {
        let state = AppState()
        _app = SwiftUI.StateObject(wrappedValue: state)
        AppDelegate.sharedState = state
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .frame(minWidth: 1000, minHeight: 660)
                .background(WindowConfigurator())
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 900)
        .commands { AppCommands(app: app) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var sharedState: AppState?
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let dir = args[i + 1]
            let mode = args.firstIndex(of: "--snapshot-mode").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "core"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                Task { @MainActor in await SnapshotRunner.run(dir: dir, mode: mode) }
            }
        } else if args.contains("--selftest-ui") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                Task { @MainActor in await SnapshotRunner.selfTest() }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let media = urls.filter { !$0.hasDirectoryPath }
        guard !media.isEmpty else { return }
        DispatchQueue.main.async {
            AppDelegate.sharedState?.addMediaURLs(media)
            AppDelegate.sharedState?.go(.media)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.sharedState?.flushSave()
        AppDelegate.sharedState?.captureStopOnQuit()
    }
}

/// Configures the hosting NSWindow: full-size content, draggable background, dark titlebar blending.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.title = "Goftar Studio"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.titlebarSeparatorStyle = .none
            w.styleMask.insert(.fullSizeContentView)
            w.isMovableByWindowBackground = true
            w.tabbingMode = .disallowed
            w.backgroundColor = .windowBackgroundColor
            w.minSize = NSSize(width: 1000, height: 660)
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct AppCommands: Commands {
    private var _app: SwiftUI.ObservedObject<AppState>
    private var app: AppState { _app.wrappedValue }

    init(app: AppState) {
        _app = SwiftUI.ObservedObject(wrappedValue: app)
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Goftar Studio") { app.showAbout = true }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { app.go(.settings) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Recording") { app.go(.live); app.beginNewLiveRecording() }
                .keyboardShortcut("n", modifiers: .command)
            Button("Import Audio or Video…") { app.importPanel() }
                .keyboardShortcut("o", modifiers: .command)
            Divider()
            Button("New Transcript") { app.newEmptyTranscript() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(after: .saveItem) {
            Divider()
            Button("Export Transcript…") { app.exportSelected() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(app.selectedProject == nil)
            Button("Copy Transcript") { app.copySelectedExport() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(app.selectedProject == nil)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find in Transcript") { app.openFind() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(app.selectedProject == nil)
            Button("Find and Replace…") { app.openFind(replace: true) }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(app.selectedProject == nil)
            Button("Replace All") { app.replaceAllInTranscript() }
                .keyboardShortcut("g", modifiers: [.command, .option])
                .disabled(app.selectedProject == nil || app.findText.isEmpty)
        }
        CommandGroup(after: .toolbar) {
            Button(app.sidebarCollapsed ? app.t("nav.expand") : app.t("nav.collapse")) { app.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Divider()
            ForEach(Array(Screen.allCases.enumerated()), id: \.offset) { idx, s in
                Button(app.t(s.navKey)) { app.go(s) }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
            }
            Divider()
            Picker(app.t("settings.theme"), selection: app.binding(\.theme)) {
                Text(app.t("settings.system")).tag(ThemeMode.system)
                Text(app.t("settings.light")).tag(ThemeMode.light)
                Text(app.t("settings.dark")).tag(ThemeMode.dark)
            }
        }
        CommandMenu(app.t("models.title")) {
            Button(app.t("models.checkUpdates")) { app.go(.models); app.checkModelUpdates() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button(app.t("models.importLocal")) { app.importModelPanel() }
            Divider()
            Button(app.t("models.verify")) { app.verifyAllInstalled() }
        }
        CommandGroup(replacing: .help) {
            Button("TinyASR on GitHub") { NSWorkspace.shared.open(URL(string: AppInfo.upstreamRepo)!) }
            Button("TinyASR model source on Hugging Face") { NSWorkspace.shared.open(URL(string: "https://huggingface.co/\(AppInfo.hfRepo)")!) }
            Divider()
            Button("View Licences and Source Offer") { app.showLicences = true }
        }
    }
}
