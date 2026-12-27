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
        if Bundle.main.bundleURL.pathExtension != "app" {
            let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
            candidates.append(cwd.appendingPathComponent("native/Resources/legal/\(file)"))
            candidates.append(cwd.appendingPathComponent("Resources/legal/\(file)"))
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
    private var rendered = SwiftUI.State<Render?>(initialValue: nil)

    private struct Request: Equatable {
        let projectID: String
        let date: Date
        let options: ExportOptions
    }

    private struct Render {
        let request: Request
        let text: String
        let count: Int
        let excerpt: String
        let persian: Bool
    }

    var body: some View {
        if let project = app.outputProject {
            let request = Request(projectID: project.id, date: project.updatedAt, options: app.exportOptions())
            let output = rendered.wrappedValue?.request == request ? rendered.wrappedValue : nil
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(app.t("studio.exportTitle")).font(app.font(15, .semibold)).foregroundStyle(theme.text)
                    Spacer()
                    Text(project.name).font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 380, alignment: .trailing)
                }
                .padding(.horizontal, 18).frame(height: 52)
                Hairline()
                HStack(spacing: 0) {
                    formats
                    VStack(alignment: .leading, spacing: 14) {
                        options(project)
                        preview(output)
                    }
                    .padding(18)
                }
                Hairline()
                footer(project, output)
            }
            .frame(width: 720, height: 548)
            .background(theme.content)
            .environment(\.colorScheme, theme.isDark ? .dark : .light)
            .task(id: request) {
                // Assemble one exact payload for the preview, pasteboard and Save panel.
                // Keep TextKit work bounded even for hours of word-level JSON.
                let task = Task.detached(priority: .userInitiated) {
                    let text = Exporters.render(project, request.options)
                    let excerpt = String(text.prefix(12_000))
                    return Render(request: request, text: text, count: text.count,
                                  excerpt: excerpt, persian: TextStyle.containsPersian(excerpt))
                }
                let result = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
                if !Task.isCancelled { rendered.wrappedValue = result }
            }
        }
    }

    private var formats: some View {
        VStack(alignment: .leading, spacing: 5) {
            formatRows("studio.formatText", [.txt, .md, .csv, .json])
            Hairline().padding(.vertical, 7)
            formatRows("studio.formatCues", [.srt, .vtt, .sbv])
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 16)
        .frame(width: 182)
        .background(theme.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(theme.hairline).frame(width: 1) }
    }

    @ViewBuilder private func formatRows(_ heading: String, _ formats: [ExportFormat]) -> some View {
        SectionLabel(text: app.t(heading)).padding(.horizontal, 9).padding(.bottom, 4)
        ForEach(formats, id: \.self) { format in
            let selected = format == app.exportFormat
            Button { app.exportFormat = format } label: {
                HStack(spacing: 6) {
                    CarbonIcon(name: selected ? "checkmark" : formatIcon(format), size: 12, weight: .medium)
                        .frame(width: 15)
                    Text(app.t(format.titleKey)).font(app.font(12.5, selected ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("." + format.rawValue).font(.system(size: 10, design: .monospaced))
                        .environment(\.layoutDirection, .leftToRight).foregroundStyle(theme.text2)
                }
                .foregroundStyle(selected ? theme.accentText : theme.text)
                .padding(.horizontal, 8)
                .frame(height: 32)
                .background(selected ? theme.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func options(_ project: Project) -> some View {
        let cues = [ExportFormat.srt, .vtt, .sbv].contains(app.exportFormat)
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(app.t("studio.exportScope")).font(app.font(13, .medium))
                Spacer()
                CarbonSegmented(options: [(false, app.t("studio.editedView")), (true, app.t("studio.originalView"))],
                                selection: _app.projectedValue.exportOriginal)
            }
            if !cues {
                HStack(spacing: 16) {
                    if app.exportFormat != .json {
                        optionToggle(app.t("studio.timestamps"), _app.projectedValue.exportTimestamps)
                    }
                    optionToggle(app.t("common.speakers"), _app.projectedValue.exportSpeakers)
                    if app.exportFormat == .json {
                        optionToggle(app.t("studio.includeWords"), _app.projectedValue.exportWords)
                    }
                }
            }
            HStack(spacing: 16) {
                optionToggle(app.t("studio.outputDigits"), _app.projectedValue.exportPersianDigits)
                optionToggle(app.t("studio.normalizePersian"), _app.projectedValue.exportNormalizePersian)
            }
            if (cues || app.exportFormat == .json) && project.duration == 0 && (project.cues == nil || app.exportOriginal) {
                Text(app.t("studio.estimatedNote")).font(app.font(12)).foregroundStyle(theme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if project.offset != 0 && (cues || app.exportFormat == .json || app.exportTimestamps) {
                Text(app.t("studio.offset") + "  " + app.num(String(format: "%.1f", project.offset)) + " " + app.t("common.sec"))
                    .font(app.font(12)).foregroundStyle(theme.text2)
            }
        }
        .foregroundStyle(theme.text)
        .padding(.bottom, 4)
    }

    private func preview(_ output: Render?) -> some View {
        VStack(spacing: 8) {
            HStack {
                SectionLabel(text: app.t("library.preview"))
                Spacer()
                if let output {
                    Text(app.num(output.count) + " " + app.t("settings.chars"))
                        .font(app.font(11.5)).foregroundStyle(theme.text2)
                }
            }
            Group {
                if let output {
                    if output.text.isEmpty {
                        Text(app.t("studio.previewEmpty")).font(app.font(13)).foregroundStyle(theme.text2)
                    } else {
                        ExportPreview(text: output.excerpt, persian: output.persian, color: NSColor(theme.text))
                            .padding(9)
                        .id(app.exportFormat)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline, lineWidth: 1))
            if let output, output.count > output.excerpt.count {
                Text(app.t("studio.previewLimit")).font(app.font(11.5)).foregroundStyle(theme.text2)
            }
        }
    }

    private func footer(_ project: Project, _ output: Render?) -> some View {
        let name = Exporters.defaultBaseName(project) + "." + app.exportFormat.fileExtension
        return HStack(spacing: 9) {
            HStack(spacing: 0) {
                Text(Exporters.defaultBaseName(project)).lineLimit(1).truncationMode(.middle)
                Text("." + app.exportFormat.fileExtension).fixedSize()
            }
            .font(app.font(12)).foregroundStyle(theme.text2)
            .environment(\.layoutDirection, .leftToRight)
            Spacer()
            Button(app.t("common.cancel")) { app.exportSheet = false }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                .keyboardShortcut(.cancelAction)
            Button {
                if let output { _ = app.copyExportText(rendered: output.text) }
            } label: {
                HStack(spacing: 6) { CarbonIcon(name: "doc.on.doc", size: 12); Text(app.t("common.copy")) }
            }
            .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
            .disabled(output?.text.isEmpty != false)
            .help(app.t("copy.exportHelp"))
            Button {
                guard let output else { return }
                app.exportSheet = false
                DispatchQueue.main.async {
                    app.saveExport(text: output.text, name: name, format: output.request.options.format)
                }
            } label: {
                HStack(spacing: 6) {
                    CarbonIcon(name: "square.and.arrow.down", size: 12, weight: .semibold)
                    Text(app.t("common.export") + "…")
                }
            }
            .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
            .disabled(output?.text.isEmpty != false)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 18).frame(height: 56)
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
        Toggle(title, isOn: binding).font(app.font(12.5)).toggleStyle(.checkbox)
    }
}

// Let TextKit resolve each paragraph independently. Timestamps and JSON
// punctuation keep their order while Persian words retain contextual shaping.
private struct ExportPreview: NSViewRepresentable {
    let text: String
    let persian: Bool
    let color: NSColor

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? NSTextView {
            view.drawsBackground = false
            view.isRichText = false
            view.isEditable = false
            view.isSelectable = true
            view.textContainerInset = NSSize(width: 0, height: 2)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        guard view.string != text || view.textColor != color else { return }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        para.baseWritingDirection = .natural
        para.alignment = .natural
        let font = persian ? EditableTextView.font(for: text, size: 14, weight: .regular)
                           : NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let content = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
        view.textStorage?.setAttributedString(content)
        view.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }
}
