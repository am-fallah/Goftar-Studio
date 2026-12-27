// Carbon · local language packs, explicit official updates and recovery.
import SwiftUI
import AppKit
import GoftarKit

struct ModelsView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var expanded = SwiftUI.State(initialValue: false)

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 815
            VStack(spacing: 0) {
                ScreenTopBar(title: app.t("models.title")) {
                    CarbonSearchField(placeholder: app.t("common.search"), text: _app.projectedValue.modelSearch,
                                      width: compact ? 162 : 226)
                    Button { app.importModelPanel() } label: {
                        HStack(spacing: 6) {
                            CarbonIcon(name: "folder", size: 12)
                            if !compact { Text(app.t("models.importLocal")) }
                        }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                    .accessibilityLabel(app.t("models.importLocal")).help(app.t("models.importLocal"))
                    .disabled(!app.canChangeModels)
                    Button { app.checkModelUpdates() } label: {
                        HStack(spacing: 6) {
                            if app.checkingUpdates { ProgressView().controlSize(.mini) }
                            else { CarbonIcon(name: "arrow.clockwise", size: 12, weight: .medium) }
                            Text(app.t("models.checkUpdates"))
                        }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                    .disabled(app.checkingUpdates || app.installingModelID != nil || app.modelsProvisioning)
                }
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if app.liveStatus.isActive || app.activeJobCount > 0 {
                                Label(app.t("models.busy"), systemImage: "waveform")
                                    .font(app.font(12)).foregroundStyle(theme.text2)
                            }
                            if app.modelsProvisioning {
                                HStack { ProgressView().controlSize(.small); Text(app.t("models.preparing")) }
                                    .font(app.font(13)).foregroundStyle(theme.text2)
                            } else if app.filteredInstalled.isEmpty && app.availableModels.isEmpty {
                                Text(app.t("models.noResults", ["q": app.modelSearch]))
                                    .font(app.font(14)).foregroundStyle(theme.text2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                let installed = app.filteredInstalled.compactMap(\.model)
                                if !installed.isEmpty {
                                    section(installed, title: "models.installed", installed: true)
                                }
                                if app.modelSearch.isEmpty {
                                    DisclosureGroup(isExpanded: expanded.projectedValue) {
                                        HelperFiles()
                                    } label: {
                                        HStack {
                                            Text(app.t("models.builtIn"))
                                            Spacer()
                                            Text(app.t("models.diskTotal", ["size": app.num(formatSizeMB(app.storageModelsBytes))]))
                                                .monospacedDigit()
                                        }
                                        .font(app.font(12.5)).foregroundStyle(theme.text2)
                                    }
                                    .padding(.horizontal, 4)
                                }
                                if !app.availableModels.isEmpty {
                                    section(app.availableModels, title: "models.available", installed: false)
                                }
                            }
                        }
                        .padding(.horizontal, compact ? 14 : 22)
                        .padding(.vertical, 22)
                    }
                    .frame(maxWidth: .infinity)
                    ModelInspectorView().frame(width: min(328, max(260, geo.size.width * 0.34)))
                }
            }
        }
        .background(theme.content)
        .onAppear { app.refreshModels() }
        .alert(decisionTitle, isPresented: Binding(get: { app.modelDecision != nil },
                                                  set: { if !$0 { app.modelDecision = nil } }),
               presenting: app.modelDecision) { decision in
            Button(app.t(decision.removing ? "models.remove" : "models.rollback"),
                   role: decision.removing ? .destructive : nil) { app.confirmModelDecision(decision) }
            Button(app.t("common.cancel"), role: .cancel) {}
        } message: { decision in
            Text(app.t(decision.removing ? "models.removeBody" : "models.confirmRestore"))
        }
    }

    private var decisionTitle: String {
        guard let d = app.modelDecision else { return "" }
        return app.t(d.removing ? "models.removeTitle" : "models.restoreTitle", ["name": app.modelDisplayName(d.pack)])
    }

    private func section(_ models: [CatalogModel], title: String, installed: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Text(app.t(title)).font(app.font(14, .semibold)).foregroundStyle(theme.text)
                Text(app.num(models.count)).font(app.font(13)).foregroundStyle(theme.text2)
                Spacer()
                if !installed {
                    Text(app.t("models.downloadSize")).font(app.font(12)).foregroundStyle(theme.text2)
                }
            }
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(models) { pack in
                        if pack.id != models.first?.id { RowDivider() }
                        ModelRow(pack: pack, installed: app.installedModel(pack.id))
                    }
                }
            }
        }
    }
}

private struct HelperFiles: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        VStack(spacing: 10) {
            file("TinyLID", "models.helperLid", AppPaths.lidPath)
            file("Silero VAD", "settings.vad", AppPaths.vadPath)
            file("TinyPAR", "models.helperPar", AppPaths.paraPath)
        }.padding(.top, 10)
    }

    private func file(_ title: String, _ detail: String, _ path: URL) -> some View {
        let size = (try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return HStack {
            Text(title).font(app.font(13, .medium)).foregroundStyle(theme.text)
            Text(app.t(detail)).font(app.font(12)).foregroundStyle(theme.text2)
            Spacer()
            Text(size > 0 ? app.num(formatSizeMB(Int64(size))) : app.t("models.missing"))
                .font(app.font(12)).foregroundStyle(size > 0 ? theme.text2 : theme.amber)
        }
    }
}

private struct ModelRow: View {
    let pack: CatalogModel
    let installed: InstalledModel?
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var hover = SwiftUI.State(initialValue: false)
    private var selected: Bool { app.selectedModelID == pack.id }
    private var busy: Bool { app.installingModelID == pack.id }

    var body: some View {
        HStack(spacing: 8) {
            Button { app.selectedModelID = selected ? nil : pack.id } label: {
                HStack(spacing: 11) {
                    CarbonIcon(name: installed == nil ? "globe" : "checkmark.circle.fill", size: 16)
                        .foregroundStyle(installed == nil ? theme.text2 : theme.accentText)
                        .frame(width: 22).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.name(for: pack)).font(app.font(13.5, .medium)).foregroundStyle(theme.text).lineLimit(1)
                        if busy && app.installFraction > 0 {
                            ProgressView(value: app.installFraction).controlSize(.small)
                        } else {
                            subtitle
                        }
                    }
                    Spacer(minLength: 4)
                    let bytes = installed?.fileBytes ?? Int64(app.updateCache?.packs[pack.id]?.gzBytes ?? pack.upstreamGzBytes ?? pack.gzBytes)
                    Text(app.num(formatSizeMB(bytes))).font(app.font(12)).monospacedDigit()
                        .foregroundStyle(theme.text2).fixedSize()
                }
                .frame(minHeight: 54).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(app.name(for: pack))
            if installed == nil {
                Button { app.installOrUpdateModel(pack.id) } label: {
                    CarbonIcon(name: "arrow.down.circle", size: 16, weight: .medium)
                }
                .buttonStyle(CarbonIconButtonStyle(size: 28, prominent: selected))
                .disabled(!app.canChangeModels)
                .help(app.t("models.install")).accessibilityLabel(app.t("models.install") + " " + app.name(for: pack))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 2)
        .background(selected ? theme.accentSoft : hover.wrappedValue ? theme.hover.opacity(0.65) : .clear)
        .onHover { hover.wrappedValue = $0 }
        .contextMenu {
            Group {
                if let installed {
                    Button(app.t("models.verify")) { app.verifyModel(pack.id) }
                    if app.updateStatus(for: installed).state == .updateAvailable {
                        Button(app.t("models.update")) { app.installOrUpdateModel(pack.id) }
                    }
                    if installed.hasBackup {
                        Button(app.t("models.rollback")) { app.modelDecision = .rollback(pack.id) }
                    }
                } else {
                    Button(app.t("models.install")) { app.installOrUpdateModel(pack.id) }
                }
                Button(app.t("models.importLocal")) { app.importModelPanel(for: pack.id) }
                if installed != nil {
                    Divider()
                    Button(app.t("models.remove"), role: .destructive) { app.modelDecision = .remove(pack.id) }
                }
            }.disabled(!app.canChangeModels)
        }
    }

    private var subtitle: some View {
        let otherName = app.isRTL ? pack.nameEn : pack.languageSummary
        return Group {
            if busy {
                Text(app.installStage).foregroundStyle(theme.accentText)
            } else if app.verifyingIDs.contains(pack.id) {
                Text(app.t("models.verifying")).foregroundStyle(theme.accentText)
            } else if let result = app.verifications[pack.id], !result.ok {
                Text(app.t("models.verifyFailed")).foregroundStyle(theme.red)
            } else if let installed, app.updateStatus(for: installed).state == .updateAvailable {
                Text(app.t("models.updateAvailable")).foregroundStyle(theme.accentText)
            } else if app.verifications[pack.id]?.ok == true {
                Text(app.t("models.verified")).foregroundStyle(theme.green)
            } else {
                Text(otherName)
                    .foregroundStyle(theme.text2)
            }
        }.font(app.font(12)).lineLimit(1)
    }
}

private struct ModelInspectorView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        Group {
            if let c = app.selectedModelID.flatMap(app.catalogModel) {
                let installed = app.installedModel(c.id)
                if app.offlineModelID == c.id && installed == nil {
                    EmptyWorkspace(art: .modelOffline, title: app.t("models.offlineTitle"),
                                   detail: app.t("models.offlineBody", ["name": app.name(for: c)])) {
                        VStack(spacing: 8) {
                            Button(app.t("common.retry")) { app.installOrUpdateModel(c.id) }
                                .buttonStyle(CarbonButtonStyle(variant: .primary))
                            importButton(c.id)
                        }.disabled(!app.canChangeModels)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            header(c)
                            if let m = installed { details(m) } else { available(c) }
                            source
                        }
                        .padding(16)
                    }.id(c.id)
                }
            } else {
                EmptyWorkspace(art: .modelPacks, title: app.t("models.packTitle"),
                               detail: app.t("models.inspectorEmpty")) { EmptyView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(theme.hairline).frame(width: 1) }
    }

    private func header(_ c: CatalogModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(app.name(for: c)).font(app.font(17, .semibold)).foregroundStyle(theme.text).fixedSize(horizontal: false, vertical: true)
            Text(app.isRTL ? c.nameEn : c.languageSummary)
                .font(app.font(12.5, .medium)).foregroundStyle(theme.text2)
                .fixedSize(horizontal: false, vertical: true)
            if let m = app.installedModel(c.id), c.id == "fa" && m.meta.catalogVerified {
                Text(app.t("models.persianVersion")).font(app.font(12)).foregroundStyle(theme.accentText)
            }
        }
    }

    private func details(_ m: InstalledModel) -> some View {
        let update = app.updateStatus(for: m)
        let checking = app.verifyingIDs.contains(m.id)
        return VStack(alignment: .leading, spacing: 12) {
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    InfoRow(label: app.t("models.source"), value: sourceName(m.meta.source))
                    RowDivider()
                    InfoRow(label: app.t("models.size"), value: app.num(formatSizeMB(m.fileBytes)))
                    if let rev = update.installedRevision {
                        RowDivider()
                        InfoRow(label: app.t("models.revision"), value: String(rev.prefix(8)), mono: true)
                    }
                    RowDivider()
                    InfoRow(label: app.t("models.lastChecked"),
                            value: app.updateCache.map { Format.dateShort($0.checkedAt, app.settings.uiLanguage) } ?? app.t("models.never"))
                    if update.state != .local {
                        RowDivider()
                        InfoRow(label: app.t("common.status"), value: updateDescription(update))
                    }
                    RowDivider()
                    checksum(m.meta.sha256)
                }
            }
            if app.installingModelID == m.id {
                progress
            } else {
                if update.state == .updateAvailable {
                    Button(app.t("models.update")) { app.installOrUpdateModel(m.id) }
                        .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true, fullWidth: true))
                        .disabled(!app.canChangeModels)
                }
                HStack(spacing: 8) {
                    Button { app.verifyModel(m.id) } label: {
                        HStack(spacing: 6) {
                            if checking { ProgressView().controlSize(.mini) }
                            else { CarbonIcon(name: "checkmark.shield", size: 12) }
                            Text(app.t(checking ? "models.verifying" : "models.verify"))
                        }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true, fullWidth: true))
                    Button { app.modelDecision = .remove(m.id) } label: { CarbonIcon(name: "trash", size: 13) }
                        .buttonStyle(CarbonIconButtonStyle(size: 28))
                        .help(app.t("models.remove")).accessibilityLabel(app.t("models.remove"))
                }.disabled(!app.canChangeModels)
                if let result = app.verifications[m.id] {
                    Label(app.t(result.ok ? "models.verified" : "models.verifyFailed"),
                          systemImage: result.ok ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(result.ok ? theme.green : theme.red).font(app.font(12.5, .medium))
                }
                importButton(m.id).disabled(!app.canChangeModels)
                if m.hasBackup {
                    Button(app.t("models.rollback")) { app.modelDecision = .rollback(m.id) }
                        .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true, fullWidth: true))
                        .disabled(!app.canChangeModels)
                    Text(app.t("models.rollbackNote")).font(app.font(12)).foregroundStyle(theme.text2)
                }
            }
        }
    }

    private func available(_ c: CatalogModel) -> some View {
        let cached = app.updateCache?.packs[c.id]
        let bytes = cached?.gzBytes ?? c.upstreamGzBytes ?? c.gzBytes
        return VStack(alignment: .leading, spacing: 12) {
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    InfoRow(label: app.t("models.downloadSize"), value: app.num(formatSizeMB(Int64(bytes))))
                    RowDivider()
                    InfoRow(label: app.t(cached == nil ? "models.pinned" : "models.revision"),
                            value: String((cached == nil ? Catalog.shared.pinnedRevision :
                                           (app.updateCache?.release.revision ?? Catalog.shared.pinnedRevision)).prefix(8)), mono: true)
                    RowDivider()
                    checksum(cached?.gzSha256 ?? c.upstreamGzSha256 ?? c.sha256)
                }
            }
            if app.installingModelID == c.id {
                progress
            } else {
                Button { app.installOrUpdateModel(c.id) } label: {
                    Label(app.t("models.install"), systemImage: "arrow.down")
                }
                .buttonStyle(CarbonButtonStyle(variant: .primary, fullWidth: true))
                .disabled(!app.canChangeModels)
                importButton(c.id).disabled(!app.canChangeModels)
            }
            Text(app.t("models.installNote")).font(app.font(12)).foregroundStyle(theme.text2)
        }
    }

    private func importButton(_ id: String) -> some View {
        Button { app.importModelPanel(for: id) } label: {
            Label(app.t("models.importLocal"), systemImage: "folder")
        }
        .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true, fullWidth: true))
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(app.installStage).font(app.font(13, .medium)).foregroundStyle(theme.text)
            if app.installFraction > 0 {
                ProgressView(value: app.installFraction).controlSize(.small)
            } else { ProgressView().controlSize(.small) }
        }
    }

    private func checksum(_ digest: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("SHA-256").font(app.font(12)).foregroundStyle(theme.text2)
            Text(digest).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.text)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .environment(\.layoutDirection, .leftToRight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: 9) {
            Hairline()
            Text(app.t("models.official")).font(app.font(12.5, .medium)).foregroundStyle(theme.text)
            if let url = URL(string: "https://huggingface.co/\(AppInfo.hfRepo)") {
                Link(destination: url) {
                    HStack(spacing: 5) {
                        Text(AppInfo.hfRepo).lineLimit(1).truncationMode(.middle)
                        CarbonIcon(name: "arrow.up.right", size: 11)
                    }
                    .font(.system(size: 12)).foregroundStyle(theme.accentText)
                }
            }
            Text(app.t("models.licence")).font(app.font(12)).foregroundStyle(theme.text2)
            Text(app.t("models.checkNote")).font(app.font(12)).foregroundStyle(theme.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func updateDescription(_ status: ModelUpdateStatus) -> String {
        switch status.state {
        case .upToDate: return app.t("models.upToDate")
        case .updateAvailable: return app.t("models.updateAvailable")
        case .requiresAppUpdate: return app.t("models.requiresAppUpdate")
        case .local: return app.t("models.never")
        }
    }

    private func sourceName(_ source: ModelSourceKind) -> String {
        switch source {
        case .bundled: return app.t("models.bundled")
        case .downloaded: return app.t("models.downloaded")
        case .imported: return app.t("models.localFile")
        }
    }
}

private extension CatalogModel {
    var languageSummary: String {
        var seen = Set<String>()
        let names = langs.compactMap { lang -> String? in
            let code = String(lang.code.prefix { $0 != "-" && $0 != "_" })
            return seen.insert(code).inserted ? lang.native : nil
        }
        let label = names.joined(separator: " · ")
        return label.isEmpty || label == nameEn ? id.uppercased() : label
    }
}
