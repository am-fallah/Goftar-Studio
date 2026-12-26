// Carbon · Models: installed packs, engine helper files, catalogue, verification, manual updates and rollback.
import SwiftUI
import AppKit
import GoftarKit

struct ModelsView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        GeometryReader { geo in
            let inspectorWidth = min(322, max(250, geo.size.width * 0.36))
            let showInspector = geo.size.width >= 680
            VStack(spacing: 0) {
                ScreenTopBar(title: app.t("models.title")) {
                    ViewThatFits(in: .horizontal) {
                        CarbonSearchField(placeholder: app.t("common.search"), text: _app.projectedValue.modelSearch, width: 230)
                        CarbonSearchField(placeholder: app.t("common.search"), text: _app.projectedValue.modelSearch, width: 150)
                    }
                    Button { app.importModelPanel() } label: {
                        HStack(spacing: 6) { CarbonIcon(name: "folder", size: 12); Text(app.t("models.importLocal")).lineLimit(1) }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                    .disabled(app.installingModelID != nil)
                    Button { app.checkModelUpdates() } label: {
                        HStack(spacing: 6) {
                            if app.checkingUpdates { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 11, height: 11) }
                            else { CarbonIcon(name: "arrow.clockwise", size: 11.5, weight: .semibold) }
                            Text(app.t("models.checkUpdates")).lineLimit(1)
                        }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                    .disabled(app.checkingUpdates || app.installingModelID != nil)
                }
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            storageRow
                            installedSection
                            helpersSection
                            availableSection
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .padding(.bottom, 32)
                    }
                    .frame(maxWidth: .infinity)
                    if showInspector {
                        ModelInspectorView()
                            .frame(width: inspectorWidth)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(theme.content)
        .onAppear { app.refreshModels() }
    }

    // MARK: Storage row

    private var storageRow: some View {
        HStack(spacing: 12) {
            Text(app.t("models.storage")).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.control).frame(height: 6)
                    Capsule().fill(theme.accent).frame(width: max(6, geo.size.width * min(1, CGFloat(app.storageModelsBytes) / CGFloat(max(1, 512 * 1_000_000)))), height: 6)
                }.frame(maxHeight: .infinity)
            }
            .frame(minWidth: 48, idealWidth: 190, maxWidth: 190, minHeight: 18, idealHeight: 18, maxHeight: 18)
            Text(app.num(formatSizeMB(app.storageModelsBytes))).font(app.font(12.5, .medium)).foregroundStyle(theme.text).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("· \(app.num(app.installCount)) \(app.t("settings.packsInstalled"))").font(app.font(12)).foregroundStyle(theme.text3).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    Text(app.t("models.packs")).font(app.font(12)).foregroundStyle(theme.text3).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
                HStack(spacing: 8) {
                    Text("· \(app.num(app.installCount)) \(app.t("settings.packsInstalled"))").font(app.font(12)).foregroundStyle(theme.text3).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                }
                EmptyView()
            }
        }
        .padding(.bottom, 16)
    }

    // MARK: Installed

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: app.t("models.installed"), trailing: app.num(app.filteredInstalled.count))
            if app.filteredInstalled.isEmpty {
                Text(app.modelSearch.isEmpty ? app.tOr("models.emptyInstalled", "No language packs installed yet", "هنوز بسته زبانی نصب نشده است") : app.t("models.noResults", ["q": app.modelSearch]))
                    .font(app.font(12.5)).foregroundStyle(theme.text3).padding(.vertical, 12)
            }
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(app.filteredInstalled.enumerated()), id: \.element.id) { i, m in
                        if i > 0 { RowDivider() }
                        InstalledModelRow(model: m, selected: app.selectedModelID == m.id)
                    }
                }
            }
        }
        .padding(.bottom, 18)
    }

    // MARK: Helpers

    private var helpersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: app.t("models.builtIn"))
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    HelperRow(icon: "character.bubble", title: "TinyLID", subtitle: app.tOr("models.helperLid", "Language identification · 78 languages", "شناسایی زبان · ۷۸ زبان"), path: AppPaths.lidPath)
                    RowDivider()
                    HelperRow(icon: "waveform", title: "Silero VAD", subtitle: app.t("settings.vad"), path: AppPaths.vadPath)
                    RowDivider()
                    HelperRow(icon: "text.alignleft", title: "TinyPAR", subtitle: app.tOr("models.helperPar", "Paragraph formatting", "قالب‌بندی پاراگراف"), path: AppPaths.paraPath)
                }
            }
        }
        .padding(.bottom, 18)
    }

    // MARK: Available

    private var availableSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: app.t("models.available"), trailing: app.num(app.availableModels.count))
            if app.availableModels.isEmpty {
                Text(app.modelSearch.isEmpty ? app.tOr("models.allInstalled", "Every catalogue pack is installed", "همه بسته‌های فهرست نصب شده‌اند") : app.t("models.noResults", ["q": app.modelSearch]))
                    .font(app.font(12.5)).foregroundStyle(theme.text3).padding(.vertical, 12)
            }
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(app.availableModels.enumerated()), id: \.element.id) { i, m in
                        if i > 0 { RowDivider() }
                        AvailableModelRow(model: m, selected: app.selectedModelID == m.id)
                    }
                }
            }
        }
    }
}

private struct ModelIconTile: View {
    var size: CGFloat = 34
    var active: Bool = false
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? theme.raised : theme.control).frame(width: size, height: size)
            CarbonIcon(name: "globe", size: size * 0.44).foregroundStyle(active ? theme.accentText : theme.text2)
        }
    }
}

private struct InstalledModelRow: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    let model: InstalledModel
    let selected: Bool
    private var _hover = SwiftUI.State<Bool>(initialValue: false)
    private var hover: Bool {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

    private var update: ModelUpdateStatus { app.updateStatus(for: model) }
    private var isActive: Bool { app.engineLoaded.contains(model.id) || app.settings.lastModel == model.id }
    private var installing: Bool { app.installingModelID == model.id }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ModelIconTile(active: selected)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(app.modelDisplayName(model.id)).font(app.font(13.5, .semibold)).foregroundStyle(theme.text).lineLimit(1)
                    if isActive { Pill(text: app.t("models.active"), tint: theme.green) }
                    if update.state == .updateAvailable { Pill(text: app.t("models.updateAvailable"), tint: theme.amber) }
                    if installing {
                        Pill(text: app.installStage.isEmpty ? app.t("models.installing") : app.installStage, tint: theme.accent)
                    } else if app.verifyingIDs.contains(model.id) {
                        Pill(text: app.t("models.verifying"), tint: theme.accent)
                    } else if app.verifications[model.id]?.ok == true {
                        Pill(text: app.t("models.verified"), tint: theme.green)
                    }
                }
                Text(app.modelSubtitle(model.model, id: model.id))
                    .font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1)
                if installing {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.control).frame(height: 4)
                            Capsule().fill(theme.accent).frame(width: max(4, geo.size.width * CGFloat(app.installFraction)), height: 4)
                        }
                    }
                    .frame(height: 4).frame(maxWidth: 360).padding(.top, 3)
                }
            }
            Spacer(minLength: 8)
            if update.state == .updateAvailable && !installing {
                Button(app.t("models.update")) { app.installOrUpdateModel(model.id) }
                    .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
            }
            Text(app.num(formatSizeMB(model.fileBytes > 0 ? model.fileBytes : Int64(model.meta.rawBytes))))
                .font(app.font(12)).foregroundStyle(theme.text2).monospacedDigit()
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(selected ? theme.accentSoft : (hover ? theme.hover.opacity(0.5) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { app.selectedModelID = model.id }
        .contextMenu {
            Button(app.t("models.verify")) { app.verifyModel(model.id) }
            if model.hasBackup { Button(app.t("models.rollback")) { app.rollbackModel(model.id) } }
            Button(app.t("models.importLocal")) { app.importModelPanel(for: model.id) }
            Divider()
            Button(app.t("models.remove"), role: .destructive) { app.removeModel(model.id) }
        }
    }
}

private struct AvailableModelRow: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    let model: CatalogModel
    let selected: Bool
    private var _hover = SwiftUI.State<Bool>(initialValue: false)
    private var hover: Bool {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

    private var installing: Bool { app.installingModelID == model.id }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ModelIconTile()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(app.name(for: model)).font(app.font(13.5, .semibold)).foregroundStyle(theme.text).lineLimit(1)
                    if app.settings.uiLanguage == .en, !model.nameNative.isEmpty, model.nameNative != model.nameEn {
                        Text(model.nameNative).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1)
                    }
                    if installing { Pill(text: app.installStage.isEmpty ? app.t("models.installing") : app.installStage, tint: theme.accent) }
                }
                Text(app.modelSubtitle(model, id: model.id)).font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1)
                if installing {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.control).frame(height: 4)
                            Capsule().fill(theme.accent).frame(width: max(4, geo.size.width * CGFloat(app.installFraction)), height: 4)
                        }
                    }
                    .frame(height: 4).frame(maxWidth: 360).padding(.top, 3)
                }
            }
            Spacer(minLength: 8)
            Text(app.num(formatSizeMB(Int64(model.gzBytes))))
                .font(app.font(12)).foregroundStyle(theme.text2).monospacedDigit()
            Button { app.installOrUpdateModel(model.id) } label: { CarbonIcon(name: "arrow.down", size: 12, weight: .semibold) }
                .buttonStyle(CarbonIconButtonStyle(size: 28))
                .disabled(app.installingModelID != nil)
                .help(app.t("models.install"))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(selected ? theme.accentSoft : (hover ? theme.hover.opacity(0.5) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { app.selectedModelID = model.id }
        .contextMenu {
            Button(app.t("models.install")) { app.installOrUpdateModel(model.id) }
            Button(app.t("models.importLocal")) { app.importModelPanel(for: model.id) }
        }
    }
}

private struct HelperRow: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    let icon: String
    let title: String
    let subtitle: String
    let path: URL

    var body: some View {
        let size = (try? FileManager.default.attributesOfItem(atPath: path.path)[.size] as? NSNumber)?.int64Value ?? 0
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.control).frame(width: 34, height: 34)
                CarbonIcon(name: icon, size: 14).foregroundStyle(theme.text2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(app.font(13, .semibold)).foregroundStyle(theme.text)
                Text(subtitle).font(app.font(12)).foregroundStyle(theme.text2)
            }
            Spacer()
            if size > 0 {
                Pill(text: app.t("models.active"), tint: theme.green)
            }
            Text(size > 0 ? app.num(formatSizeMB(size)) : app.tOr("models.missing", "Missing", "موجود نیست"))
                .font(app.font(12)).foregroundStyle(size > 0 ? theme.text2 : theme.amber).monospacedDigit()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

// MARK: - Inspector

private struct ModelInspectorView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    private var installed: InstalledModel? { app.selectedModelID.flatMap { app.installedModel($0) } }
    private var catalog: CatalogModel? { app.selectedModelID.flatMap { Catalog.shared.model($0) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let c = catalog {
                    header(c)
                    if let m = installed { installedDetails(m, c) } else { availableDetails(c) }
                    sourceBlock
                } else {
                    VStack(spacing: 10) {
                        CarbonIcon(name: "shippingbox", size: 24).foregroundStyle(theme.text3)
                        Text(app.t("models.inspectorEmpty")).font(app.font(12.5)).foregroundStyle(theme.text2).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.top, 80)
                }
            }
            .padding(16)
        }
        .background(theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(theme.hairline).frame(width: 1) }
    }

    private func header(_ c: CatalogModel) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.accentSoft).frame(width: 46, height: 46)
                CarbonIcon(name: "globe", size: 20).foregroundStyle(theme.accentText)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name(for: c)).font(app.font(16, .semibold)).foregroundStyle(theme.text).lineLimit(1)
                Text(c.nameNative).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1)
                Text(app.modelSubtitle(c, id: c.id)).font(app.font(11.5)).foregroundStyle(theme.text3).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private func installedDetails(_ m: InstalledModel, _ c: CatalogModel) -> some View {
        let update = app.updateStatus(for: m)
        let isActive = app.engineLoaded.contains(m.id) || app.settings.lastModel == m.id
        return VStack(alignment: .leading, spacing: 12) {
            FlowLayout(spacing: 6) {
                Pill(text: app.modelVersionLabel(c.id), tint: theme.text2)
                ForEach(c.langs.prefix(3), id: \.code) { l in Pill(text: l.code, tint: theme.text2) }
                if isActive { Pill(text: app.t("models.active"), tint: theme.green) }
                Pill(text: app.t("models.licence"), tint: theme.text2)
            }
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    InfoRow(label: app.t("models.version"), value: app.modelVersionLabel(c.id))
                    RowDivider()
                    InfoRow(label: app.t("models.size"), value: app.num(formatSizeMB(m.fileBytes > 0 ? m.fileBytes : Int64(m.meta.rawBytes))))
                    RowDivider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SHA-256").font(app.font(11)).foregroundStyle(theme.text3)
                        Text(m.meta.sha256).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 7)
                    RowDivider()
                    InfoRow(label: app.t("models.revision"), value: app.num(shortRevision(m.meta.upstreamRevision ?? c.upstreamGzSha256 ?? AppInfo.hfRevision)))
                    RowDivider()
                    InfoRow(label: app.t("models.source"), value: modelSourceLabel(m.meta.source))
                    RowDivider()
                    InfoRow(label: app.t("models.lastChecked"), value: app.updateCache.map { Format.dateShort($0.checkedAt, app.settings.uiLanguage) } ?? app.t("models.never"))
                    RowDivider()
                    InfoRow(label: app.t("common.status"), value: statusText(update, m))
                }
            }
            if update.state == .updateAvailable {
                Text(app.t("models.checksumNote")).font(app.font(11.5)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button {
                    app.verifyModel(m.id)
                } label: {
                    HStack(spacing: 6) {
                        if app.verifyingIDs.contains(m.id) { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 11, height: 11) }
                        else { CarbonIcon(name: "checkmark.shield", size: 12) }
                        Text(app.verifyingIDs.contains(m.id) ? app.t("models.verifying") : app.t("models.verify"))
                    }
                }
                .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
                .disabled(app.verifyingIDs.contains(m.id))

                Button { app.removeModel(m.id) } label: {
                    HStack(spacing: 6) { CarbonIcon(name: "trash", size: 12); Text(app.t("models.remove")) }
                }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                .foregroundStyle(theme.red)
            }
            if update.state == .updateAvailable {
                Button(app.t("models.update")) { app.installOrUpdateModel(m.id) }
                    .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true, fullWidth: true))
                    .disabled(app.installingModelID != nil)
            }
            if m.hasBackup {
                Button(app.t("models.rollback")) { app.rollbackModel(m.id) }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true, fullWidth: true))
                Text(app.t("models.rollbackNote")).font(app.font(11)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
            }
            Button { app.importModelPanel(for: m.id) } label: {
                HStack(spacing: 6) { CarbonIcon(name: "folder", size: 12); Text(app.t("models.importLocal")) }
            }
            .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true, fullWidth: true))
            .disabled(app.installingModelID != nil)
        }
    }

    private func availableDetails(_ c: CatalogModel) -> some View {
        let installing = app.installingModelID == c.id
        return VStack(alignment: .leading, spacing: 12) {
            FlowLayout(spacing: 6) {
                Pill(text: app.modelVersionLabel(c.id), tint: theme.text2)
                ForEach(c.langs.prefix(4), id: \.code) { l in Pill(text: l.code, tint: theme.text2) }
                Pill(text: app.t("models.licence"), tint: theme.text2)
                Pill(text: app.t("models.compat"), tint: theme.green)
            }
            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    InfoRow(label: app.t("models.size"), value: app.num(formatSizeMB(Int64(c.gzBytes))))
                    RowDivider()
                    InfoRow(label: app.t("models.version"), value: app.modelVersionLabel(c.id))
                    RowDivider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SHA-256").font(app.font(11)).foregroundStyle(theme.text3)
                        Text(c.upstreamGzSha256 ?? c.sha256).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 7)
                    RowDivider()
                    InfoRow(label: app.t("models.pinned"), value: String(AppInfo.hfRevision.prefix(7)))
                }
            }
            if installing {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(app.installStage).font(app.font(12, .medium)).foregroundStyle(theme.text)
                        Spacer()
                        Text(app.num("\(Int(app.installFraction * 100))%")).font(app.font(12)).foregroundStyle(theme.text2)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.control).frame(height: 5)
                            Capsule().fill(theme.accent).frame(width: max(5, geo.size.width * CGFloat(app.installFraction)), height: 5)
                        }
                    }.frame(height: 5)
                }
            } else {
                FlowLayout(spacing: 8) {
                    Button { app.installOrUpdateModel(c.id) } label: {
                        HStack(spacing: 6) { CarbonIcon(name: "arrow.down", size: 12, weight: .semibold); Text(app.t("models.install")) }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
                    Button { app.importModelPanel(for: c.id) } label: {
                        HStack(spacing: 6) { CarbonIcon(name: "folder", size: 12); Text(app.t("models.importLocal")) }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                }
            }
            Text(app.t("models.installNote")).font(app.font(11.5)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sourceBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(app.t("models.official").uppercased()).font(app.font(11, .semibold)).tracking(app.settings.uiLanguage == .fa ? 0 : 0.4).foregroundStyle(theme.text3)
            Button {
                if let url = URL(string: "https://huggingface.co/\(AppInfo.hfRepo)") { NSWorkspace.shared.open(url) }
            } label: {
                HStack(spacing: 7) {
                    CarbonIcon(name: "link", size: 12).foregroundStyle(theme.text2)
                    Text("huggingface.co/\(AppInfo.hfRepo)").font(.system(size: 12)).foregroundStyle(theme.text).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    CarbonIcon(name: "arrow.up.right.square", size: 12).foregroundStyle(theme.text3)
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.hairline, lineWidth: 1))
            }.buttonStyle(.plain)
            HStack(spacing: 6) {
                CarbonIcon(name: "hand.raised", size: 11).foregroundStyle(theme.text3)
                Text(app.t("models.manual")).font(app.font(11)).foregroundStyle(theme.text3)
            }
            Text(app.t("models.checkNote")).font(app.font(11)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
            Text(app.t("models.checksumNote")).font(app.font(11)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }

    private func shortRevision(_ s: String) -> String {
        if s.count >= 7, s.allSatisfy({ $0.isHexDigit }) { return String(s.prefix(7)) }
        return s
    }
    private func statusText(_ u: ModelUpdateStatus, _ m: InstalledModel) -> String {
        switch u.state {
        case .upToDate: return app.t("models.upToDate")
        case .updateAvailable: return app.t("models.updateAvailable")
        case .requiresAppUpdate: return app.tOr("models.requiresAppUpdate", "Requires a newer app version", "نیازمند نسخه جدیدتر برنامه")
        case .local: return app.tOr("models.localBuild", "Local build", "ساخت محلی")
        }
    }
    private func modelSourceLabel(_ s: ModelSourceKind) -> String {
        switch s {
        case .bundled: return app.t("models.bundled")
        case .downloaded: return app.t("models.officialHost")
        case .imported: return app.t("models.importLocal").replacingOccurrences(of: "…", with: "")
        }
    }
}

extension AppState {
    var installCount: Int { installedModels.count }
    func modelVersionLabel(_ id: String) -> String {
        if ["fa", "en-ru-uk", "en-fa"].contains(id) { return "v2" }
        if let note = Catalog.shared.model(id)?.note, note.lowercased().contains("v2") { return "v2" }
        return "v1"
    }
    func modelSubtitle(_ c: CatalogModel?, id: String) -> String {
        guard let c = c else { return id }
        var parts: [String] = []
        if settings.uiLanguage == .fa, !c.nameNative.isEmpty, c.nameNative != c.nameEn { parts.append(c.nameEn) }
        let langs = c.langs.map { $0.code }.prefix(4).joined(separator: " · ")
        if let note = c.note, !note.isEmpty {
            let first = note.components(separatedBy: CharacterSet(charactersIn: ".:")).first ?? note
            parts.append("\(langs) · \(modelVersionLabel(id)) · \(first)")
        } else {
            parts.append("\(langs) · \(modelVersionLabel(id))")
        }
        return parts.joined(separator: " · ")
    }
}
