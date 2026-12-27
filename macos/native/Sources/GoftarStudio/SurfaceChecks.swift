#if GOFTAR_REVIEW
// All filesystem mutations below run in the fresh fixture library enforced by PhaseFourChecks.
import AppKit
import GoftarKit

extension PhaseFourChecks {
    func models() async throws {
        app.go(.models)
        try check(app.selectedModelID == nil && app.updateCache == nil, "No automatic update or implied model selection")
        try check(app.availableModels.count + app.installedModels.count == 38, "Full local catalogue")
        try await snap("models-packs-light-en")
        await appearance(.dark, .fa)
        try await snap("models-packs-dark-fa")
        await size(1000, 660, sidebar: 320)
        try await snap("models-packs-min-dark-fa")
        app.modelSearch = "فارسی"
        try check(app.filteredInstalled.contains { $0.id == "fa" }, "Native-language pack search")
        app.modelSearch = "روسی"
        try check(app.filteredInstalled.contains { $0.id == "en-ru-uk" }, "Persian names find multilingual packs")
        app.modelSearch = ""
        app.selectedModelID = "ar"
        try await snap("models-available-min-dark-fa")
        // Inject just the URL loading system's offline error. Never contact an upstream server.
        app.handleModelFailure(URLError(.notConnectedToInternet), for: "ar")
        try check(app.offlineModelID == "ar" && app.errorMessage == nil, "Missing pack has offline recovery")
        try await snap("models-offline-min-dark-fa")
        await size()
        try await snap("models-offline-dark-fa")
        await appearance(.light, .en)
        try await snap("models-offline-light-en")
        app.offlineModelID = nil
        app.selectedModelID = "fa"
        try await snap("models-installed-light-en")
        app.verifyAllInstalled()
        try await wait("Both installed files verify locally") {
            self.app.verifyingIDs.isEmpty && self.app.verifications.values.filter(\.ok).count == 2
        }
        try await snap("models-verified-light-en")
        await size(1000, 660, sidebar: 320)
        await appearance(.dark, .fa)
        try await snap("models-verified-min-dark-fa")
        app.importModelFile("fa", url: AppPaths.modelPath("fa"))
        try await wait("Local import creates a backup and clears stale verification") {
            self.app.installingModelID == nil && self.app.installedModel("fa")?.hasBackup == true && self.app.verifications["fa"] == nil
        }
        await size()
        try await snap("models-rollback-dark-fa")
        app.confirmModelDecision(.rollback("fa"))
        try await wait("Rollback consumes the backup and restores the bundled identity") {
            self.app.installingModelID == nil && self.app.installedModel("fa")?.hasBackup == false &&
                self.app.installedModel("fa")?.meta.source == .bundled
        }
        try check(try app.store.verify("fa").ok, "Restored Persian pack is intact")
        try check(app.updateCache == nil, "No update cache on disk after offline maintenance")
        app.selectedModelID = "ar"
        await appearance(.light, .en)
        try await snap("models-available-light-en")
        // Layout preview only. No simulated checksums, installations or network results.
        app.installingModelID = "ar"
        app.installFraction = 0.34
        app.installStage = app.t("models.downloading")
        try await snap("models-progress-layout-light-en")
        app.installingModelID = nil
        app.installFraction = 0
        app.installStage = ""
        app.selectedModelID = nil
    }

    func settings() async throws {
        app.go(.settings)
        let defaults = app.settings
        app.applySettings {
            $0.recordingLanguage = "en"
            $0.recordingQuality = .fast
            $0.defaultQuality = .accurate
            $0.defaultExportFormat = .vtt
            $0.startScreen = "library"
        }
        try check(app.liveLanguageOption == "en" && app.liveQuality == .fast && app.mediaQuality == .accurate &&
                  app.exportFormat == .vtt, "Recording, file and export defaults update independently")
        let data = try Data(contentsOf: AppPaths.settingsFile)
        let saved = try JSONDecoder().decode(AppSettings.self, from: data)
        try check(saved == app.settings, "Settings round trip preserves workspace and quality choices")
        var earlier = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        for key in ["recordingLanguage", "recordingQuality", "startScreen"] { earlier[key] = nil }
        let older = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: earlier))
        try check(older.recordingQuality == nil && older.defaultQuality == .accurate, "Earlier preferences still decode")
        app.applySettings { $0 = defaults }
        for (scheme, language) in [(ThemeMode.light, UILanguage.en), (.dark, .fa)] {
            await appearance(scheme, language)
            if language == .fa { await size(1000, 660, sidebar: 320) } else { await size() }
            for section in SettingsSection.allCases {
                app.settingsSection = section
                let prefix = language == .fa ? "min-" : ""
                try await snap("settings-\(section.rawValue)-\(prefix)\(scheme.rawValue)-\(language.rawValue)")
            }
        }
        await size()
        app.settingsSection = .appearance
        try await snap("settings-appearance-dark-fa")
        app.settingsSection = .editor
        app.applySettings { $0.editorFontSize = 21 }
        try await snap("settings-editor-dark-fa")
        await appearance(.dark, .en)
        app.settingsSection = .privacy
        try await snap("settings-privacy-dark-en")
        await size(1000, 660, sidebar: 320)
        try await snap("settings-privacy-min-dark-en")
        await size(1000, 660, collapsed: true)
        app.settingsSection = .appearance
        try await snap("settings-appearance-min-dark-en-collapsed")
        await appearance(.system, .en)
        try await snap("settings-appearance-min-system-en-collapsed")
        app.applySettings { $0 = defaults }
        await size()
        await app.refreshDiagnostics()
        try check(!app.diagnosticReport.contains(AppPaths.supportDir.path), "Diagnostic text omits data paths")

        app.applySettings { $0.autosave = false }
        app.newEmptyTranscript()
        guard let draft = app.selectedProject else { throw EngineError("Missing new draft") }
        app.updateSelectedProject { $0.name = "Manual edit" }
        await SnapshotRunner.sleep(430)
        app.refreshProjects()
        _ = app.copySelectedExport()
        let persisted = try app.projectStore.load(draft.id)
        try check(app.selectedProject?.name == "Manual edit" && persisted?.name == draft.name && app.saveState == .dirty,
                  "Manual edits survive refresh and copy without an implicit write")
        try check(try app.flushSave() && app.projectStore.load(draft.id)?.name == "Manual edit",
                  "Manual Save writes current content")
        app.updateSelectedProject(debounce: false) { $0.name = "Protected edit" }
        try testTrigger(true)
        app.go(.library)
        try check(app.screen == .studio && app.selectedProject?.name == "Protected edit" && app.saveState == .error,
                  "A failed save blocks navigation and keeps the edit visible")
        app.errorMessage = nil
        try testTrigger(false)
        app.go(.library)
        try check(try app.projectStore.load(draft.id)?.name == "Protected edit" && app.screen == .library,
                  "Retry saves before leaving the editor")
        app.openProject(draft.id)
        app.updateSelectedProject { $0.name = "Autosaved edit" }
        app.applySettings { $0.autosave = true }
        try await wait("Enabling autosave flushes pending edits") { app.saveState == .saved }
        try check(try app.projectStore.load(draft.id)?.name == "Autosaved edit", "Autosave round trip")
    }

    func surfaces() async throws {
        try await emptyWorkspaces()
        try await mediaAndLibrary()
    }
}
#endif
