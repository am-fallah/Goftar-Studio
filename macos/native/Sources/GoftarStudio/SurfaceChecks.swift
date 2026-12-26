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

    func surfaces() async throws {
        try await emptyWorkspaces()
        try await mediaAndLibrary()
    }
}
#endif
