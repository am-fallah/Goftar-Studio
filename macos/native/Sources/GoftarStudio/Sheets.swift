// Sheets: About, licences and the export composer.
import SwiftUI
import AppKit
import GoftarKit
import UniformTypeIdentifiers

struct AboutSheet: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                AboutContent(embedded: false)
                    .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 12)
            }
            Hairline()
            HStack {
                Text("\(AppInfo.name) \(AppInfo.version) · \(AppInfo.bundleIdentifier)").font(.system(size: 11)).foregroundStyle(theme.text3)
                Spacer()
                Button(app.t("common.close")) { app.showAbout = false }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18).frame(height: 46)
            .background(theme.sidebar.opacity(0.5))
        }
        .frame(width: 540, height: 680)
        .background(theme.content)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }
}

enum LegalTexts {
    static let items: [(id: String, title: String, file: String)] = [
        ("notice", "NOTICE and third-party attribution", "NOTICE.txt"),
        ("gpl", "GNU General Public License v3.0", "LICENSE.txt"),
        ("tinyasr", "TinyASR engine and model packs (GPL-3.0-or-later)", "TinyASR-LICENSE.txt"),
        ("media", "FFmpeg 9.1 • local media", "FFmpeg.txt"),
        ("lgpl", "GNU LGPL v2.1", "FFmpeg-LGPL-2.1.txt"),
        ("silero", "Silero VAD (MIT)", "Silero-VAD-MIT.txt"),
        ("vazir", "Vazirmatn typeface (OFL-1.1)", "Vazirmatn-OFL.txt")
    ]

    static func text(_ file: String) -> String {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL {
            candidates.append(r.appendingPathComponent("legal/\(file)"))
            candidates.append(r.appendingPathComponent(file))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("native/Resources/legal/\(file)"))
        candidates.append(cwd.appendingPathComponent("Resources/legal/\(file)"))
        if let exe = Bundle.main.executableURL {
            candidates.append(exe.deletingLastPathComponent().appendingPathComponent("../../../Resources/legal/\(file)").standardizedFileURL)
        }
        for u in candidates {
            if let s = try? String(contentsOf: u, encoding: .utf8) { return s }
        }
        return "The licence text for \(file) is shipped in the app bundle under Resources/legal."
    }
}

struct LicencesSheet: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _selection = SwiftUI.State<String>(initialValue: "notice")
    private var selection: String {
        get { _selection.wrappedValue }
        nonmutating set { _selection.wrappedValue = newValue }
    }
    private var _cache = SwiftUI.State<[String: String]>(initialValue: [:])
    private var cache: [String: String] {
        get { _cache.wrappedValue }
        nonmutating set { _cache.wrappedValue = newValue }
    }

    var body: some View {
        let current = LegalTexts.items.first { $0.id == selection } ?? LegalTexts.items[0]
        let bodyText = cache[selection] ?? LegalTexts.text(current.file)
        VStack(spacing: 0) {
            HStack {
                Text(app.t("settings.viewLicences")).font(app.font(14.5, .semibold)).foregroundStyle(theme.text)
                Spacer()
                Button(app.t("common.close")) { app.showLicences = false }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18).frame(height: 46)
            .background(theme.sidebar.opacity(0.55))
            Hairline()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(LegalTexts.items, id: \.id) { item in
                        let sel = selection == item.id
                        Button { selection = item.id } label: {
                            Text(item.title).font(app.font(12, sel ? .semibold : .regular)).foregroundStyle(sel ? theme.accentText : theme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).frame(height: 32)
                                .background(RoundedRectangle(cornerRadius: 7).fill(sel ? theme.accentSoft : Color.clear))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(10).frame(width: 220).background(theme.panel)
                .overlay(alignment: .trailing) { Rectangle().fill(theme.hairline).frame(width: 1) }
                ScrollView {
                    Text(bodyText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(theme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        }
        .frame(width: 820, height: 580)
        .background(theme.content)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .onAppear { for i in LegalTexts.items { cache[i.id] = LegalTexts.text(i.file) } }
    }
}

struct ExportSheet: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    private var project: Project? { app.selectedProject }

    private var preview: String {
        guard let p = project else { return "" }
        return Exporters.render(p, app.exportOptions())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.t("studio.exportTitle")).font(app.font(14.5, .semibold)).foregroundStyle(theme.text)
                    if let p = project {
                        Text(p.name).font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1)
                    }
                }
                Spacer()
                Button { app.exportSheet = false } label: { CarbonIcon(name: "xmark", size: 12) }.buttonStyle(CarbonIconButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18).frame(height: 50)
            .background(theme.sidebar.opacity(0.55))
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Formats
                    SectionLabel(text: app.t("settings.defaultFormat"))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(ExportFormat.allCases, id: \.self) { f in
                            let sel = app.exportFormat == f
                            Button { app.exportFormat = f } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack { CarbonIcon(name: formatIcon(f), size: 13).foregroundStyle(sel ? theme.accentText : theme.text2); Spacer(); if sel { CarbonIcon(name: "checkmark.circle.fill", size: 12).foregroundStyle(theme.accentText) } }
                                    Text(app.t(f.titleKey)).font(app.font(12.5, .semibold)).foregroundStyle(theme.text).lineLimit(1)
                                    Text("." + f.rawValue).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.text3)
                                }
                                .padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(sel ? theme.accentSoft : theme.raised))
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(sel ? theme.accent.opacity(0.5) : theme.hairline, lineWidth: 1))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }

                    // Options
                    SectionLabel(text: app.t("studio.exportOptions"))
                    SettingsCard {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.t("studio.exportScope")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                                Text(app.t("studio.exportNote")).font(app.font(11.5)).foregroundStyle(theme.text2)
                            }
                            Spacer()
                            CarbonSegmented(options: [(false, app.t("studio.editedView")), (true, app.t("studio.originalView"))], selection: _app.projectedValue.exportOriginal)
                        }
                        .padding(.horizontal, 14).frame(height: 48)
                        RowDivider()
                        HStack(spacing: 18) {
                            optionToggle(app.t("studio.timestamps"), _app.projectedValue.exportTimestamps)
                            optionToggle(app.t("common.speakers"), _app.projectedValue.exportSpeakers)
                            if app.exportFormat == .json { optionToggle(app.tOr("studio.includeWords", "Word timings", "زمان‌بندی واژه‌ها"), _app.projectedValue.exportWords) }
                        }
                        .padding(.horizontal, 14).frame(height: 44)
                        RowDivider()
                        HStack(spacing: 18) {
                            optionToggle(app.t("settings.persianDigits"), _app.projectedValue.exportPersianDigits)
                            optionToggle(app.tOr("studio.normalizePersian", "Normalize Persian letters", "یکسان‌سازی حروف فارسی"), _app.projectedValue.exportNormalizePersian)
                        }
                        .padding(.horizontal, 14).frame(height: 44)
                    }
                    if let p = project, p.offset != 0 {
                        Text(app.t("studio.offset") + ": " + app.num(String(format: "%.1f", p.offset)) + " " + app.t("common.sec"))
                            .font(app.font(11.5)).foregroundStyle(theme.text3)
                    }

                    // Preview
                    HStack {
                        SectionLabel(text: app.t("library.preview"))
                        Spacer()
                        Text(app.num("\(preview.count)") + " " + app.t("settings.chars")).font(app.font(11.5)).foregroundStyle(theme.text3)
                    }
                    ScrollView {
                        Text(preview.isEmpty ? app.t("studio.emptyBody") : preview)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(theme.text)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    .frame(height: 200)
                    .background(RoundedRectangle(cornerRadius: 10).fill(theme.panel))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline, lineWidth: 1))
                }
                .padding(18)
            }
            Hairline()
            HStack(spacing: 8) {
                Text(app.t("studio.fmt.\(app.exportFormat.rawValue)") + " · ." + app.exportFormat.rawValue).font(app.font(12)).foregroundStyle(theme.text3)
                Spacer()
                Button { app.exportSheet = false } label: { Text(app.t("common.cancel")) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                Button {
                    _ = app.copyExportText()
                } label: {
                    HStack(spacing: 6) { CarbonIcon(name: "doc.on.doc", size: 12); Text(app.t("common.copy")) }
                }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                .help(app.tOr("copy.exportHelp", "Copies the formatted output shown in the preview using the current export options.", "خروجی قالب‌بندی‌شدهٔ پیش‌نمایش را با تنظیمات فعلی رونوشت می‌کند."))
                Button {
                    let fmt = app.exportFormat
                    app.exportSheet = false
                    DispatchQueue.main.async { app.exportSelected(format: fmt) }
                } label: {
                    HStack(spacing: 6) { CarbonIcon(name: "square.and.arrow.down", size: 12, weight: .semibold); Text(app.t("studio.exportTitle") + "…") }
                }.buttonStyle(CarbonButtonStyle(variant: .primary, compact: true)).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18).frame(height: 52)
            .background(theme.sidebar.opacity(0.5))
        }
        .frame(width: 680, height: 720)
        .background(theme.content)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }

    private func formatIcon(_ f: ExportFormat) -> String {
        switch f {
        case .txt: return "doc.plaintext"
        case .md: return "doc.richtext"
        case .json: return "curlybraces"
        case .csv: return "tablecells"
        case .srt, .vtt, .sbv: return "captions.bubble"
        }
    }

    private func optionToggle(_ title: String, _ binding: Binding<Bool>) -> some View {
        HStack(spacing: 7) {
            Toggle("", isOn: binding).toggleStyle(CarbonToggleStyle()).controlSize(.mini).scaleEffect(0.8).frame(width: 30)
            Text(title).font(app.font(12.5)).foregroundStyle(theme.text)
        }
    }
}
