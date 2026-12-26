// Reusable Copy menus for Transcript Studio, the inspector, paragraph context menus and the Library.
// All items route through AppState.copyTranscript / copySegment, which use the shared export serializers.
import SwiftUI
import GoftarKit

enum CopyMenuScope: Equatable {
    /// Whole-transcript profiles. A separate "Copy selected" item is offered when paragraphs are selected.
    case full
    case paragraph(String)
}

struct TranscriptCopyMenuItems: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    let scope: CopyMenuScope
    var original: Bool = false
    var includeSelectionItem: Bool = false

    private var selectedSegments: [Segment] { app.orderedSelectedSegments }
    private var selectedCount: Int { selectedSegments.count }
    private var project: Project? { app.outputProject }

    private func title(_ kind: TranscriptCopyKind) -> String { app.t(kind.titleKey) }

    private var hasSpeakers: Bool {
        guard let p = project else { return false }
        switch scope {
        case .full:
            return TranscriptClipboard.hasSpeakers(p)
        case .paragraph(let id):
            return (p.segments.first(where: { $0.id == id })?.speaker ?? "").trimmingCharacters(in: .whitespaces).isEmpty == false
        }
    }

    private func copy(_ kind: TranscriptCopyKind) {
        switch scope {
        case .full:
            _ = app.copyTranscript(kind: kind, original: original)
        case .paragraph(let id):
            _ = app.copySegment(id, kind: kind, original: original)
        }
    }

    var body: some View {
        if includeSelectionItem, selectedCount > 0 {
            Button(selectedCount > 1 ? app.t("copy.selected", ["n": app.num(selectedCount)]) : app.tOr("copy.paragraph", "Copy paragraph", "رونوشت پاراگراف")) {
                _ = app.copySelectedSegments(kind: .cleanText, original: original)
            }
            Divider()
        }
        Button(title(.cleanText)) { copy(.cleanText) }
        Button(title(.paragraphs)) { copy(.paragraphs) }
        Button(title(.continuous)) { copy(.continuous) }
        Divider()
        Button(title(.timestamps)) { copy(.timestamps) }
        Button(title(.speakers)) { copy(.speakers) }
            .disabled(!hasSpeakers)
        Divider()
        Button(title(.markdown)) { copy(.markdown) }
        Divider()
        Button(title(.srt)) { copy(.srt) }
        Button(title(.vtt)) { copy(.vtt) }
        Button(title(.sbv)) { copy(.sbv) }
    }
}

/// Paragraph-scoped context actions: copy this paragraph in any profile or copy its untouched original.
struct ParagraphCopyMenuItems: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    let segmentID: String
    var originalView: Bool = false
    var includeSelectionItems: Bool = true

    private func title(_ kind: TranscriptCopyKind) -> String { app.t(kind.titleKey) }
    private var segment: Segment? { app.selectedProject?.segments.first(where: { $0.id == segmentID }) }
    private var hasSpeaker: Bool { !((segment?.speaker ?? "").trimmingCharacters(in: .whitespaces).isEmpty) }

    var body: some View {
        Button(app.tOr("copy.paragraph", "Copy paragraph", "رونوشت پاراگراف")) {
            _ = app.copySegment(segmentID, kind: .cleanText, original: originalView)
        }
        Menu(app.tOr("copy.paragraphAs", "Copy paragraph as", "رونوشت پاراگراف به‌صورت")) {
            Button(title(.continuous)) { _ = app.copySegment(segmentID, kind: .continuous, original: originalView) }
            Button(title(.timestamps)) { _ = app.copySegment(segmentID, kind: .timestamps, original: originalView) }
            Button(title(.speakers)) { _ = app.copySegment(segmentID, kind: .speakers, original: originalView) }
                .disabled(!hasSpeaker)
            Divider()
            Button(title(.markdown)) { _ = app.copySegment(segmentID, kind: .markdown, original: originalView) }
            Divider()
            Button(title(.srt)) { _ = app.copySegment(segmentID, kind: .srt, original: originalView) }
            Button(title(.vtt)) { _ = app.copySegment(segmentID, kind: .vtt, original: originalView) }
            Button(title(.sbv)) { _ = app.copySegment(segmentID, kind: .sbv, original: originalView) }
        }
        Button(app.t("copy.original")) {
            _ = app.copySegment(segmentID, kind: .cleanText, original: true)
        }
        if includeSelectionItems {
            Divider()
            if app.orderedSelectedSegments.count > 1 {
                Button(app.t("copy.selected", ["n": app.num(app.orderedSelectedSegments.count)])) {
                    _ = app.copySelectedSegments(kind: .cleanText)
                }
                Menu(app.tOr("copy.selectedAs", "Copy selected as", "رونوشت انتخاب‌شده‌ها به‌صورت")) {
                    ForEach([TranscriptCopyKind.timestamps, .speakers, .markdown, .srt, .vtt, .sbv], id: \.rawValue) { k in
                        Button(title(k)) { _ = app.copySelectedSegments(kind: k) }
                            .disabled(k == .speakers && !app.orderedSelectedSegments.contains { !($0.speaker ?? "").isEmpty })
                    }
                }
            }
            Button(app.isSegmentSelected(segmentID) ? app.tOr("studio.deselect", "Deselect paragraph", "لغو انتخاب پاراگراف") : app.tOr("studio.select", "Select paragraph", "انتخاب پاراگراف")) {
                app.selectSegment(segmentID, toggle: true)
            }
            Button(app.tOr("studio.selectAll", "Select all paragraphs", "انتخاب همهٔ پاراگراف‌ها")) { app.selectAllSegments() }
                .disabled((app.selectedProject?.segments.count ?? 0) < 2)
        }
    }
}

/// Hover-row copy icon that opens the same paragraph copy profiles as the context menu.
struct ParagraphCopyIconButton: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    let segmentID: String
    var originalView: Bool = false

    var body: some View {
        Menu {
            ParagraphCopyMenuItems(segmentID: segmentID, originalView: originalView, includeSelectionItems: false)
        } label: {
            CarbonIcon(name: "doc.on.doc", size: 11.5)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(app.t("common.copy"))
        .accessibilityLabel(app.tOr("copy.paragraph", "Copy paragraph", "رونوشت پاراگراف"))
    }
}

/// A single click always copies edited text without timestamps. The adjacent
/// native menu retains every format and the Studio-only paragraph selection.
struct TranscriptCopyMenuButton: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        HStack(spacing: 0) {
            Button { _ = app.copySelectedExport() } label: {
                HStack(spacing: 6) {
                    CarbonIcon(name: "doc.on.doc", size: 12)
                    Text(app.t("copy.menu")).font(app.font(12.5, .medium))
                }
                .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(app.t("copy.menuHelp"))
            Rectangle().fill(theme.hairlineStrong).frame(width: 1, height: 15)
            Menu {
                TranscriptCopyMenuItems(scope: .full, includeSelectionItem: app.screen == .studio)
            } label: {
                CarbonIcon(name: "chevron.down", size: 9, weight: .semibold).frame(width: 25, height: 28)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(app.t("copy.transcriptAs")).accessibilityLabel(app.t("copy.transcriptAs"))
        }
        .foregroundStyle(theme.text)
        .background(theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.hairlineStrong, lineWidth: 0.8))
        .fixedSize()
        .disabled(app.outputProject == nil)
    }
}

/// Full-width copy menu for the inspector column.
struct InspectorCopyMenu: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        Menu {
            TranscriptCopyMenuItems(scope: .full, includeSelectionItem: true)
        } label: {
            HStack(spacing: 7) {
                CarbonIcon(name: "doc.on.doc", size: 12)
                Text(app.tOr("copy.menu", "Copy", "رونوشت")).font(app.font(13, .medium))
                Spacer()
                CarbonIcon(name: "chevron.down", size: 9).foregroundStyle(theme.text3)
            }
            .frame(maxWidth: .infinity)
        }
        .menuStyle(.button)
        .buttonStyle(CarbonButtonStyle(variant: .secondary, fullWidth: true))
        .fixedSize(horizontal: false, vertical: true)
    }
}
