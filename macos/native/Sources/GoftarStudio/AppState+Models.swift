// Model maintenance is explicit. Never unload a working model during capture or inference.
import Foundation
import GoftarKit

enum ModelDecision {
    case rollback(String), remove(String)

    var pack: String {
        switch self {
        case .rollback(let id), .remove(let id): return id
        }
    }

    var removing: Bool {
        if case .remove = self { return true }
        return false
    }
}

extension AppState {
    var modelsInTransition: Bool { modelsProvisioning || installingModelID != nil || reloadingModels }

    var canChangeModels: Bool {
        !modelsInTransition && recoveryWork == nil && verifyingIDs.isEmpty && !checkingUpdates &&
            !liveStatus.isActive && !queueProcessing && activeJobCount == 0
    }

    func refreshModels() {
        installedModels = store.installedModels()
        updateCache = store.loadUpdateCache()
        if let sel = selectedModelID, Catalog.shared.model(sel) == nil { selectedModelID = nil }
        if let id = offlineModelID, installedModel(id) != nil { offlineModelID = nil }
        storageModelsBytes = AppPaths.directorySize(AppPaths.modelsDir)
        if !liveStatus.isActive && !queueProcessing { engineLoaded = engine.loadedModelIDs() }
    }

    func refreshStorageStats() {
        storageModelsBytes = AppPaths.directorySize(AppPaths.modelsDir)
        // Project data lives in goftar.sqlite (WAL), media in media/; report both under Projects.
        storageProjectsBytes = AppPaths.directorySize(AppPaths.mediaDir) + AppPaths.directorySize(AppPaths.projectsDir) + ((try? FileManager.default.attributesOfItem(atPath: AppPaths.databaseURL.path)[.size] as? NSNumber)?.int64Value ?? 0) + ((try? FileManager.default.attributesOfItem(atPath: AppPaths.databaseURL.path + "-wal")[.size] as? NSNumber)?.int64Value ?? 0)
    }

    func installedModel(_ id: String) -> InstalledModel? { installedModels.first { $0.id == id } }
    func catalogModel(_ id: String) -> CatalogModel? { Catalog.shared.model(id) }
    func updateStatus(for installed: InstalledModel) -> ModelUpdateStatus { store.updateStatus(for: installed, cache: updateCache) }

    var availableModels: [CatalogModel] {
        let q = modelSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let installed = Set(installedModels.map { $0.id })
        return Catalog.shared.models.filter { m in
            guard !installed.contains(m.id) else { return false }
            guard !q.isEmpty else { return true }
            if name(for: m).lowercased().contains(q) || m.id.lowercased().contains(q) || m.nameEn.lowercased().contains(q) || m.nameNative.lowercased().contains(q) { return true }
            return m.langs.contains { $0.en.lowercased().contains(q) || $0.code.lowercased().contains(q) || $0.native.contains(q) }
        }
    }

    var filteredInstalled: [InstalledModel] {
        let q = modelSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return installedModels }
        return installedModels.filter { m in
            guard let c = m.model else { return m.id.contains(q) }
            return name(for: c).lowercased().contains(q) || m.id.lowercased().contains(q) || c.nameEn.lowercased().contains(q) || c.nameNative.lowercased().contains(q) || c.langs.contains { $0.en.lowercased().contains(q) || $0.code.contains(q) || $0.native.lowercased().contains(q) }
        }
    }

    func modelDisplayName(_ id: String) -> String {
        guard let c = Catalog.shared.model(id) else { return id }
        return name(for: c)
    }

    // Some upstream nameNative fields describe only the first language.
    // Preserve each pack's full identity, also when the interface is Persian.
    private static let packNames: [String: String] = {
        let locale = Locale(identifier: "fa_IR")
        return Dictionary(uniqueKeysWithValues: Catalog.shared.models.map { pack -> (String, String) in
            var codes = Set<String>()
            let names = pack.langs.compactMap { lang -> String? in
                let base = String(lang.code.prefix { $0 != "-" && $0 != "_" })
                guard codes.insert(base).inserted else { return nil }
                return locale.localizedString(forLanguageCode: base) ?? lang.native
            }
            return (pack.id, names.isEmpty ? pack.nameEn : names.joined(separator: "، "))
        })
    }()

    func name(for model: CatalogModel) -> String {
        guard isRTL else { return model.nameEn }
        if model.id == "ar" { return t("models.arabic") }
        return Self.packNames[model.id] ?? model.nameEn
    }

    private func stageLabel(_ stage: InstallStage) -> String {
        switch stage {
        case .downloading: return t("models.downloading")
        case .verifying: return t("models.verifying")
        case .decompressing, .validating, .activating: return t("models.installing")
        case .done: return tOr("models.installedDoneShort", "Installed", "نصب شد")
        }
    }

    private func progressReporter(_ id: String) -> ClosureProgress {
        ClosureProgress { [weak self] stage, fraction, _ in
            Task { @MainActor [weak self] in
                guard let self, self.installingModelID == id else { return }
                self.installStage = self.stageLabel(stage)
                self.installFraction = max(0, min(1, fraction))
            }
        }
    }

    func handleModelFailure(_ error: Error, for id: String? = nil) {
        if let id, installedModel(id) == nil, catalogModel(id) != nil,
           let urlError = error as? URLError,
           [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(urlError.code) {
            offlineModelID = id
            selectedModelID = id
            return
        }
        errorMessage = error.localizedDescription
    }

    func checkModelUpdates() {
        guard !checkingUpdates, installingModelID == nil, !modelsProvisioning else { return }
        checkingUpdates = true
        Task {
            defer { checkingUpdates = false }
            do {
                updateCache = try await store.checkForUpdates()
                offlineModelID = nil
                let statuses = installedModels.map { updateStatus(for: $0).state }
                if !statuses.isEmpty && statuses.allSatisfy({ $0 == .upToDate }) { showToast(t("models.allCurrent")) }
                else if statuses.contains(.updateAvailable) { showToast(t("models.updateAvailable")) }
                else { showToast(t("models.checked")) }
            } catch { handleModelFailure(error) }
        }
    }

    /// The same exclusion applies to the buttons, context menu and keyboard commands.
    private func changePack(_ id: String, stage: String, perform: @escaping @MainActor () async throws -> String) {
        guard canChangeModels else { return }
        guard catalogModel(id) != nil else { errorMessage = t("models.unknownPack"); return }
        selectedModelID = id
        offlineModelID = nil
        installingModelID = id
        installStage = stage
        installFraction = 0
        Task {
            defer {
                installingModelID = nil
                installStage = ""
                installFraction = 0
            }
            do {
                let message = try await perform()
                await engine.unloadModel(id)
                verifications[id] = nil
                refreshModels()
                showToast(message)
            } catch {
                refreshModels()
                handleModelFailure(error, for: id)
            }
        }
    }

    func installOrUpdateModel(_ id: String) {
        changePack(id, stage: t("models.checking")) { [self] in
            let cache: UpdateCache
            if let existing = updateCache, existing.packs[id] != nil {
                cache = existing
            } else {
                cache = try await store.checkForUpdates()
                updateCache = cache
            }
            _ = try await store.downloadUpdate(id: id, cache: cache, progress: progressReporter(id))
            return t("models.installedToast", ["name": modelDisplayName(id)])
        }
    }

    func importModelFile(_ id: String, url: URL) {
        changePack(id, stage: t("models.importing")) { [self] in
            let progress = progressReporter(id)
            let meta = try await Task.detached(priority: .userInitiated) { [store] in
                try store.importLocal(id: id, fileURL: url, progress: progress)
            }.value
            return meta.catalogVerified ? t("models.imported") : t("models.customInstalled")
        }
    }

    func verifyModel(_ id: String, select: Bool = true) {
        guard !modelsInTransition, !verifyingIDs.contains(id), !liveStatus.isActive, activeJobCount == 0 else { return }
        if select { selectedModelID = id }
        verifyingIDs.insert(id)
        verifications[id] = nil
        Task {
            defer { verifyingIDs.remove(id) }
            do {
                let v = try await Task.detached(priority: .userInitiated) { [store] in try store.verify(id) }.value
                verifications[id] = v
                if v.ok { showToast(t("models.verified")) }
                else { errorMessage = t("models.verifyFailed") + "\n" + v.detail + "\n" + v.actual }
            } catch { handleModelFailure(error) }
        }
    }

    func confirmModelDecision(_ decision: ModelDecision) {
        let id = decision.pack
        if decision.removing {
            changePack(id, stage: t("models.removing")) { [self] in
                try await Task.detached(priority: .userInitiated) { [store] in try store.remove(id) }.value
                return t("models.removedToast", ["name": modelDisplayName(id)])
            }
        } else {
            changePack(id, stage: t("models.restoring")) { [self] in
                _ = try await Task.detached(priority: .userInitiated) { [store] in try store.rollback(id) }.value
                return t("models.rollbackDone")
            }
        }
    }

    func clearCaches() {
        guard canChangeModels else { return }
        do {
            // Keep emergency recovery files and model backups. Only clear disposable partial downloads.
            let fm = FileManager.default
            for file in try fm.contentsOfDirectory(at: AppPaths.stagingDir, includingPropertiesForKeys: [.isRegularFileKey])
            where file.pathExtension == "part" || file.lastPathComponent.hasSuffix(".tzf.gz") {
                if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { try fm.removeItem(at: file) }
            }
            refreshStorageStats()
            showToast(t("settings.cacheCleared"))
        } catch { errorMessage = error.localizedDescription }
    }
}
