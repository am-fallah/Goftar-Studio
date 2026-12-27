// Carbon · Library: searchable project index in list and grid layouts, backed by SQLite.
// Layout adapts to the available content width: filter segmented control → compact filter menu,
// search width adapts, secondary table columns collapse by priority, and header/rows share one model.
import SwiftUI
import AppKit
import GoftarKit

struct LibraryView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    private var list: [Project] { app.filteredProjects }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let columns = LibraryColumns.forWidth(width)
            VStack(spacing: 0) {
                if app.projects.isEmpty {
                    ScreenTopBar(title: app.t("library.title")) { EmptyView() }
                } else {
                    topBar(width: width)
                }
                Group {
                    if app.projects.isEmpty {
                        emptyLibrary
                    } else if list.isEmpty {
                        EmptyWorkspace(art: .searchEmpty,
                                       title: app.t(app.libraryQuery.isEmpty ? "library.noFiltered" : "library.noResults", ["q": app.libraryQuery]),
                                       detail: app.t("library.noResultsBody")) {
                            Button(app.t("library.clearFilters")) { app.libraryQuery = ""; app.libraryFilter = .all }
                                .buttonStyle(CarbonButtonStyle(variant: .secondary))
                        }
                    } else if app.libraryLayout == .list {
                        listView(columns: columns)
                    } else {
                        gridView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                if !list.isEmpty { footer }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(theme.content)
        .alert(
            app.t("library.deleteTitle", ["name": app.projects.first(where: { $0.id == app.libraryDeleteTarget })?.name ?? ""]),
            isPresented: Binding(get: { app.libraryDeleteTarget != nil }, set: { if !$0 { app.libraryDeleteTarget = nil } })
        ) {
            Button(app.t("common.cancel"), role: .cancel) { app.libraryDeleteTarget = nil }
            Button(app.t("common.delete"), role: .destructive) {
                if let id = app.libraryDeleteTarget { app.deleteProject(id) }
                app.libraryDeleteTarget = nil
            }
        } message: {
            Text(app.t("library.deleteBody"))
        }
    }

    // MARK: Top bar

    private func filterTitle(_ f: LibraryFilter) -> String {
        switch f {
        case .all: return app.t("common.all")
        case .audio: return app.t("common.audio")
        case .video: return app.t("common.video")
        case .recording: return app.t("common.recording")
        }
    }

    private var filterSegmented: some View {
        CarbonSegmented(options: [(LibraryFilter.all, filterTitle(.all)), (.audio, filterTitle(.audio)), (.video, filterTitle(.video)), (.recording, filterTitle(.recording))], selection: _app.projectedValue.libraryFilter)
            .fixedSize()
    }

    private var filterMenu: some View {
        Menu {
            ForEach(LibraryFilter.allCases, id: \.self) { f in
                Button { app.libraryFilter = f } label: { Text(filterTitle(f) + (app.libraryFilter == f ? " ✓" : "")) }
            }
        } label: {
            HStack(spacing: 6) {
                CarbonIcon(name: "line.3.horizontal.decrease", size: 11.5).foregroundStyle(theme.text2)
                Text(filterTitle(app.libraryFilter)).font(app.font(12.5, .medium)).foregroundStyle(theme.text).lineLimit(1)
                CarbonIcon(name: "chevron.down", size: 8.5).foregroundStyle(theme.text3)
            }
            .padding(.horizontal, 9).frame(height: 29)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(app.tOr("library.filter", "Filter projects", "صافی پروژه‌ها"))
        .accessibilityLabel(app.tOr("library.filter", "Filter projects", "صافی پروژه‌ها"))
    }

    private var layoutToggle: some View {
        HStack(spacing: 2) {
            Button { app.libraryLayout = .list } label: { CarbonIcon(name: "list.bullet", size: 13) }
                .buttonStyle(CarbonIconButtonStyle(size: 28, prominent: app.libraryLayout == .list))
                .help(app.t("library.viewList")).accessibilityLabel(app.t("library.viewList"))
            Button { app.libraryLayout = .grid } label: { CarbonIcon(name: "square.grid.2x2", size: 13) }
                .buttonStyle(CarbonIconButtonStyle(size: 28, prominent: app.libraryLayout == .grid))
                .help(app.t("library.viewGrid")).accessibilityLabel(app.t("library.viewGrid"))
        }
    }

    private func importButton(compact: Bool) -> some View {
        Button { app.importPanel() } label: {
            if compact {
                CarbonIcon(name: "plus", size: 11.5, weight: .semibold)
            } else {
                HStack(spacing: 6) { CarbonIcon(name: "plus", size: 11, weight: .semibold); Text(app.t("library.importMedia")).lineLimit(1) }
            }
        }
        .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
        .help(app.t("library.importMedia"))
        .accessibilityLabel(app.t("library.importMedia"))
    }

    @ViewBuilder private func topBar(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            if width >= 900 {
                // Wide: title, segmented filter, adaptive search, layout toggle, labelled import.
                HStack(spacing: 8) {
                    topTitle
                    Spacer(minLength: 8)
                    filterSegmented
                    CarbonSearchField(placeholder: app.t("common.search"), text: _app.projectedValue.libraryQuery, width: min(230, max(150, width - 650)))
                    layoutToggle
                    importButton(compact: false)
                }
                .padding(.horizontal, 20)
                .frame(height: 52)
            } else if width >= 740 {
                // Medium: compact filter menu frees room for the search field.
                HStack(spacing: 8) {
                    topTitle
                    Spacer(minLength: 8)
                    filterMenu
                    CarbonSearchField(placeholder: app.t("common.search"), text: _app.projectedValue.libraryQuery, width: min(220, max(130, width - 490)))
                    layoutToggle
                    importButton(compact: false)
                }
                .padding(.horizontal, 20)
                .frame(height: 52)
            } else {
                // Compact: actions on the first row, flexible search + filter on the second.
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        topTitle
                        Spacer(minLength: 8)
                        layoutToggle
                        importButton(compact: true)
                    }
                    HStack(spacing: 8) {
                        CarbonSearchField(placeholder: app.t("common.search"), text: _app.projectedValue.libraryQuery, width: nil)
                        filterMenu
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
            Hairline()
        }
        .background(theme.content)
    }

    private var topTitle: some View {
        Text(app.t("library.title"))
            .font(app.font(16, .semibold))
            .foregroundStyle(theme.text)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var emptyLibrary: some View {
        EmptyWorkspace(art: .libraryEmpty, title: app.t("library.empty"), detail: app.t("library.emptyBody")) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) { emptyActions }
                VStack(spacing: 9) { emptyActions }
            }
        }
    }

    @ViewBuilder private var emptyActions: some View {
        Button { app.go(.live) } label: { HStack(spacing: 6) { CarbonIcon(name: "mic", size: 12); Text(app.t("library.newRecording")) } }.buttonStyle(CarbonButtonStyle(variant: .primary))
        Button { app.importPanel() } label: { HStack(spacing: 6) { CarbonIcon(name: "arrow.down.to.line", size: 12); Text(app.t("library.importMedia")) } }.buttonStyle(CarbonButtonStyle(variant: .secondary))
        Button { app.newEmptyTranscript() } label: { HStack(spacing: 6) { CarbonIcon(name: "plus", size: 12); Text(app.t("studio.new")) } }.buttonStyle(CarbonButtonStyle(variant: .secondary))
    }

    // MARK: List

    private func listView(columns: LibraryColumns) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(app.t("common.name")).frame(maxWidth: .infinity, alignment: .leading)
                if columns.words { Text(app.t("common.words")).frame(width: LibraryColumns.wordsWidth, alignment: .trailing) }
                if columns.duration { Text(app.t("common.duration")).frame(width: LibraryColumns.durationWidth, alignment: .trailing) }
                if columns.language { Text(app.t("common.language")).frame(width: LibraryColumns.languageWidth, alignment: .trailing) }
                if columns.type { Text(app.t("common.type")).frame(width: LibraryColumns.typeWidth, alignment: .trailing) }
                if columns.modified { Text(app.t("common.modified")).frame(width: LibraryColumns.modifiedWidth, alignment: .trailing) }
                Color.clear.frame(width: 28, height: 1)
            }
            .font(app.font(11.5, .medium)).foregroundStyle(theme.text3)
            .padding(.horizontal, 32).padding(.top, 10).padding(.bottom, 6)
            .accessibilityHidden(true)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(list) { p in
                        ProjectListRow(project: p, columns: columns)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: Grid

    private var gridView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 360), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(list) { p in ProjectGridCell(project: p) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 8) {
                Text(app.t("library.count", ["n": app.num(list.count)])).font(app.font(12)).foregroundStyle(theme.text3).lineLimit(1)
                Spacer(minLength: 8)
                Menu {
                    ForEach(LibrarySort.allCases, id: \.self) { s in
                        Button { app.librarySort = s } label: { Text("\(sortTitle(s))\(app.librarySort == s ? " ✓" : "")") }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(app.tOr("library.sort", "Sort by", "مرتب‌سازی بر اساس")).foregroundStyle(theme.text3)
                        Text(sortTitle(app.librarySort)).foregroundStyle(theme.text2)
                        CarbonIcon(name: "chevron.down", size: 9).foregroundStyle(theme.text3)
                    }
                    .font(app.font(12))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(app.tOr("library.sort", "Sort by", "مرتب‌سازی بر اساس"))
            }
            .padding(.horizontal, 24).frame(height: 34)
        }
        .background(theme.sidebar.opacity(0.4))
    }

    private func sortTitle(_ s: LibrarySort) -> String {
        switch s {
        case .recent: return app.t("library.recentlyModified")
        case .oldest: return app.t("library.oldest")
        case .name: return app.t("library.nameAZ")
        case .longest: return app.t("library.longest")
        }
    }
}

func relativeDate(_ d: Date, _ lang: UILanguage) -> String {
    let cal = Calendar.current
    let tf = DateFormatter()
    tf.locale = Locale(identifier: lang.localeIdentifier)
    tf.dateFormat = "HH:mm"
    let time = tf.string(from: d)
    if cal.isDateInToday(d) { return "\(lang == .fa ? "امروز" : "Today") · \(time)" }
    if cal.isDateInYesterday(d) { return "\(lang == .fa ? "دیروز" : "Yesterday") · \(time)" }
    let df = DateFormatter()
    df.locale = Locale(identifier: lang.localeIdentifier)
    df.dateFormat = lang == .fa ? "d MMM" : "MMM d"
    return "\(df.string(from: d)) · \(time)"
}

private struct ProjectListRow: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    let project: Project
    let columns: LibraryColumns
    private var _hover = SwiftUI.State<Bool>(initialValue: false)
    private var hover: Bool {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

    var body: some View {
        let isSel = app.selectedProjectID == project.id
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isSel ? theme.raised.opacity(0.7) : theme.control).frame(width: 36, height: 36)
                CarbonIcon(name: iconName, size: 15).foregroundStyle(isSel ? theme.accentText : theme.text2)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name).font(app.font(13.5, .semibold)).foregroundStyle(isSel ? theme.accentText : theme.text).lineLimit(1).truncationMode(.middle)
                if !project.snippet.isEmpty {
                    Text(project.snippet).font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if columns.words { Text(app.num(project.wordCount)).frame(width: LibraryColumns.wordsWidth, alignment: .trailing) }
            if columns.duration { Text(app.num(formatClock(project.duration, hours: project.duration >= 3600))).frame(width: LibraryColumns.durationWidth, alignment: .trailing) }
            if columns.language { Text(app.languageLabel(project.language, modelId: project.modelId)).frame(width: LibraryColumns.languageWidth, alignment: .trailing).lineLimit(1).truncationMode(.tail) }
            if columns.type { Text(app.t("common.\(project.kind.rawValue)")).frame(width: LibraryColumns.typeWidth, alignment: .trailing).lineLimit(1) }
            if columns.modified { Text(app.num(relativeDate(project.updatedAt, app.settings.uiLanguage))).frame(width: LibraryColumns.modifiedWidth, alignment: .trailing).lineLimit(1) }
            Menu {
                ProjectActions(project: project)
            } label: {
                CarbonIcon(name: "ellipsis", size: 13).foregroundStyle(theme.text2).frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(app.tOr("library.rowMenu", "Project actions", "کارهای پروژه"))
        }
        .font(app.font(12.5))
        .foregroundStyle(theme.text2)
        .monospacedDigit()
        .padding(.horizontal, 12)
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSel ? theme.accentSoft : (hover ? theme.hover : .clear))
        )
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(isSel ? theme.accent.opacity(0.25) : (hover ? theme.hairline : Color.clear), lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { app.openProject(project.id) }
        .onTapGesture(count: 1) { app.selectedProjectID = project.id }
        .accessibilityAddTraits(isSel ? .isSelected : [])
        .accessibilityAction { app.openProject(project.id) }
        .contextMenu { ProjectActions(project: project) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(project.name), \(app.t("common.\(project.kind.rawValue)")), \(app.languageLabel(project.language, modelId: project.modelId))")
    }


    private var iconName: String {
        switch project.kind {
        case .video: return "film"
        case .recording: return "mic"
        case .audio: return "waveform"
        }
    }
}

private struct ProjectActions: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    let project: Project

    var body: some View {
        Button(app.t("library.openEditor")) { app.openProject(project.id) }
        Button(app.t("common.duplicate")) { app.duplicateProject(project.id) }
        LibraryCopyMenu(project: project)
        Divider()
        Button(app.t("library.exportProject") + "…") { app.selectedProjectID = project.id; app.exportSheet = true }
        Button(app.tOr("library.backupExport", "Export backup…", "خروجی پشتیبان…")) { app.selectedProjectID = project.id; app.exportBackupPanel() }
        Button(app.t("library.reveal")) { app.selectedProjectID = project.id; app.revealSelectedProject() }
        Divider()
        Button(app.t("library.deleteShort"), role: .destructive) { app.libraryDeleteTarget = project.id }
    }
}

/// The same nine copy profiles in both list rows and grid cards, sharing the export serializers.
private struct LibraryCopyMenu: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    let project: Project

    var body: some View {
        Menu(app.tOr("copy.menu", "Copy", "رونوشت")) {
            ForEach([TranscriptCopyKind.cleanText, .paragraphs, .continuous], id: \.rawValue) { k in
                Button(app.t(k.titleKey)) { _ = app.copyProjectTranscript(id: project.id, kind: k) }
            }
            Divider()
            Button(app.t(TranscriptCopyKind.timestamps.titleKey)) { _ = app.copyProjectTranscript(id: project.id, kind: .timestamps) }
            Button(app.t(TranscriptCopyKind.speakers.titleKey)) { _ = app.copyProjectTranscript(id: project.id, kind: .speakers) }
                .disabled(!TranscriptClipboard.hasSpeakers(project))
            Divider()
            Button(app.t(TranscriptCopyKind.markdown.titleKey)) { _ = app.copyProjectTranscript(id: project.id, kind: .markdown) }
            Divider()
            ForEach([TranscriptCopyKind.srt, .vtt, .sbv], id: \.rawValue) { k in
                Button(app.t(k.titleKey)) { _ = app.copyProjectTranscript(id: project.id, kind: k) }
            }
        }
    }
}

private struct ProjectGridCell: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    let project: Project
    private var _hover = SwiftUI.State<Bool>(initialValue: false)
    private var hover: Bool {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

    var body: some View {
        let isSel = app.selectedProjectID == project.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.control).frame(width: 28, height: 28)
                    CarbonIcon(name: project.kind == .video ? "film" : (project.kind == .recording ? "mic" : "waveform"), size: 12).foregroundStyle(theme.text2)
                }
                Text(app.t("common.\(project.kind.rawValue)")).font(app.font(11.5, .medium)).foregroundStyle(theme.text3)
                Spacer()
                Text(app.num(relativeDate(project.updatedAt, app.settings.uiLanguage))).font(app.font(11)).foregroundStyle(theme.text3).lineLimit(1)
                Menu { ProjectActions(project: project) } label: {
                    CarbonIcon(name: "ellipsis", size: 12).foregroundStyle(theme.text2).frame(width: 20, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(app.t("library.rowMenu"))
            }
            Text(project.name).font(app.font(14, .semibold)).foregroundStyle(isSel ? theme.accentText : theme.text).lineLimit(1)
            Text(project.snippet.isEmpty ? app.t("library.noText") : project.snippet)
                .font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(3).frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
            HStack(spacing: 6) {
                Text(app.num(formatClock(project.duration, hours: project.duration >= 3600))).monospacedDigit()
                Text("·")
                Text("\(app.num(project.wordCount)) \(app.t("common.words"))")
                Spacer(minLength: 4)
                Text(app.languageLabel(project.language, modelId: project.modelId)).lineLimit(1)
            }
            .font(app.font(11.5)).foregroundStyle(theme.text3)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(isSel ? theme.accentSoft : (hover ? theme.panel : theme.raised)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(isSel ? theme.accent.opacity(0.35) : (hover ? theme.hairlineStrong : theme.hairline), lineWidth: 1))
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { app.openProject(project.id) }
        .onTapGesture(count: 1) { app.selectedProjectID = project.id }
        .accessibilityAddTraits(isSel ? .isSelected : [])
        .accessibilityAction { app.openProject(project.id) }
        .contextMenu { ProjectActions(project: project) }
    }
}
