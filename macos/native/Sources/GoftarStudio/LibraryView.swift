// Carbon · Library: searchable project index in list and grid layouts, backed by SQLite.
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
        VStack(spacing: 0) {
            ScreenTopBar(title: app.t("library.title")) {
                CarbonSegmented(options: [(LibraryFilter.all, app.t("common.all")), (.audio, app.t("common.audio")), (.video, app.t("common.video")), (.recording, app.t("common.recording"))], selection: _app.projectedValue.libraryFilter)
                CarbonSearchField(placeholder: app.t("common.search"), text: _app.projectedValue.libraryQuery, width: 210)
                CarbonSegmented(options: [(LibraryLayout.list, "list.bullet"), (.grid, "square.grid.2x2")], selection: _app.projectedValue.libraryLayout) // replaced below by icons
                    .hidden()
                HStack(spacing: 2) {
                    Button { app.libraryLayout = .list } label: { CarbonIcon(name: "list.bullet", size: 13) }
                        .buttonStyle(CarbonIconButtonStyle(size: 28, prominent: app.libraryLayout == .list)).help(app.t("library.viewList"))
                    Button { app.libraryLayout = .grid } label: { CarbonIcon(name: "square.grid.2x2", size: 13) }
                        .buttonStyle(CarbonIconButtonStyle(size: 28, prominent: app.libraryLayout == .grid)).help(app.t("library.viewGrid"))
                }
                Button {
                    app.importPanel()
                } label: {
                    HStack(spacing: 6) { CarbonIcon(name: "arrow.down.to.line", size: 11.5, weight: .semibold); Text(app.t("library.importMedia")) }
                }
                .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
            }
            if app.projects.isEmpty {
                emptyLibrary
            } else if list.isEmpty {
                EmptyStateView(icon: "magnifyingglass", title: app.t("library.noResults", ["q": app.libraryQuery]), bodyText: app.t("library.noResultsBody"), actionTitle: app.t("library.clearSearch")) { app.libraryQuery = ""; app.libraryFilter = .all }
            } else if app.libraryLayout == .list {
                listView
            } else {
                gridView
            }
            footer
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

    private var emptyLibrary: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(theme.accentSoft).frame(width: 64, height: 64)
                CarbonIcon(name: "square.stack", size: 24, weight: .regular).foregroundStyle(theme.accentText)
            }
            Text(app.t("library.empty")).font(app.font(17, .semibold)).foregroundStyle(theme.text)
            Text(app.t("library.emptyBody")).font(app.font(13)).foregroundStyle(theme.text2).multilineTextAlignment(.center).frame(maxWidth: 400).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { app.go(.live) } label: { HStack(spacing: 6) { CarbonIcon(name: "mic", size: 12); Text(app.t("library.newRecording")) } }.buttonStyle(CarbonButtonStyle(variant: .primary))
                Button { app.importPanel() } label: { HStack(spacing: 6) { CarbonIcon(name: "arrow.down.to.line", size: 12); Text(app.t("library.importMedia")) } }.buttonStyle(CarbonButtonStyle(variant: .secondary))
                Button { app.newEmptyTranscript() } label: { HStack(spacing: 6) { CarbonIcon(name: "plus", size: 12); Text(app.t("studio.new")) } }.buttonStyle(CarbonButtonStyle(variant: .secondary))
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: List

    private var listView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(app.t("common.name")).frame(maxWidth: .infinity, alignment: .leading)
                Text(app.t("common.words")).frame(width: 62, alignment: .trailing)
                Text(app.t("common.duration")).frame(width: 66, alignment: .trailing)
                Text(app.t("common.language")).frame(width: 108, alignment: .trailing)
                Text(app.t("common.type")).frame(width: 86, alignment: .trailing)
                Text(app.t("common.modified")).frame(width: 138, alignment: .trailing)
                Color.clear.frame(width: 28)
            }
            .font(app.font(11.5, .medium)).foregroundStyle(theme.text3)
            .padding(.horizontal, 28).padding(.top, 12).padding(.bottom, 8)
            .environment(\.layoutDirection, .leftToRight)

            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(list) { p in
                        ProjectListRow(project: p)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
    }

    // MARK: Grid

    private var gridView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 380), spacing: 12)], spacing: 12) {
                ForEach(list) { p in ProjectGridCell(project: p) }
            }
            .padding(20)
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 8) {
                Text(app.t("library.count", ["n": app.num(list.count)])).font(app.font(12)).foregroundStyle(theme.text3)
                Spacer()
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
    private var _hover = SwiftUI.State<Bool>(initialValue: false)
    private var hover: Bool {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

    private var selected: Bool { app.selectedProjectID == project.id || app.selectedProject?.id == project.id && false }

    var body: some View {
        let isSel = app.selectedProjectID == project.id
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isSel ? theme.raised.opacity(0.7) : theme.control).frame(width: 36, height: 36)
                CarbonIcon(name: iconName, size: 15).foregroundStyle(isSel ? theme.accentText : theme.text2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name).font(app.font(13.5, .semibold)).foregroundStyle(isSel ? theme.accentText : theme.text).lineLimit(1).truncationMode(.middle)
                if !project.snippet.isEmpty {
                    Text(project.snippet).font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(app.num(project.wordCount)).frame(width: 62, alignment: .trailing)
            Text(app.num(formatClock(project.duration, hours: project.duration >= 3600))).frame(width: 66, alignment: .trailing)
            Text(app.languageLabel(project.language, modelId: project.modelId)).frame(width: 108, alignment: .trailing).lineLimit(1)
            Text(app.t("common.\(project.kind.rawValue)")).frame(width: 86, alignment: .trailing)
            Text(app.num(relativeDate(project.updatedAt, app.settings.uiLanguage))).frame(width: 138, alignment: .trailing).lineLimit(1)
            Menu {
                rowMenu
            } label: {
                CarbonIcon(name: "ellipsis", size: 13).foregroundStyle(theme.text2).frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .font(app.font(12.5))
        .foregroundStyle(theme.text2)
        .monospacedDigit()
        .padding(.horizontal, 12)
        .frame(height: 50)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSel ? theme.accentSoft : (hover ? theme.hover.opacity(0.55) : theme.raised.opacity(0.0)))
        )
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(isSel ? theme.accent.opacity(0.25) : (hover ? theme.hairline : Color.clear), lineWidth: 1))
        .contentShape(Rectangle())
        .environment(\.layoutDirection, .leftToRight)
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { app.openProject(project.id) }
        .onTapGesture(count: 1) { app.selectedProjectID = project.id }
        .contextMenu { rowMenu }
    }

    @ViewBuilder private var rowMenu: some View {
        Button(app.t("library.openEditor")) { app.openProject(project.id) }
        Button(app.t("common.duplicate")) { app.duplicateProject(project.id) }
        Divider()
        Button(app.t("library.exportProject") + "…") { app.selectedProjectID = project.id; app.exportSheet = true }
        Button(app.t("library.reveal")) { app.selectedProjectID = project.id; app.revealSelectedProject() }
        Divider()
        Button(app.t("library.deleteShort"), role: .destructive) { app.libraryDeleteTarget = project.id }
    }

    private var iconName: String {
        switch project.kind {
        case .video: return "film"
        case .recording: return "mic"
        case .audio: return "waveform"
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
                Text(app.num(relativeDate(project.updatedAt, app.settings.uiLanguage))).font(app.font(11)).foregroundStyle(theme.text3)
            }
            Text(project.name).font(app.font(14, .semibold)).foregroundStyle(isSel ? theme.accentText : theme.text).lineLimit(1)
            Text(project.snippet.isEmpty ? app.t("studio.emptyBody") : project.snippet)
                .font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(3).frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
            HStack(spacing: 6) {
                Text(app.num(formatClock(project.duration, hours: project.duration >= 3600))).monospacedDigit()
                Text("·")
                Text("\(app.num(project.wordCount)) \(app.t("common.words"))")
                Spacer()
                Text(app.languageLabel(project.language, modelId: project.modelId)).lineLimit(1)
            }
            .font(app.font(11.5)).foregroundStyle(theme.text3)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(isSel ? theme.accentSoft : theme.raised))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(isSel ? theme.accent.opacity(0.35) : (hover ? theme.hairlineStrong : theme.hairline), lineWidth: 1))
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { app.openProject(project.id) }
        .onTapGesture(count: 1) { app.selectedProjectID = project.id }
        .contextMenu {
            Button(app.t("library.openEditor")) { app.openProject(project.id) }
            Button(app.t("common.duplicate")) { app.duplicateProject(project.id) }
            Button(app.t("library.exportProject") + "…") { app.selectedProjectID = project.id; app.exportSheet = true }
            Divider()
            Button(app.t("library.deleteShort"), role: .destructive) { app.libraryDeleteTarget = project.id }
        }
    }
}
