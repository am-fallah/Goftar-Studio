// Carbon · Transcript Studio: editable segments with untouched original text, subtitle cues and inspector.
import SwiftUI
import AppKit
import GoftarKit

struct StudioView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _hoveredSegment = SwiftUI.State<String?>(initialValue: nil)
    private var hoveredSegment: String? {
        get { _hoveredSegment.wrappedValue }
        nonmutating set { _hoveredSegment.wrappedValue = newValue }
    }

    private var inspectorPopover: Bool {
        get { app.inspectorPopoverVisible }
        nonmutating set { app.inspectorPopoverVisible = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 900
            VStack(spacing: 0) {
                topBar(narrow: !wide)
                if let project = app.selectedProject {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            if app.studioTab == .transcript {
                                if app.findOpen { findBar(project) }
                                transcriptPane(project)
                            } else {
                                subtitlesPane(project)
                            }
                            if project.mediaPath != nil { StudioTimeline(app.playback) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(project.id)
                        if wide && !app.focusMode && app.inspectorVisible {
                            InspectorView(project: project)
                                .frame(width: 300)
                                .transition(.move(edge: .trailing))
                        }
                    }
                } else {
                    EmptyWorkspace(art: .transcriptEmpty, title: app.t("studio.emptyTitle"),
                                   detail: app.t("studio.noSelection")) {
                        HStack(spacing: 10) {
                            Button(app.t("studio.new")) { app.newEmptyTranscript() }
                                .buttonStyle(CarbonButtonStyle(variant: .primary))
                            if app.projects.isEmpty {
                                Button(app.t("library.importMedia")) { app.importPanel() }
                                    .buttonStyle(CarbonButtonStyle())
                            } else {
                                Button(app.t("studio.chooseProject")) { app.go(.library) }
                                    .buttonStyle(CarbonButtonStyle())
                            }
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(theme.content)
        .onChange(of: app.selectedProjectID) { _, _ in
            if app.screen == .studio && app.playback.projectID != app.selectedProjectID {
                app.playback.prepare(app.selectedProject)
            }
            app.selectedSegmentID = nil
            app.selectedSegmentIDs = []
            inspectorPopover = false
            app.findOpen = false
        }
    }

    // MARK: Top bar

    private func topBar(narrow: Bool) -> some View {
        let _ = app.undoRevision
        return HStack(spacing: narrow ? 5 : 8) {
            if !app.focusMode {
                Button { app.go(.library) } label: { CarbonIcon(name: "chevron.backward", size: 13) }
                    .buttonStyle(CarbonIconButtonStyle())
                    .help(app.t("nav.library")).accessibilityLabel(app.t("nav.library"))
            }
            if let p = app.selectedProject {
                CarbonSegmented(options: [(StudioTab.transcript, app.t("studio.transcript")),
                                          (StudioTab.subtitles, app.t("studio.subtitles"))],
                                selection: _app.projectedValue.studioTab)
                    .fixedSize()
                Spacer(minLength: 4)
                saveAction(narrow: narrow)
                undoRedoButtons
                Button { if app.findOpen { app.findOpen = false } else { app.openFind() } } label: {
                    CarbonIcon(name: "magnifyingglass", size: 14)
                }
                .buttonStyle(CarbonIconButtonStyle(prominent: app.findOpen))
                .help(app.t("studio.find")).accessibilityLabel(app.t("studio.find"))
                if !app.focusMode { inspectorButton(p, narrow: narrow) }
                let focusTitle = app.t(app.focusMode ? "studio.exitFocus" : "studio.focus")
                Button {
                    if app.reduceMotion { app.focusMode.toggle() }
                    else { withAnimation(.easeInOut(duration: 0.16)) { app.focusMode.toggle() } }
                } label: {
                    CarbonIcon(name: app.focusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", size: 13)
                }
                .buttonStyle(CarbonIconButtonStyle(prominent: app.focusMode))
                .help(focusTitle).accessibilityLabel(focusTitle)
                Rectangle().fill(theme.hairlineStrong).frame(width: 1, height: 17).padding(.horizontal, 4)
                TranscriptCopyMenuButton()
                Button { app.exportSheet = true } label: {
                    HStack(spacing: 6) {
                        CarbonIcon(name: "square.and.arrow.up", size: 12, weight: .semibold)
                        Text(app.t("common.export"))
                    }
                }
                .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
                .fixedSize()
                .help(app.t("studio.exportTitle"))
                .accessibilityLabel(app.t("studio.exportTitle"))
            } else {
                Text(app.t("nav.studio")).font(app.font(16, .semibold)).foregroundStyle(theme.text).lineLimit(1)
                Spacer()
            }
        }
        .padding(.horizontal, narrow ? 12 : 18)
        .frame(height: 54)
        .background(theme.content)
        .overlay(alignment: .bottom) { Hairline() }
    }

    @ViewBuilder private func saveAction(narrow: Bool) -> some View {
        switch app.saveState {
        case .dirty, .error:
            let title = app.t(app.saveState == .error ? "studio.saveError" : "common.save")
            Button { app.flushSave() } label: {
                HStack(spacing: 5) {
                    CarbonIcon(name: app.saveState == .error ? "exclamationmark.triangle" : "square.and.arrow.down", size: 13)
                    if !narrow { Text(title).font(app.font(12.5, .medium)) }
                }
            }
            .buttonStyle(CarbonButtonStyle(variant: .ghost, compact: true))
            .help(title).accessibilityLabel(title)
        case .saving, .saved:
            if !narrow {
                Text(app.t(app.saveState == .saving ? "studio.saving" : "studio.saved"))
                    .font(app.font(11.5)).foregroundStyle(theme.text3).lineLimit(1)
                    .padding(.trailing, 5)
            }
        }
    }

    private func inspectorButton(_ project: Project, narrow: Bool) -> some View {
        let title = app.t("studio.inspector")
        return Button {
            if narrow { inspectorPopover.toggle() } else { app.inspectorVisible.toggle() }
        } label: { CarbonIcon(name: "sidebar.trailing", size: 14) }
        .buttonStyle(CarbonIconButtonStyle(prominent: narrow ? inspectorPopover : app.inspectorVisible))
        .help(title).accessibilityLabel(title)
        .popover(isPresented: Binding(get: { narrow && inspectorPopover }, set: { inspectorPopover = $0 }), arrowEdge: .bottom) {
            InspectorView(project: app.selectedProject ?? project)
                .frame(width: 300, height: 530)
                .environmentObject(app)
                .environment(\.theme, theme)
                .environment(\.layoutDirection, app.isRTL ? .rightToLeft : .leftToRight)
        }
    }

    private var undoRedoButtons: some View {
        HStack(spacing: 2) {
            Button { app.undoTranscript() } label: { CarbonIcon(name: "arrow.uturn.backward", size: 13) }
                .buttonStyle(CarbonIconButtonStyle())
                .disabled(!app.canUndoTranscript)
                .help(app.tOr("studio.undo", "Undo", "واگرد"))
                .accessibilityLabel(app.tOr("studio.undo", "Undo", "واگرد"))
            Button { app.redoTranscript() } label: { CarbonIcon(name: "arrow.uturn.forward", size: 13) }
                .buttonStyle(CarbonIconButtonStyle())
                .disabled(!app.canRedoTranscript)
                .help(app.tOr("studio.redo", "Redo", "ازنو"))
                .accessibilityLabel(app.tOr("studio.redo", "Redo", "ازنو"))
        }
    }

    // MARK: Transcript

    private func transcriptPane(_ p: Project) -> some View {
        GeometryReader { geo in
            let column = max(200, min(850, geo.size.width - 44))
            let showTime = app.settings.showTimestamps && p.duration > 0
            ScrollView {
                VStack(spacing: 10) {
                    titleBlock(p)
                    if p.segments.isEmpty {
                        Button(app.t("studio.beginText")) { app.addBlankParagraph() }
                            .buttonStyle(CarbonButtonStyle(variant: .secondary)).padding(.top, 30)
                    } else {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(p.segments.enumerated()), id: \.element.id) { idx, seg in
                                SegmentRow(
                                    projectID: p.id, seg: seg,
                                    isSelected: app.isSegmentSelected(seg.id),
                                    isHovered: hoveredSegment == seg.id,
                                    fontSize: CGFloat(app.settings.editorFontSize),
                                    showTimestamps: showTime,
                                    markEdits: app.settings.markEdits,
                                    originalView: app.transcriptView == .original,
                                    text: Binding(get: {
                                        guard let rows = app.selectedProject?.segments,
                                              rows.indices.contains(idx), rows[idx].id == seg.id else { return seg.text }
                                        return app.transcriptView == .original ? rows[idx].originalText : rows[idx].text
                                    }, set: { new in
                                        if app.transcriptView == .edited { app.updateSegment(seg.id, text: new) }
                                    }),
                                    onSelect: {
                                        let mods = NSEvent.modifierFlags
                                        app.selectSegment(seg.id, toggle: mods.contains(.command) || mods.contains(.shift))
                                    },
                                    onHover: { hovering in hoveredSegment = hovering ? seg.id : (hoveredSegment == seg.id ? nil : hoveredSegment) },
                                    onSplit: { app.splitSegment(seg.id) },
                                    onMerge: { app.mergeWithNext(seg.id) },
                                    onRestore: { app.revertSegment(seg.id) }
                                )
                            }
                        }
                    }
                }
                .frame(width: column)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 56)
            }
        }
    }

    private func findBar(_ p: Project) -> some View {
        let q = app.findText
        let matches = q.isEmpty ? 0 : p.segments.reduce(0) { $0 + countOccurrences(of: q, in: $1.text) }
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                CarbonIcon(name: "magnifyingglass", size: 12).foregroundStyle(theme.text3)
                TextField(app.t("studio.findPlaceholder"), text: _app.projectedValue.findText).textFieldStyle(.plain).font(app.font(13))
            }
            .padding(.horizontal, 9).frame(height: 29).frame(maxWidth: 260)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.hairline, lineWidth: 1))
            HStack(spacing: 6) {
                CarbonIcon(name: "arrow.2.squarepath", size: 12).foregroundStyle(theme.text3)
                TextField(app.t("studio.replacePlaceholder"), text: _app.projectedValue.replaceText).textFieldStyle(.plain).font(app.font(13))
            }
            .padding(.horizontal, 9).frame(height: 29).frame(maxWidth: 260)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.hairline, lineWidth: 1))
            Button(app.t("studio.replaceAll")) { app.replaceAllInTranscript() }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                .disabled(q.isEmpty)
            Text(q.isEmpty ? "" : (matches == 0 ? app.t("studio.findNone") : app.t(matches == 1 ? "studio.findOne" : "studio.findMany", ["n": app.num(matches)])))
                .font(app.font(12)).foregroundStyle(theme.text3)
            Spacer()
            Button { app.findOpen = false } label: { CarbonIcon(name: "xmark", size: 11) }.buttonStyle(CarbonIconButtonStyle(size: 24))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 9)
        .background(theme.panel)
        .overlay(alignment: .bottom) { Hairline() }
    }

    private func countOccurrences(of needle: String, in hay: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0, searchRange = hay.startIndex..<hay.endIndex
        while let r = hay.range(of: needle, options: [.caseInsensitive], range: searchRange) {
            count += 1
            if r.upperBound == hay.endIndex { break }
            searchRange = r.upperBound..<hay.endIndex
        }
        return count
    }

    private func titleBlock(_ p: Project) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                TextField(app.t("studio.untitled"), text: Binding(
                    get: { app.selectedProject?.name ?? p.name },
                    set: { new in app.updateSelectedProject { $0.name = new } }
                ))
                .textFieldStyle(.plain)
                .font(AppFont.font(for: TextStyle.containsPersian(p.name) ? .fa : .en, size: 22, weight: .semibold))
                .multilineTextAlignment(app.isRTL ? .trailing : .leading)
                .environment(\.layoutDirection, .leftToRight)
                .frame(height: 32)
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .accessibilityLabel(app.t("common.name"))
                HStack(spacing: 8) {
                    if p.language.asr != nil {
                        Text(app.languageLabel(p.language, modelId: p.modelId))
                        Text("·")
                    }
                    Text("\(app.num(p.wordCount)) \(app.t("studio.words"))")
                    if let index = p.mediaAudioIndex {
                        Text("·")
                        Text(app.t("studio.audioTrack", ["n": app.num(index)]))
                    }
                }
                .font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1)
            }
            Spacer(minLength: 0)
            if app.studioTab == .transcript && p.segments.contains(where: { !$0.originalText.isEmpty }) {
                CarbonSegmented(options: [(TranscriptViewMode.edited, app.t("studio.editedView")),
                                          (TranscriptViewMode.original, app.t("studio.originalView"))],
                                selection: _app.projectedValue.transcriptView)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .overlay(alignment: .bottom) { Hairline().padding(.horizontal, 12) }
    }

    // MARK: Subtitles

    private func subtitlesPane(_ p: Project) -> some View {
        let cues = app.currentCues
        let custom = p.cues != nil
        return GeometryReader { geo in
            let column = max(240, min(850, geo.size.width - 44))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    titleBlock(p)
                    HStack(spacing: 8) {
                        Text(app.t("studio.cueCount", ["n": app.num(cues.count)])).font(app.font(12)).foregroundStyle(theme.text3)
                        Pill(text: app.t(custom ? "studio.customCues" : (p.duration == 0 ? "studio.estimated" : "studio.autoCues")),
                             tint: custom || p.duration == 0 ? theme.amber : theme.green)
                        Spacer()
                        Button(app.t("studio.addCue")) { app.addCue() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                        if custom {
                            Button(app.t("studio.resetAuto")) { app.resetAutoCues() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                        }
                    }
                    if cues.isEmpty {
                        Text(app.t("studio.noCues")).font(app.font(13)).foregroundStyle(theme.text2).frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(cues.enumerated()), id: \.element.id) { idx, cue in
                                CueRow(index: idx, cue: cue,
                                       text: Binding(get: { cue.text }, set: { app.updateCueText(cue.id, text: $0) }),
                                       onStart: { app.updateCueStart(cue.id, value: $0) },
                                       onEnd: { app.updateCueEnd(cue.id, value: $0) },
                                       onDelete: { app.deleteCue(cue.id) })
                            }
                        }
                    }
                }
                .frame(width: column)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 60)
            }
        }
    }
}

// MARK: - Segment row

private struct SegmentRow: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    let projectID: String
    let seg: Segment
    let isSelected: Bool
    let isHovered: Bool
    let fontSize: CGFloat
    let showTimestamps: Bool
    let markEdits: Bool
    let originalView: Bool
    private let _text: SwiftUI.Binding<String>
    let onSelect: () -> Void
    let onHover: (Bool) -> Void
    let onSplit: () -> Void
    let onMerge: () -> Void
    let onRestore: () -> Void

    init(projectID: String, seg: Segment, isSelected: Bool, isHovered: Bool, fontSize: CGFloat, showTimestamps: Bool, markEdits: Bool, originalView: Bool, text: SwiftUI.Binding<String>, onSelect: @escaping () -> Void, onHover: @escaping (Bool) -> Void, onSplit: @escaping () -> Void, onMerge: @escaping () -> Void, onRestore: @escaping () -> Void) {
        self.projectID = projectID
        self.seg = seg
        self.isSelected = isSelected
        self.isHovered = isHovered
        self.fontSize = fontSize
        self.showTimestamps = showTimestamps
        self.markEdits = markEdits
        self.originalView = originalView
        self._text = text
        self.onSelect = onSelect
        self.onHover = onHover
        self.onSplit = onSplit
        self.onMerge = onMerge
        self.onRestore = onRestore
    }

    var body: some View {
        let dir = TextStyle.textDirection(originalView ? seg.originalText : seg.text)
        let empty = seg.originalText.isEmpty && seg.text.isEmpty
        let hours = (app.selectedProject?.duration ?? 0) >= 3600
        HStack(alignment: .top, spacing: 10) {
            if showTimestamps {
                let stamp = app.num(formatClock(seg.start, hours: hours))
                let canSeek = app.selectedProject?.mediaPath != nil
                Button { app.playback.seek(to: seg.start) } label: {
                    Text(stamp).font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(canSeek ? theme.accentText : theme.text2)
                        .environment(\.layoutDirection, .leftToRight)
                        .frame(width: hours ? 70 : 50, height: 27)
                }
                .buttonStyle(.plain)
                .disabled(!canSeek)
                .help(canSeek ? app.t("studio.jump", ["time": stamp]) : stamp)
                .accessibilityLabel(canSeek ? app.t("studio.jump", ["time": stamp]) : stamp)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let sp = seg.speaker, !sp.isEmpty {
                    Text(sp).font(AppFont.font(for: TextStyle.containsPersian(sp) ? .fa : .en, size: 12, weight: .semibold))
                        .foregroundStyle(theme.accentText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .environment(\.layoutDirection, dir == "rtl" ? .rightToLeft : .leftToRight)
                }
                if originalView {
                    Text(seg.originalText)
                        .font(AppFont.font(for: dir == "rtl" ? .fa : .en, size: fontSize, weight: .regular))
                        .foregroundStyle(theme.text)
                        .lineSpacing(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                        .environment(\.layoutDirection, dir == "rtl" ? .rightToLeft : .leftToRight)
                        .textSelection(.enabled)
                        .padding(.vertical, 4)
                } else {
                    EditableTextView(
                        text: _text, fontSize: fontSize, textColor: NSColor(theme.text), lineSpacing: 7,
                        onBeginEditing: { if app.selectedSegmentID != seg.id { app.selectSegment(seg.id, toggle: false) } }
                    )
                    .frame(maxWidth: .infinity, minHeight: empty ? 98 : 30, alignment: .topLeading)
                    .overlay(alignment: .topLeading) {
                        if empty {
                            Text(app.t("studio.placeholder")).font(app.font(fontSize)).foregroundStyle(theme.text3)
                                .padding(.top, 4).allowsHitTesting(false)
                        }
                    }
                    .id("\(projectID)-\(seg.id)-\(originalView)")
                }
                if seg.edited && markEdits && !originalView && !seg.originalText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(app.t("studio.editedTag")).font(app.font(11.5, .medium)).foregroundStyle(theme.accentText)
                            Spacer()
                            Button(app.t("studio.restore")) { onRestore() }
                                .buttonStyle(CarbonButtonStyle(variant: .ghost, compact: true))
                        }
                        OriginalPeek(original: seg.originalText, current: seg.text)
                    }
                    .padding(.leading, 9)
                    .overlay(alignment: .leading) { Rectangle().fill(theme.hairlineStrong).frame(width: 2) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                actions
            } label: {
                CarbonIcon(name: "ellipsis", size: 14, weight: .medium).frame(width: 24, height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .opacity(isHovered || isSelected ? 1 : 0.3)
            .help(app.t("studio.paragraphActions")).accessibilityLabel(app.t("studio.paragraphActions"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? theme.accentSoft.opacity(0.55) : (isHovered ? theme.hover.opacity(0.55) : Color.clear))
        )
        .overlay(alignment: .leading) {
            if isSelected { RoundedRectangle(cornerRadius: 2).fill(theme.accent).frame(width: 2.5).padding(.vertical, 8) }
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover(perform: onHover)
        .accessibilityAction(named: Text(app.t("studio.select"))) { onSelect() }
        .accessibilityAction(named: Text(app.t("copy.paragraph"))) { _ = app.copySegment(seg.id, kind: .cleanText, original: originalView) }
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        ParagraphCopyMenuItems(segmentID: seg.id, originalView: originalView)
        Divider()
        Button(app.t("studio.split")) { onSplit() }.disabled(cleanWords(seg.words).count < 2).help(app.t("studio.splitHelp"))
        Button(app.t("studio.merge")) { onMerge() }.disabled(app.selectedProject?.segments.last?.id == seg.id)
        if seg.edited && !seg.originalText.isEmpty { Button(app.t("studio.restore")) { onRestore() } }
    }
}

struct OriginalPeek: View {
    let original: String
    let current: String
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        let currentWords = Set(current.split(whereSeparator: { $0.isWhitespace }).map { String($0).trimmingCharacters(in: CharacterSet.punctuationCharacters) })
        let parts = original.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var out = AttributedString()
        for (i, w) in parts.enumerated() {
            var a = AttributedString(w)
            let core = w.trimmingCharacters(in: CharacterSet.punctuationCharacters)
            if !core.isEmpty && !currentWords.contains(core) {
                a.strikethroughStyle = .single
                a.foregroundColor = theme.text3
            } else {
                a.foregroundColor = theme.text2
            }
            out += a
            if i < parts.count - 1 { out += AttributedString(" ") }
        }
        return HStack(alignment: .top, spacing: 8) {
            Text(app.t("common.original")).font(app.font(10.5, .semibold)).foregroundStyle(theme.text3).padding(.top, 2)
            Text(out)
                .font(AppFont.font(for: TextStyle.containsPersian(original) ? .fa : .en, size: 13))
                .lineSpacing(4)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .environment(\.layoutDirection, TextStyle.textDirection(original) == "rtl" ? .rightToLeft : .leftToRight)
        }
    }
}

// MARK: - Cue row

private struct CueRow: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    let index: Int
    let cue: Cue
    private let _text: SwiftUI.Binding<String>
    let onStart: (Double) -> Void
    let onEnd: (Double) -> Void
    let onDelete: () -> Void

    init(index: Int, cue: Cue, text: SwiftUI.Binding<String>, onStart: @escaping (Double) -> Void, onEnd: @escaping (Double) -> Void, onDelete: @escaping () -> Void) {
        self.index = index
        self.cue = cue
        self._text = text
        self.onStart = onStart
        self.onEnd = onEnd
        self.onDelete = onDelete
    }
    private var _hover = SwiftUI.State<Bool>(initialValue: false)
    private var hover: Bool {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(app.num(index + 1))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.text3)
                .frame(width: 24, alignment: .trailing)
                .padding(.top, 7)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    HStack(spacing: 6) {
                        CueTimeField(seconds: cue.start, label: app.t("studio.start"), onCommit: onStart)
                        Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(theme.text3)
                        CueTimeField(seconds: cue.end, label: app.t("studio.end"), onCommit: onEnd)
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    Text(app.num(String(format: "%.1f", max(0, cue.end - cue.start))) + " " + app.t("common.sec"))
                        .font(app.font(11.5)).foregroundStyle(theme.text2).padding(.horizontal, 4)
                    Spacer()
                    Button { onDelete() } label: { CarbonIcon(name: "trash", size: 12) }
                        .buttonStyle(CarbonIconButtonStyle(size: 24))
                        .opacity(hover ? 1 : 0.35)
                        .help(app.t("common.delete"))
                }
                EditableTextView(
                    text: _text, fontSize: 15.5, weight: .regular,
                    textColor: NSColor(theme.text), lineSpacing: 4
                )
                .frame(maxWidth: .infinity)
                .frame(minHeight: 28)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.raised))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(hover ? theme.hairlineStrong : theme.hairline, lineWidth: 1))
        .onHover { hover = $0 }
    }
}

private struct CueTimeField: View {
    let seconds: Double
    let label: String
    let onCommit: (Double) -> Void
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _text = SwiftUI.State<String>(initialValue: "")
    private var _active = SwiftUI.FocusState<Bool>()
    private var text: String {
        get { _text.wrappedValue }
        nonmutating set { _text.wrappedValue = newValue }
    }

    var body: some View {
        TextField("", text: _text.projectedValue)
            .focused(_active.projectedValue)
            .accessibilityLabel(label)
            .textFieldStyle(.plain)
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(theme.text)
            .multilineTextAlignment(.center)
            .frame(width: 82, height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(theme.control))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.hairlineStrong, lineWidth: 1))
            .onAppear { text = formatted(seconds) }
            .onChange(of: seconds) { _, value in text = formatted(value) }
            .onChange(of: app.settings.persianDigits) { _, _ in text = formatted(seconds) }
            .onChange(of: _active.wrappedValue) { _, active in if !active { commit() } }
            .onSubmit { commit() }
    }

    private func formatted(_ value: Double) -> String {
        app.num(formatTimestampShort(value, separator: "."))
    }

    private func commit() {
        guard text != formatted(seconds) else { return }
        let value = parseCueTime(text)
        text = formatted(seconds)
        if let value { onCommit(value) }
    }
}

// MARK: - Inspector

struct InspectorView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    let project: Project

    private var selectedSegment: Segment? {
        guard let id = app.selectedSegmentID else { return nil }
        return project.segments.first { $0.id == id }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if app.studioTab == .subtitles { cueSettingsSection } else if selectedSegment != nil { segmentSection }
                detailsSection
                fileSection
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .background(theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(theme.hairline).frame(width: 1) }
    }

    private var inspectorTitle: some View {
        Text(app.t("studio.details").uppercased())
            .font(app.font(11, .semibold)).tracking(app.settings.uiLanguage == .fa ? 0 : 0.4).foregroundStyle(theme.text3)
    }
    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased()).font(app.font(11, .semibold)).tracking(app.settings.uiLanguage == .fa ? 0 : 0.4).foregroundStyle(theme.text3)
    }

    @ViewBuilder private var segmentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(app.tOr("studio.selectedParagraph", "Selected paragraph", "پاراگراف انتخاب‌شده"))
            if let seg = selectedSegment {
                if project.duration > 0 {
                    CarbonCard(padding: 0) {
                        VStack(spacing: 0) {
                            InfoRow(label: app.t("studio.start"), value: app.num(formatTimestampShort(seg.start, separator: ".")))
                            RowDivider()
                            InfoRow(label: app.t("studio.end"), value: app.num(formatTimestampShort(seg.end, separator: ".")))
                            RowDivider()
                            InfoRow(label: app.t("common.duration"), value: app.num(String(format: "%.1f", max(0, seg.end - seg.start))) + " " + app.t("common.sec"))
                        }
                    }
                }
                HStack(spacing: 6) {
                    CarbonIcon(name: "person", size: 12).foregroundStyle(theme.text3)
                    TextField(app.t("studio.speaker"), text: Binding(
                        get: { app.selectedProject?.segments.first(where: { $0.id == seg.id })?.speaker ?? "" },
                        set: { v in app.setSpeaker(seg.id, speaker: v) }
                    ))
                    .textFieldStyle(.plain).font(app.font(13))
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.hairline, lineWidth: 1))
                Text(app.t("studio.speakersNote")).font(app.font(11)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button(app.t("studio.split")) { app.splitSegment(seg.id) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).frame(maxWidth: .infinity).disabled(cleanWords(seg.words).count < 2).help(app.t("studio.splitHelp"))
                    Button(app.t("studio.merge")) { app.mergeWithNext(seg.id) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).frame(maxWidth: .infinity).disabled(project.segments.last?.id == seg.id)
                }
                if seg.edited && !seg.originalText.isEmpty {
                    Button(app.t("studio.restore")) { app.revertSegment(seg.id) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).frame(maxWidth: .infinity)
                }
                if seg.refined && !seg.edited {
                    Text(app.t("studio.editedNote")).font(app.font(11)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(app.tOr("studio.selectHint", "Select a paragraph to edit its timing, speaker and original text.", "برای ویرایش زمان‌بندی، گوینده و متن اصلی یک پاراگراف را انتخاب کنید."))
                    .font(app.font(12)).foregroundStyle(theme.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var cueSettingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(app.tOr("studio.cueSettings", "Cue settings", "تنظیمات زیرنویس"))
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    StepperRow(label: app.t("settings.maxChars"), value: Double(project.cueSettings.maxChars), range: 16...80, step: 2) { v in app.updateSelectedProject(undoKey: "cueMaxChars", actionName: app.tOr("studio.cueSettings", "Cue settings", "تنظیمات زیرنویس")) { $0.cueSettings.maxChars = Int(v) } }
                    RowDivider()
                    StepperRow(label: app.t("settings.maxDur"), value: project.cueSettings.maxDuration, range: 2...12, step: 0.5, format: "%.1f") { v in app.updateSelectedProject(undoKey: "cueMaxDur", actionName: app.tOr("studio.cueSettings", "Cue settings", "تنظیمات زیرنویس")) { $0.cueSettings.maxDuration = v } }
                    RowDivider()
                    StepperRow(label: app.t("settings.pauseBreak"), value: project.cueSettings.hold, range: 0...1.5, step: 0.05, format: "%.2f") { v in app.updateSelectedProject(undoKey: "cueHold", actionName: app.tOr("studio.cueSettings", "Cue settings", "تنظیمات زیرنویس")) { $0.cueSettings.hold = v } }
                    RowDivider()
                    StepperRow(label: app.t("studio.offset"), value: project.offset, range: -60...60, step: 0.1, format: "%.1f") { v in app.updateSelectedProject(undoKey: "offset", actionName: app.tOr("studio.offset", "Subtitle offset", "جابه‌جایی زیرنویس")) { $0.offset = v } }
                }
            }
            Text(app.tOr("studio.cueSettingsNote", "Applies to automatic cues. Edited cues are kept until you reset to automatic.", "روی زیرنویس‌های خودکار اعمال می‌شود. زیرنویس‌های ویرایش‌شده تا بازنشانی خودکار باقی می‌مانند."))
                .font(app.font(11)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            inspectorTitle
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    if project.language.asr != nil {
                        InfoRow(label: app.t("common.language"), value: app.languageLabel(project.language, modelId: project.modelId))
                        RowDivider()
                    }
                    InfoRow(label: app.t("models.source"), value: project.sourceName.isEmpty ? project.name : project.sourceName)
                    if project.duration > 0 {
                        RowDivider()
                        InfoRow(label: app.t("common.quality"), value: app.qualityName(project.quality))
                        RowDivider()
                        InfoRow(label: app.t("common.duration"), value: app.num(formatClock(project.duration, hours: project.duration >= 3600)))
                    }
                    RowDivider()
                    InfoRow(label: app.t("common.words"), value: app.num(project.wordCount))
                    RowDivider()
                    InfoRow(label: app.t("studio.paragraphs"), value: app.num(project.segments.count))
                    if project.language.detected != nil, let c = project.language.confidence {
                        RowDivider()
                        InfoRow(label: app.t("settings.confidence"), value: app.num(String(format: "%.0f%%", c * 100)))
                    }
                }
            }
        }
    }

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle(app.t("studio.files"))
            Button { app.exportBackupPanel() } label: {
                HStack(spacing: 7) {
                    CarbonIcon(name: "archivebox", size: 12)
                    Text(app.t("library.backupExport"))
                    Spacer()
                }
            }
            .buttonStyle(CarbonButtonStyle(variant: .secondary, fullWidth: true))
            if project.mediaPath != nil {
                Button { app.revealSelectedProject() } label: {
                    HStack(spacing: 7) {
                        CarbonIcon(name: "folder", size: 12)
                        Text(app.t("library.reveal"))
                        Spacer()
                    }
                }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, fullWidth: true))
            }
        }
    }
}

struct StepperRow: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    var format: String = "%.0f"
    let onChange: (Double) -> Void
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(2)
            Spacer(minLength: 6)
            Text(app.num(String(format: format, value))).font(.system(size: 12.5, weight: .medium).monospacedDigit()).foregroundStyle(theme.text)
            HStack(spacing: 0) {
                Button { if value - step >= range.lowerBound { onChange(((value - step) * 100).rounded() / 100) } } label: { CarbonIcon(name: "minus", size: 10) }
                    .buttonStyle(CarbonIconButtonStyle(size: 26)).disabled(value <= range.lowerBound)
                Button { if value + step <= range.upperBound { onChange(((value + step) * 100).rounded() / 100) } } label: { CarbonIcon(name: "plus", size: 10) }
                    .buttonStyle(CarbonIconButtonStyle(size: 26)).disabled(value >= range.upperBound)
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(theme.control))
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}
