// Carbon · Transcript Studio: editable segments with untouched original text, subtitle cues and inspector.
import SwiftUI
import AppKit
import GoftarKit

struct StudioView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _heights = SwiftUI.State<[String: CGFloat]>(initialValue: [:])
    private var heights: [String: CGFloat] {
        get { _heights.wrappedValue }
        nonmutating set { _heights.wrappedValue = newValue }
    }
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
                        Group {
                            if app.studioTab == .transcript { transcriptPane(project) } else { subtitlesPane(project) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            heights = [:]
            app.selectedSegmentID = nil
            app.selectedSegmentIDs = []
            app.inspectorVisible = true
            inspectorPopover = false
            app.findOpen = false
        }
    }

    // MARK: Top bar

    private func topBar(narrow: Bool) -> some View {
        let _ = app.undoRevision
        return HStack(spacing: 8) {
            if !app.focusMode {
                Button { app.flushSave(); app.go(.library) } label: { CarbonIcon(name: "chevron.backward", size: 13) }
                    .buttonStyle(CarbonIconButtonStyle())
                    .help(app.t("nav.back"))
            } else {
                Button { app.focusMode = false } label: { CarbonIcon(name: "rectangle.compress.vertical", size: 13) }
                    .buttonStyle(CarbonIconButtonStyle())
                    .help(app.t("studio.exitFocus"))
            }
            if let p = app.selectedProject {
                Text(p.name).font(app.font(14.5, .semibold)).foregroundStyle(theme.text).lineLimit(1).truncationMode(.middle)
            } else {
                Text(app.t("nav.studio")).font(app.font(16, .semibold)).foregroundStyle(theme.text).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let p = app.selectedProject {
                undoRedoButtons
                if !narrow {
                    CarbonSegmented(options: [(StudioTab.transcript, app.t("studio.transcript")), (StudioTab.subtitles, app.t("studio.subtitles"))], selection: _app.projectedValue.studioTab)
                        .fixedSize()
                } else {
                    tabMenu
                }
                Button { app.openFind() } label: { CarbonIcon(name: "magnifyingglass", size: 13.5) }
                    .buttonStyle(CarbonIconButtonStyle())
                    .help(app.t("studio.find"))
                if !app.focusMode {
                    Button {
                        if narrow { inspectorPopover.toggle() } else { app.inspectorVisible.toggle() }
                    } label: { CarbonIcon(name: "sidebar.right", size: 14) }
                    .buttonStyle(CarbonIconButtonStyle(prominent: narrow ? inspectorPopover : app.inspectorVisible))
                    .help(app.tOr("studio.inspector", "Inspector", "بازرس"))
                    .accessibilityLabel(app.tOr("studio.inspector", "Inspector", "بازرس"))
                    .popover(isPresented: Binding(get: { narrow && inspectorPopover }, set: { inspectorPopover = $0 }), arrowEdge: .bottom) {
                        InspectorView(project: p)
                            .frame(width: 300, height: 540)
                            .environment(\.theme, theme)
                            .environment(\.layoutDirection, app.isRTL ? .rightToLeft : .leftToRight)
                    }
                }
                Button { if app.reduceMotion { app.focusMode.toggle() } else { withAnimation(.easeInOut(duration: 0.16)) { app.focusMode.toggle() } } } label: { CarbonIcon(name: app.focusMode ? "rectangle.compress.vertical" : "eye", size: 14) }
                    .buttonStyle(CarbonIconButtonStyle(prominent: app.focusMode))
                    .help(app.focusMode ? app.t("studio.exitFocus") : app.t("studio.focus"))
                TranscriptCopyMenuButton()
                Menu {
                    ForEach(ExportFormat.allCases, id: \.self) { f in
                        Button { app.exportSelected(format: f) } label: { Text("\(app.t("common.export")) \(app.t(f.titleKey))") }
                    }
                    Divider()
                    Button(app.t("studio.exportTitle") + "…") { app.exportSheet = true }
                    Button(app.tOr("library.backupExport", "Export backup…", "خروجی پشتیبان…")) { app.exportBackupPanel() }
                } label: {
                    HStack(spacing: 6) {
                        CarbonIcon(name: "square.and.arrow.up", size: 12, weight: .semibold)
                        if !narrow || app.focusMode { Text(app.t("common.export")).font(app.font(13, .semibold)).lineLimit(1) }
                    }
                }
                .menuStyle(.button)
                .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
                .fixedSize()
                .help(app.t("studio.exportTitle"))
                .accessibilityLabel(app.t("studio.exportTitle"))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(theme.content)
        .overlay(alignment: .bottom) { Hairline() }
    }

    private var tabMenu: some View {
        Menu {
            Button { app.studioTab = .transcript } label: { Text(app.t("studio.transcript") + (app.studioTab == .transcript ? " ✓" : "")) }
            Button { app.studioTab = .subtitles } label: { Text(app.t("studio.subtitles") + (app.studioTab == .subtitles ? " ✓" : "")) }
        } label: {
            HStack(spacing: 5) {
                CarbonIcon(name: app.studioTab == .transcript ? "doc.text" : "captions.bubble", size: 12)
                Text(app.t(app.studioTab == .transcript ? "studio.transcript" : "studio.subtitles")).font(app.font(12.5, .medium)).lineLimit(1)
                CarbonIcon(name: "chevron.down", size: 8.5).foregroundStyle(theme.text3)
            }
            .padding(.horizontal, 9).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(app.tOr("studio.switchTab", "Switch section", "تغییر بخش"))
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
            let column = max(200, geo.size.width - 48 - 24 - (app.settings.showTimestamps ? 58 : 0))
            ScrollView {
                VStack(spacing: 0) {
                    if app.findOpen { findBar(p) }
                    titleBlock(p)
                    if p.segments.isEmpty {
                        VStack(spacing: 10) {
                            Text(app.t("studio.emptyBody")).font(app.font(13)).foregroundStyle(theme.text2).multilineTextAlignment(.center).frame(maxWidth: 420)
                            Button(app.t("media.choose")) { app.go(.media) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                            Button(app.t("studio.addCue")) { app.addCue() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                        }
                        .padding(.top, 36).padding(.bottom, 60)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(p.segments.enumerated()), id: \.element.id) { idx, seg in
                                SegmentRow(
                                    projectID: p.id, seg: seg, index: idx, columnWidth: column,
                                    isSelected: app.isSegmentSelected(seg.id),
                                    isHovered: hoveredSegment == seg.id,
                                    fontSize: CGFloat(app.settings.editorFontSize),
                                    showTimestamps: app.settings.showTimestamps,
                                    markEdits: app.settings.markEdits,
                                    originalView: app.transcriptView == .original,
                                    text: Binding(
                                        get: {
                                            if originalView(p) { return p.segments.first(where: { $0.id == seg.id })?.originalText ?? seg.originalText }
                                            return p.segments.first(where: { $0.id == seg.id })?.text ?? seg.text
                                        },
                                        set: { new in if !originalView(p) { app.updateSegment(seg.id, text: new) } }
                                    ),
                                    height: heightBinding(seg.id),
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
                        .padding(.horizontal, 24)
                        .padding(.bottom, 60)
                    }
                }
            }
        }
    }

    private func originalView(_ p: Project) -> Bool { app.transcriptView == .original }

    private func heightBinding(_ id: String) -> Binding<CGFloat> {
        Binding(get: { heights[id] ?? 36 }, set: { heights[id] = $0 })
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
        VStack(spacing: 8) {
            TextField(app.t("studio.untitled"), text: Binding(
                get: { app.selectedProject?.name ?? p.name },
                set: { new in app.updateSelectedProject { $0.name = new } }
            ))
            .textFieldStyle(.plain)
            .font(app.font(22, .semibold))
            .foregroundStyle(theme.text)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 620)
            .accessibilityLabel(app.t("common.name"))

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    if !p.sourceName.isEmpty {
                        Text(p.sourceName).lineLimit(1).truncationMode(.middle)
                        Text("·").foregroundStyle(theme.text3)
                    }
                    Text(app.languageLabel(p.language, modelId: p.modelId)).lineLimit(1)
                    Text("·").foregroundStyle(theme.text3)
                    Text(app.qualityName(p.quality)).lineLimit(1)
                    Text("·").foregroundStyle(theme.text3)
                    Text("\(app.num(p.wordCount)) \(app.t("studio.words"))").lineLimit(1)
                    if app.editedSegmentCount(p) > 0 {
                        Text("·").foregroundStyle(theme.text3)
                        Text("\(app.t("studio.editedTag")): \(app.num(app.editedSegmentCount(p)))").lineLimit(1)
                    }
                }
                HStack(spacing: 6) {
                    Text(app.languageLabel(p.language, modelId: p.modelId)).lineLimit(1)
                    Text("·").foregroundStyle(theme.text3)
                    Text("\(app.num(p.wordCount)) \(app.t("studio.words"))").lineLimit(1)
                    if app.editedSegmentCount(p) > 0 {
                        Text("·").foregroundStyle(theme.text3)
                        Text("\(app.t("studio.editedTag")): \(app.num(app.editedSegmentCount(p)))").lineLimit(1)
                    }
                }
            }
            .font(app.font(12))
            .foregroundStyle(theme.text2)

            // Decorative transcript waveform with real duration + edited/original view toggle.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    waveformStrip(p)
                    viewToggle
                }
                VStack(spacing: 8) {
                    waveformStrip(p)
                    viewToggle
                }
            }
            .frame(maxWidth: 820)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 18)
        .padding(.bottom, 16)
    }

    @ViewBuilder private func waveformStrip(_ p: Project) -> some View {
        if p.duration > 0 {
            HStack(spacing: 10) {
                Text(formatClock(0, hours: p.duration >= 3600)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(theme.text3)
                WaveformView(seed: abs(p.id.hashValue % 97) + 3, bars: 96, progress: 0.0)
                    .frame(height: 26)
                Text(formatClock(p.duration, hours: p.duration >= 3600)).font(.system(size: 11.5, weight: .medium).monospacedDigit()).foregroundStyle(theme.text)
            }
        } else {
            Spacer(minLength: 0)
        }
    }

    private var viewToggle: some View {
        CarbonSegmented(options: [(TranscriptViewMode.edited, app.t("studio.editedView")), (TranscriptViewMode.original, app.t("studio.originalView"))], selection: _app.projectedValue.transcriptView)
            .fixedSize()
    }

    // MARK: Subtitles

    private func subtitlesPane(_ p: Project) -> some View {
        let cues = app.currentCues
        let custom = p.cues != nil
        return GeometryReader { geo in
            let textWidth = max(140, geo.size.width - 48 - 24 - 36 - 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(app.t("studio.cues")).font(app.font(13, .semibold)).foregroundStyle(theme.text)
                        Text(app.t("studio.cueCount", ["n": app.num(cues.count)])).font(app.font(12)).foregroundStyle(theme.text3)
                        Pill(text: custom ? app.t("studio.customCues") : app.t("studio.autoCues"), tint: custom ? theme.amber : theme.green)
                        Spacer()
                        Button(app.t("studio.addCue")) { app.addCue() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                        if custom {
                            Button(app.t("studio.resetAuto")) { app.resetAutoCues() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                        }
                    }
                    if cues.isEmpty {
                        Text(app.t("studio.emptyBody")).font(app.font(13)).foregroundStyle(theme.text2).frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(cues.enumerated()), id: \.element.id) { idx, cue in
                                CueRow(index: idx, cue: cue, textWidth: textWidth,
                                       text: Binding(get: { app.currentCues.first(where: { $0.id == cue.id })?.text ?? cue.text }, set: { app.updateCueText(cue.id, text: $0) }),
                                       height: heightBinding(cue.id),
                                       onStart: { app.updateCueStart(cue.id, value: $0) },
                                       onEnd: { app.updateCueEnd(cue.id, value: $0) },
                                       onDelete: { app.deleteCue(cue.id) })
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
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
    let index: Int
    let columnWidth: CGFloat
    let isSelected: Bool
    let isHovered: Bool
    let fontSize: CGFloat
    let showTimestamps: Bool
    let markEdits: Bool
    let originalView: Bool
    private let _text: SwiftUI.Binding<String>
    private let _height: SwiftUI.Binding<CGFloat>
    private var text: String {
        get { _text.wrappedValue }
        nonmutating set { _text.wrappedValue = newValue }
    }
    private var height: CGFloat {
        get { _height.wrappedValue }
        nonmutating set { _height.wrappedValue = newValue }
    }
    let onSelect: () -> Void
    let onHover: (Bool) -> Void
    let onSplit: () -> Void
    let onMerge: () -> Void
    let onRestore: () -> Void

    init(projectID: String, seg: Segment, index: Int, columnWidth: CGFloat, isSelected: Bool, isHovered: Bool, fontSize: CGFloat, showTimestamps: Bool, markEdits: Bool, originalView: Bool, text: SwiftUI.Binding<String>, height: SwiftUI.Binding<CGFloat>, onSelect: @escaping () -> Void, onHover: @escaping (Bool) -> Void, onSplit: @escaping () -> Void, onMerge: @escaping () -> Void, onRestore: @escaping () -> Void) {
        self.projectID = projectID
        self.seg = seg
        self.index = index
        self.columnWidth = columnWidth
        self.isSelected = isSelected
        self.isHovered = isHovered
        self.fontSize = fontSize
        self.showTimestamps = showTimestamps
        self.markEdits = markEdits
        self.originalView = originalView
        self._text = text
        self._height = height
        self.onSelect = onSelect
        self.onHover = onHover
        self.onSplit = onSplit
        self.onMerge = onMerge
        self.onRestore = onRestore
    }

    var body: some View {
        let dir = TextStyle.textDirection(originalView ? seg.originalText : seg.text)
        let measuredHeight = EditableTextView.measureHeight(text: text, width: columnWidth, fontSize: fontSize, lineSpacing: 7)
        HStack(alignment: .top, spacing: 14) {
            if showTimestamps {
                Text(app.num(formatClock(seg.start, hours: seg.start >= 3600 || (app.selectedProject?.duration ?? 0) >= 3600)))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.text3)
                    .frame(width: 44, alignment: .trailing)
                    .padding(.top, 8)
            }
            VStack(alignment: .leading, spacing: 6) {
                if seg.speaker != nil || isHovered || isSelected {
                    HStack(spacing: 6) {
                        if let sp = seg.speaker, !sp.isEmpty {
                            Text(sp).font(app.font(11.5, .semibold)).foregroundStyle(theme.accentText)
                        }
                        if isSelected {
                            Text("\(app.t("studio.start")) \(app.num(formatTimestampShort(seg.start, separator: ".")))")
                                .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(theme.text3)
                        }
                        Spacer(minLength: 4)
                        if isHovered || isSelected {
                            Button { onSplit() } label: { CarbonIcon(name: "scissors", size: 11.5) }
                                .buttonStyle(CarbonIconButtonStyle(size: 24)).help(app.t("studio.split"))
                            Button { onMerge() } label: { CarbonIcon(name: "arrow.triangle.merge", size: 11.5) }
                                .buttonStyle(CarbonIconButtonStyle(size: 24)).help(app.t("studio.merge"))
                            ParagraphCopyIconButton(segmentID: seg.id, originalView: originalView)
                        }
                    }
                    .frame(height: 22)
                    .padding(.top, 2)
                }
                if originalView {
                    Text(seg.originalText)
                        .font(app.font(fontSize))
                        .foregroundStyle(theme.text)
                        .lineSpacing(7)
                        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: dir == "rtl" ? .trailing : .leading, vertical: .center))
                        .multilineTextAlignment(dir == "rtl" ? .trailing : .leading)
                        .environment(\.layoutDirection, dir == "rtl" ? .rightToLeft : .leftToRight)
                        .textSelection(.enabled)
                        .padding(.vertical, 4)
                } else {
                    EditableTextView(
                        text: _text, fontSize: fontSize, weight: .regular,
                        textColor: NSColor(theme.text), lineSpacing: 7,
                        width: columnWidth, height: _height,
                        onBeginEditing: { if app.selectedSegmentID != seg.id { app.selectedSegmentID = seg.id } }
                    )
                    .frame(height: max(30, measuredHeight))
                    .id("\(projectID)-\(seg.id)-\(originalView)")
                }
                if seg.edited && markEdits && !originalView {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            StatusDot(color: theme.accent, size: 6)
                            Text(app.t("studio.editedTag")).font(app.font(11, .medium)).foregroundStyle(theme.accentText)
                            Spacer()
                            Button(app.t("studio.restore")) { onRestore() }
                                .buttonStyle(CarbonButtonStyle(variant: .ghost, compact: true))
                        }
                        OriginalPeek(original: seg.originalText, current: seg.text)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(theme.panel))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? theme.accentSoft : (isHovered ? theme.hover.opacity(0.6) : Color.clear))
        )
        .overlay(alignment: app.isRTL ? .trailing : .leading) {
            if isSelected { RoundedRectangle(cornerRadius: 2).fill(theme.accent).frame(width: 3).padding(.vertical, 8) }
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover(perform: onHover)
        .accessibilityAction(named: Text(app.tOr("studio.select", "Select paragraph", "انتخاب پاراگراف"))) { onSelect() }
        .accessibilityAction(named: Text(app.tOr("copy.paragraph", "Copy paragraph", "رونوشت پاراگراف"))) { _ = app.copySegment(seg.id, kind: .cleanText, original: originalView) }
        .contextMenu {
            ParagraphCopyMenuItems(segmentID: seg.id, originalView: originalView)
            Divider()
            Button(app.t("studio.split")) { onSplit() }
            Button(app.t("studio.merge")) { onMerge() }
            if seg.edited { Button(app.t("studio.restore")) { onRestore() } }
        }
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
                .font(app.font(13))
                .lineSpacing(4)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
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
    let textWidth: CGFloat
    private let _text: SwiftUI.Binding<String>
    private let _height: SwiftUI.Binding<CGFloat>
    private var text: String {
        get { _text.wrappedValue }
        nonmutating set { _text.wrappedValue = newValue }
    }
    private var height: CGFloat {
        get { _height.wrappedValue }
        nonmutating set { _height.wrappedValue = newValue }
    }
    let onStart: (Double) -> Void
    let onEnd: (Double) -> Void
    let onDelete: () -> Void

    init(index: Int, cue: Cue, textWidth: CGFloat, text: SwiftUI.Binding<String>, height: SwiftUI.Binding<CGFloat>, onStart: @escaping (Double) -> Void, onEnd: @escaping (Double) -> Void, onDelete: @escaping () -> Void) {
        self.index = index
        self.cue = cue
        self.textWidth = textWidth
        self._text = text
        self._height = height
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
        let measuredHeight = EditableTextView.measureHeight(text: text, width: textWidth, fontSize: 15.5, lineSpacing: 4)
        HStack(alignment: .top, spacing: 12) {
            Text(app.num(index + 1))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.text3)
                .frame(width: 24, alignment: .trailing)
                .padding(.top, 7)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    CueTimeField(seconds: cue.start, onCommit: onStart)
                    Text("→").foregroundStyle(theme.text3).font(.system(size: 11))
                    CueTimeField(seconds: cue.end, onCommit: onEnd)
                    Text("· \(String(format: "%.1f", max(0, cue.end - cue.start)))s").font(.system(size: 11).monospacedDigit()).foregroundStyle(theme.text3)
                    Spacer()
                    Button { onDelete() } label: { CarbonIcon(name: "trash", size: 12) }
                        .buttonStyle(CarbonIconButtonStyle(size: 24))
                        .opacity(hover ? 1 : 0.35)
                        .help(app.t("common.delete"))
                }
                EditableTextView(
                    text: _text, fontSize: 15.5, weight: .regular,
                    textColor: NSColor(theme.text), lineSpacing: 4,
                    width: textWidth, height: _height, onBeginEditing: nil
                )
                .frame(maxWidth: .infinity)
                .frame(height: max(26, measuredHeight))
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
    let onCommit: (Double) -> Void
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _text = SwiftUI.State<String>(initialValue: "")
    private var text: String {
        get { _text.wrappedValue }
        nonmutating set { _text.wrappedValue = newValue }
    }

    var body: some View {
        TextField("", text: _text.projectedValue)
            .textFieldStyle(.plain)
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(theme.text)
            .multilineTextAlignment(.center)
            .frame(width: 72, height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(theme.control))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.hairlineStrong, lineWidth: 1))
            .onAppear { text = formatTimestampShort(seconds, separator: ".") }
            .onChange(of: seconds) { _, new in text = formatTimestampShort(new, separator: ".") }
            .onSubmit { commit() }
    }
    private func commit() {
        if let v = parseCueTime(text) { onCommit(v) }
        text = formatTimestampShort(parseCueTime(text) ?? seconds, separator: ".")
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
                if app.studioTab == .subtitles { cueSettingsSection } else { segmentSection }
                detailsSection
                exportSection
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .background(theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(theme.hairline).frame(width: 1) }
    }

    private var inspectorTitle: some View {
        Text(app.t(app.studioTab == .subtitles ? "settings.subtitles" : "studio.details").uppercased())
            .font(app.font(11, .semibold)).tracking(app.settings.uiLanguage == .fa ? 0 : 0.4).foregroundStyle(theme.text3)
    }
    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased()).font(app.font(11, .semibold)).tracking(app.settings.uiLanguage == .fa ? 0 : 0.4).foregroundStyle(theme.text3)
    }

    @ViewBuilder private var segmentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(app.tOr("studio.selectedParagraph", "Selected paragraph", "پاراگراف انتخاب‌شده"))
            if let seg = selectedSegment {
                CarbonCard(padding: 0) {
                    VStack(spacing: 0) {
                        InfoRow(label: app.t("studio.start"), value: app.num(formatTimestampShort(seg.start, separator: ".")))
                        RowDivider()
                        InfoRow(label: app.t("studio.end"), value: app.num(formatTimestampShort(seg.end, separator: ".")))
                        RowDivider()
                        InfoRow(label: app.t("common.duration"), value: app.num(String(format: "%.1f", max(0, seg.end - seg.start))) + " " + app.t("common.sec"))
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
                    Button(app.t("studio.split")) { app.splitSegment(seg.id) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).frame(maxWidth: .infinity)
                    Button(app.t("studio.merge")) { app.mergeWithNext(seg.id) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).frame(maxWidth: .infinity).disabled(project.segments.last?.id == seg.id)
                }
                if seg.edited {
                    Button(app.t("studio.restore")) { app.revertSegment(seg.id) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).frame(maxWidth: .infinity)
                    Text(app.t("studio.editedNote")).font(app.font(11)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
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
                    InfoRow(label: app.t("common.language"), value: app.languageLabel(project.language, modelId: project.modelId))
                    RowDivider()
                    InfoRow(label: app.t("models.source"), value: project.sourceName.isEmpty ? project.name : project.sourceName)
                    RowDivider()
                    InfoRow(label: app.t("common.quality"), value: app.qualityName(project.quality))
                    RowDivider()
                    InfoRow(label: app.t("common.duration"), value: app.num(formatClock(project.duration, hours: project.duration >= 3600)))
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

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(app.t("common.export"))
            Button { app.exportSheet = true } label: { HStack(spacing: 7) { CarbonIcon(name: "square.and.arrow.up", size: 12); Text(app.t("studio.exportTitle") + "…").font(app.font(13, .medium)); Spacer() } }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, fullWidth: true))
            InspectorCopyMenu()
            Button { app.exportBackupPanel() } label: { HStack(spacing: 7) { CarbonIcon(name: "archivebox", size: 12); Text(app.tOr("library.backupExport", "Export backup…", "خروجی پشتیبان…")).font(app.font(13, .medium)); Spacer() } }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, fullWidth: true))
            Button { app.revealSelectedProject() } label: { HStack(spacing: 7) { CarbonIcon(name: "folder", size: 12); Text(app.t("library.reveal")).font(app.font(13, .medium)); Spacer() } }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, fullWidth: true))
            Text(app.tOr("studio.copyNote", "Plain text without timestamps is the default copy action. ⌘C still copies selected text.", "متن ساده بدون زمان پیش‌فرض رونوشت است. ⌘C همچنان متن انتخاب‌شده را رونوشت می‌کند.")).font(app.font(11)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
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
