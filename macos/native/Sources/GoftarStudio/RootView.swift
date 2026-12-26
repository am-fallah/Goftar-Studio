// Root window: Carbon sidebar, content area, sheets and overlays.
import SwiftUI
import AppKit
import GoftarKit

struct RootView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _systemScheme = SwiftUI.Environment(\.colorScheme)
    private var systemScheme: ColorScheme { _systemScheme.wrappedValue }

    private var effectiveScheme: ColorScheme {
        switch app.settings.theme {
        case .light: return .light
        case .dark: return .dark
        case .system: return systemScheme
        }
    }

    var body: some View {
        let theme = Theme(scheme: effectiveScheme, accentChoice: app.settings.accent)
        HStack(spacing: 0) {
            if !app.focusMode {
                SidebarView()
                if !app.sidebarCollapsed { SidebarResizeHandle() }
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.content)
        .environment(\.theme, theme)
        .environmentObject(app)
        .environment(\.layoutDirection, app.isRTL ? .rightToLeft : .leftToRight)
        .environment(\.carbonTheme, theme)
        .preferredColorScheme(app.settings.theme == .system ? nil : (app.settings.theme == .dark ? .dark : .light))
        .overlay(alignment: .top) {
            if let toast = app.toast {
                ToastView(message: toast.text)
                    .padding(.top, 54)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(toast.id)
                    .allowsHitTesting(false)
            }
        }
        .animation(app.reduceMotion ? nil : .easeOut(duration: 0.18), value: app.toast)
        .sheet(isPresented: _app.projectedValue.showAbout) {
            AboutSheet().environmentObject(app).environment(\.theme, theme).environment(\.layoutDirection, app.isRTL ? .rightToLeft : .leftToRight)
        }
        .sheet(isPresented: _app.projectedValue.showLicences) {
            LicencesSheet().environmentObject(app).environment(\.theme, theme).environment(\.layoutDirection, app.isRTL ? .rightToLeft : .leftToRight)
        }
        .sheet(isPresented: _app.projectedValue.exportSheet) {
            ExportSheet().environmentObject(app).environment(\.theme, theme).environment(\.layoutDirection, app.isRTL ? .rightToLeft : .leftToRight)
        }
        .alert(app.tOr("common.errorTitle", "Something went wrong", "مشکلی پیش آمد"), isPresented: Binding(get: { app.errorMessage != nil }, set: { if !$0 { app.errorMessage = nil } })) {
            Button(app.t("common.done")) { app.errorMessage = nil }
            if let e = app.errorMessage {
                Button(app.t("common.copy")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(e, forType: .string); app.errorMessage = nil }
            }
        } message: {
            Text(app.errorMessage ?? "")
        }
        .onExitCommand {
            if app.focusMode { app.focusMode = false }
            else if app.findOpen { app.findOpen = false }
        }
        .onChange(of: app.settings.uiLanguage) { _, _ in
            // menu titles are rebuilt by SwiftUI via AppCommands observation
        }
    }

    @ViewBuilder private var content: some View {
        switch app.screen {
        case .live: LiveView()
        case .media: MediaView()
        case .studio: StudioView()
        case .library: LibraryView()
        case .models: ModelsView()
        case .settings: SettingsView()
        }
    }
}

// Separate environment key so sheets and popovers keep the Carbon theme.
private struct CarbonThemeKey: EnvironmentKey {
    static let defaultValue = Theme(scheme: .light)
}
extension EnvironmentValues {
    var carbonTheme: Theme { get { self[CarbonThemeKey.self] } set { self[CarbonThemeKey.self] = newValue } }
}

// MARK: - Sidebar

struct SidebarView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    private let groups: [(key: String, screens: [Screen])] = [
        ("nav.create", [.live, .media]),
        ("nav.organize", [.studio, .library]),
        ("nav.manage", [.models, .settings])
    ]

    private var width: CGFloat { app.sidebarCollapsed ? 60 : app.sidebarWidth }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 40)
                .allowsHitTesting(false)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if app.settings.uiLanguage == .fa && !app.sidebarCollapsed {
                        // Brand mark in expanded Persian sidebar
                        HStack(spacing: 8) {
                            AppLogo(size: 22)
                            Text("گفتار استودیو").font(app.font(13, .semibold)).foregroundStyle(theme.text)
                            Spacer()
                        }
                        .padding(.horizontal, 14).padding(.bottom, 10)
                    }
                    ForEach(Array(groups.enumerated()), id: \.offset) { gi, group in
                        if gi > 0 { Spacer().frame(height: app.sidebarCollapsed ? 10 : 14) }
                        if !app.sidebarCollapsed {
                            Text(app.t(group.key).uppercased())
                                .font(app.font(11, .medium))
                                .tracking(app.settings.uiLanguage == .fa ? 0 : 0.2)
                                .foregroundStyle(theme.text3)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 5)
                        }
                        ForEach(group.screens) { s in
                            SidebarRow(screen: s, collapsed: app.sidebarCollapsed, badge: badge(for: s))
                        }
                    }
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
            footer
        }
        .frame(width: width)
        .background(theme.sidebar)
        .animation(app.reduceMotion ? nil : .easeInOut(duration: 0.18), value: app.sidebarCollapsed)
        .accessibilityElement(children: .contain)
    }

    private func badge(for s: Screen) -> Int {
        switch s {
        case .media: return app.activeJobCount
        case .library: return app.projects.count
        default: return 0
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            VStack(alignment: .leading, spacing: 0) {
                if app.sidebarCollapsed {
                    HStack { Spacer(); StatusDot(color: app.liveStatus.isActive ? theme.record : theme.green); Spacer() }
                        .padding(.vertical, 12)
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        StatusDot(color: app.liveStatus.isActive ? theme.record : theme.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.settings.uiLanguage == .fa ? "گفتار استودیو · TinyASR" : "Goftar Studio · TinyASR")
                                .font(app.font(11.5, .semibold)).foregroundStyle(theme.text).lineLimit(1)
                            Text(app.settings.uiLanguage == .fa ? "در دسترس آفلاین · API ۱۰" : "Available offline · API 10")
                                .font(app.font(10.5)).foregroundStyle(theme.text3).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 11)
                    .padding(.bottom, 9)
                }
                Hairline()
                Button { app.toggleSidebar() } label: {
                    HStack(spacing: 8) {
                        if app.sidebarCollapsed {
                            Spacer()
                            CarbonIcon(name: "chevron.forward", size: 11).foregroundStyle(theme.text2)
                            Spacer()
                        } else {
                            CarbonIcon(name: "chevron.backward", size: 11).foregroundStyle(theme.text2)
                            Text(app.t("nav.collapse")).font(app.font(12)).foregroundStyle(theme.text2)
                            Spacer()
                        }
                    }
                    .padding(.horizontal, app.sidebarCollapsed ? 8 : 15)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(app.sidebarCollapsed ? app.t("nav.expand") : app.t("nav.collapse"))
                .accessibilityLabel(app.sidebarCollapsed ? app.t("nav.expand") : app.t("nav.collapse"))
            }
        }
    }
}

/// 6 pt draggable divider between the sidebar and the content. Double-click restores the default width;
/// width is persisted in the UI state so it survives relaunch. Keyboard users adjust it via VoiceOver
/// (accessibility increment/decrement).
struct SidebarResizeHandle: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _dragStart = SwiftUI.State<CGFloat?>(initialValue: nil)
    private var _hover = SwiftUI.State<Bool>(initialValue: false)
    private var hover: Bool {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

    var body: some View {
        ZStack {
            Rectangle().fill(theme.hairline).frame(width: 1)
            Rectangle().fill(theme.accent.opacity(hover ? 0.55 : 0)).frame(width: 2)
        }
        .frame(width: 6)
        .contentShape(Rectangle())
        .onHover { inside in
            hover = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if _dragStart.wrappedValue == nil { _dragStart.wrappedValue = app.sidebarWidth }
                    let dx = app.isRTL ? -value.translation.width : value.translation.width
                    app.setSidebarWidth((_dragStart.wrappedValue ?? app.sidebarWidth) + dx)
                }
                .onEnded { _ in
                    _dragStart.wrappedValue = nil
                    app.setSidebarWidth(app.sidebarWidth, persist: true)
                }
        )
        .onTapGesture(count: 2) { app.setSidebarWidth(212, persist: true) }
        .accessibilityElement()
        .accessibilityLabel(app.tOr("nav.resize", "Resize sidebar", "تغییر اندازهٔ نوار کناری"))
        .accessibilityValue(app.num(Int(app.sidebarWidth)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: app.setSidebarWidth(app.sidebarWidth + 12, persist: true)
            case .decrement: app.setSidebarWidth(app.sidebarWidth - 12, persist: true)
            @unknown default: break
            }
        }
        .onDisappear { if hover { NSCursor.pop() } }
    }
}

struct SidebarRow: View {
    let screen: Screen
    let collapsed: Bool
    let badge: Int
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _hovering = SwiftUI.State<Bool>(initialValue: false)
    private var hovering: Bool {
        get { _hovering.wrappedValue }
        nonmutating set { _hovering.wrappedValue = newValue }
    }

    var body: some View {
        let selected = app.screen == screen
        Button { app.go(screen) } label: {
            HStack(spacing: 9) {
                if collapsed {
                    Spacer(minLength: 0)
                    CarbonIcon(name: screen.icon, size: 15, weight: selected ? .semibold : .regular)
                        .foregroundStyle(selected ? theme.accentText : theme.text2)
                    Spacer(minLength: 0)
                } else {
                    CarbonIcon(name: screen.icon, size: 14.5, weight: selected ? .semibold : .regular)
                        .foregroundStyle(selected ? theme.accentText : theme.text2)
                    Text(app.t(screen.navKey))
                        .font(app.font(13, selected ? .semibold : .regular))
                        .foregroundStyle(selected ? theme.accentText : theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if badge > 0 {
                        Text(app.num(badge))
                            .font(app.font(11.5, selected ? .semibold : .regular))
                            .foregroundStyle(selected ? theme.accentText : theme.text2)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, collapsed ? 8 : 11)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? theme.accentSoft : (hovering ? theme.hover : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .padding(.horizontal, 9)
        .padding(.vertical, 1)
        .help(collapsed ? app.t(screen.navKey) : "")
        .accessibilityLabel(app.t(screen.navKey))
        .onHover { hovering = $0 }
    }
}

// MARK: - Screen top bar

struct ScreenTopBar<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var badge: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        HStack(spacing: 10) {
            if app.focusMode {
                Button { app.focusMode = false } label: { CarbonIcon(name: "chevron.backward", size: 13) }
                    .buttonStyle(CarbonIconButtonStyle())
                    .help(app.t("studio.exitFocus"))
            }
            Text(title)
                .font(app.font(14.5, .semibold))
                .foregroundStyle(theme.text)
                .lineLimit(1)
            if let b = badge {
                Pill(text: b, tint: theme.green)
            }
            if let s = subtitle {
                Text(s).font(app.font(12)).foregroundStyle(theme.text3).lineLimit(1)
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 20)
        .frame(height: 46)
        .background(theme.sidebar.opacity(0.55))
        .overlay(alignment: .bottom) { Hairline() }
    }
}

// MARK: - Branding

enum BrandImage {
    static let appIcon: NSImage? = {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL {
            candidates.append(r.appendingPathComponent("AppIcon.png"))
            candidates.append(r.appendingPathComponent("AppIcon.icns"))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("native/Resources/AppIcon.png"))
        candidates.append(cwd.appendingPathComponent("Resources/AppIcon.png"))
        if let exe = Bundle.main.executableURL {
            candidates.append(exe.deletingLastPathComponent().appendingPathComponent("../../../Resources/AppIcon.png").standardizedFileURL)
        }
        for url in candidates {
            if let img = NSImage(contentsOf: url), img.isValid { return img }
        }
        return nil
    }()
}

struct AppLogo: View {
    var size: CGFloat = 28
    var body: some View {
        if let img = BrandImage.appIcon {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityLabel("Goftar Studio")
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: "5B90F5"), Color(hex: "2657C8")], startPoint: .top, endPoint: .bottom))
                Image(systemName: "waveform").font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }
    }
}
