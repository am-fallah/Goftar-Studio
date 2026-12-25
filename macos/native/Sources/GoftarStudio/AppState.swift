// Application state: navigation, settings, projects, media queue, live recording and model management.
import SwiftUI
import AppKit
import AVFoundation
import GoftarKit
import UniformTypeIdentifiers

enum Screen: String, CaseIterable, Identifiable {
    case live, media, studio, library, models, settings
    var id: String { rawValue }
    var navKey: String { "nav.\(rawValue)" }
    var icon: String {
        switch self {
        case .live: return "mic"
        case .media: return "film"
        case .studio: return "waveform"
        case .library: return "square.stack"
        case .models: return "shippingbox"
        case .settings: return "gearshape"
        }
    }
    var sectionKey: String {
        switch self {
        case .live, .media: return "nav.create"
        case .studio, .library: return "nav.organize"
        case .models, .settings: return "nav.manage"
        }
    }
}

enum LiveStatus: String {
    case ready, starting, listening, paused, processing, completed, denied, nosignal, error
    var isActive: Bool { self == .starting || self == .listening || self == .paused || self == .processing }
    var key: String {
        switch self {
        case .ready: return "live.ready"; case .starting: return "live.ready"; case .listening: return "live.listening"
        case .paused: return "live.paused"; case .processing: return "live.processing"; case .completed: return "live.completed"
        case .denied: return "live.denied"; case .nosignal: return "live.nosignal"; case .error: return "live.error"
        }
    }
}

enum JobStatus: String {
    case queued, decoding, detecting, transcribing, done, failed, cancelled
    var key: String { "media.\(rawValue)" }
    var isActive: Bool { self == .decoding || self == .detecting || self == .transcribing }
}

struct MediaJob: Identifiable {
    var id = UUID()
    var name: String
    var url: URL
    var kind: ProjectKind
    var container: String
    var size: Int64 = 0
    var duration: Double? = nil
    var status: JobStatus = .queued
    var progress: Double = 0
    var rtf: Double = 0
    var eta: Double = 0
    var detail: String = ""
    var error: String? = nil
    var projectID: String? = nil
    var words: Int = 0
    var streams: [AudioStreamInfo] = []
    var selectedStreamID: Int? = nil
    var modelId: String = ""
    var language: String? = nil
    var usedFFmpeg: Bool = false
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

@MainActor
final class AppState: ObservableObject {
    // MARK: Published state
    @Published var settings: AppSettings
    @Published var screen: Screen = .live
    @Published var sidebarCollapsed: Bool = false
    @Published var toast: ToastMessage?
    @Published var errorMessage: String?

    @Published var projects: [Project] = []
    @Published var selectedProjectID: String?
    @Published var saveState: String = "saved"
    @Published var exportFormat: ExportFormat = .srt
    @Published var exportTimestamps = false
    @Published var exportSpeakers = false
    @Published var exportOriginal = false
    @Published var exportWords = false
    @Published var exportNormalizePersian = false
    @Published var exportPersianDigits = false
    @Published var studioTab: StudioTab = .transcript
    @Published var findOpen = false
    @Published var findText = ""
    @Published var replaceText = ""

    @Published var jobs: [MediaJob] = []
    @Published var queueProcessing = false

    @Published var liveStatus: LiveStatus = .ready
    @Published var liveCommitted: [AsrWord] = []
    @Published var livePartial: [AsrWord] = []
    @Published var liveElapsed: Double = 0
    @Published var liveLevel: Float = 0
    @Published var liveError: String? = nil
    @Published var liveLanguageOption: String = "fa"
    @Published var liveQuality: QualityMode = .balanced
    @Published var liveSavedProjectID: String? = nil
    @Published var liveDetectedLanguage: String? = nil
    @Published var livePeakCount: Int = 0

    @Published var installedModels: [InstalledModel] = []
    @Published var updateCache: UpdateCache? = nil
    @Published var selectedModelID: String? = "fa"
    @Published var modelSearch = ""
    @Published var checkingUpdates = false
    @Published var installingModelID: String?
    @Published var installStage = ""
    @Published var installFraction: Double = 0
    @Published var verifyingIDs: Set<String> = []
    @Published var verifications: [String: ModelStore.Verification] = [:]
    @Published var storageModelsBytes: Int64 = 0
    @Published var storageProjectsBytes: Int64 = 0
    @Published var modelsProvisioning = true
    @Published var diagnosticReport = ""
    @Published var engineLoaded: [String] = []

    @Published var settingsSection: SettingsSection = .general
    @Published var showAbout = false
    @Published var showLicences = false
    @Published var focusMode = false
    @Published var libraryLayout: LibraryLayout = .list
    @Published var libraryQuery = ""
    @Published var libraryFilter: LibraryFilter = .all
    @Published var librarySort: LibrarySort = .recent
    @Published var libraryDeleteTarget: String? = nil
    @Published var exportSheet = false
    @Published var importPanelRequested = false
    @Published var modelImportRequested = false
    @Published var selectedSegmentID: String? = nil
    @Published var transcriptView: TranscriptViewMode = .edited

    let engine = AsrEngine.shared
    let store = ModelStore.shared
    let projectStore = ProjectStore.shared
    let capture = MicrophoneCapture()
    private var uiState: PersistedUIState
    private var lastScreenForUI: Screen

    // Live internals
    private var liveRecordedPCM: [Float] = []
    private var livePreBuffer: [Float] = []
    private var pendingLiveChunks: [[Float]] = []
    private var liveSessionReady = false
    private var liveSessionModel = "fa"
    private var liveSessionLanguage = "fa"
    private var livePushTask: Task<Void, Never>?
    private var autoDetectTask: Task<Void, Never>?
    private var livePendingProject: Project?
    private var liveStopping = false

    // Queue internals
    private var processingTask: Task<Void, Never>?
    private var decodeToken: CancelToken?
    private var saveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    // MARK: Init

    init() {
        FontRegistrar.register()
        let loaded = SettingsStore.shared.current
        settings = loaded
        L10n.shared.setLanguage(loaded.uiLanguage)
        uiState = UIStateStore.load()
        sidebarCollapsed = uiState.sidebarCollapsed
        exportFormat = loaded.defaultExportFormat
        exportTimestamps = loaded.exportTimestamps
        exportSpeakers = loaded.exportSpeakers
        exportOriginal = loaded.exportOriginal
        exportWords = loaded.exportWords
        exportNormalizePersian = loaded.normalizePersianDisplay
        exportPersianDigits = loaded.persianDigits
        let startPref = UserDefaults.standard.string(forKey: "goftar.startScreen")
        lastScreenForUI = Screen(rawValue: startPref ?? uiState.lastScreen) ?? .live
        if lastScreenForUI == .studio { lastScreenForUI = .library }
        if lastScreenForUI == .settings { lastScreenForUI = .live }
        screen = lastScreenForUI
        selectedProjectID = uiState.selectedProjectId
        liveQuality = loaded.defaultQuality
        liveLanguageOption = loaded.lastModel == "fa" ? "fa" : (loaded.preferredLanguages.first ?? "fa")
        if liveLanguageOption != "fa" && liveLanguageOption != "en" { liveLanguageOption = "fa" }
        applyAppearance()
        refreshProjects()
        refreshModels()
        if selectedProjectID == nil { selectedProjectID = projects.first?.id }
        if screen == .studio && selectedProjectID == nil { screen = .live }
        Task { [weak self] in
            guard let self = self else { return }
            try? AppPaths.ensure()
            do { _ = try self.store.provisionBundledIfNeeded() } catch { self.errorMessage = error.localizedDescription }
            self.modelsProvisioning = false
            self.refreshModels()
            self.engineLoaded = self.engine.loadedModelIDs()
        }
        Task { await refreshDiagnostics() }
    }

    // MARK: Localisation & appearance helpers

    func t(_ key: String, _ args: [String: String] = [:]) -> String {
        L10n.shared.format(key, args, settings.uiLanguage)
    }
    func t(_ key: String) -> String { L10n.shared.string(key, settings.uiLanguage) }
    var isRTL: Bool { settings.uiLanguage.isRTL }
    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { AppFont.font(for: settings.uiLanguage, size: size, weight: weight) }
    func num(_ value: Int) -> String { num(String(value)) }
    func num(_ text: String) -> String { settings.persianDigits ? persianDigits(text) : text }
    func qualityName(_ q: QualityMode) -> String { t("quality.\(q.rawValue)") }
    func kindName(_ k: ProjectKind) -> String { t("common.\(k.rawValue)") }

    func applyAppearance() {
        switch settings.theme {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func binding<T>(_ kp: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: kp] }, set: { v in self.applySettings { $0[keyPath: kp] = v } })
    }

    func applySettings(_ mutate: (inout AppSettings) -> Void) {
        var s = settings
        mutate(&s)
        settings = s
        SettingsStore.shared.replace(s)
        L10n.shared.setLanguage(s.uiLanguage)
        applyAppearance()
    }

    func showToast(_ text: String) {
        toast = ToastMessage(text: text)
        toastTask?.cancel()
        let id = toast?.id
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled, self?.toast?.id == id { self?.toast = nil }
        }
    }

    func go(_ target: Screen) {
        screen = target
        lastScreenForUI = target
        uiState.lastScreen = target.rawValue
        uiState.sidebarCollapsed = sidebarCollapsed
        uiState.selectedProjectId = selectedProjectID
        UIStateStore.save(uiState)
        if target == .library { refreshProjects() }
        if target == .models { refreshModels(); Task { await refreshDiagnostics() } }
        if target == .settings { refreshStorageStats(); Task { await refreshDiagnostics() } }
    }

    func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.18)) { sidebarCollapsed.toggle() }
        uiState.sidebarCollapsed = sidebarCollapsed
        UIStateStore.save(uiState)
    }

    // MARK: Projects

    var selectedProject: Project? {
        guard let id = selectedProjectID else { return nil }
        return projects.first { $0.id == id }
    }

    func refreshProjects() {
        do { projects = try projectStore.all() } catch { errorMessage = error.localizedDescription }
        if let id = selectedProjectID, !projects.contains(where: { $0.id == id }) { selectedProjectID = nil }
    }

    func openProject(_ id: String) {
        flushSave()
        selectedProjectID = id
        studioTab = .transcript
        findOpen = false
        uiState.selectedProjectId = id
        go(.studio)
    }

    func updateSelectedProject(debounce: Bool = true, _ mutate: (inout Project) -> Void) {
        guard let id = selectedProjectID, let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        var p = projects[idx]
        mutate(&p)
        p.updatedAt = Date()
        if p.snippet.isEmpty { p.snippet = makeSnippet(p.segments) }
        projects[idx] = p
        if debounce { scheduleSave() } else { saveSelectedProject() }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveState = "saving"
        let id = selectedProjectID
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            if self?.selectedProjectID == id { self?.saveSelectedProject() }
        }
    }

    func saveSelectedProject() {
        guard let p = selectedProject else { return }
        do { try projectStore.save(p); saveState = "saved" } catch { errorMessage = error.localizedDescription; saveState = "error" }
    }

    func flushSave() {
        saveTask?.cancel()
        if saveState == "saving" { saveSelectedProject() }
    }

    func duplicateProject(_ id: String) {
        guard let p = try? projectStore.load(id) else { return }
        var copy = p
        copy.id = "prj-" + UUID().uuidString.lowercased()
        copy.name = p.name + t("library.duplicateSuffix")
        copy.createdAt = Date(); copy.updatedAt = Date()
        copy.segments = p.segments.map { var s = $0; s.id = "seg-" + UUID().uuidString.lowercased(); return s }
        if let cues = p.cues { copy.cues = cues.map { var c = $0; c.id = "cue-" + UUID().uuidString.lowercased(); return c } }
        do { try projectStore.save(copy); refreshProjects(); showToast(t("studio.saved")) } catch { errorMessage = error.localizedDescription }
    }

    func deleteProject(_ id: String) {
        if let p = projects.first(where: { $0.id == id }), let media = p.mediaPath, media.hasPrefix(AppPaths.mediaDir.path) {
            try? FileManager.default.removeItem(atPath: media)
        }
        do {
            try projectStore.delete(id)
            if selectedProjectID == id { selectedProjectID = nil }
            refreshProjects()
            showToast(t("library.deleteDone"))
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Studio editing helpers

    func updateSegment(_ segmentID: String, text: String) {
        updateSelectedProject { p in
            guard let i = p.segments.firstIndex(where: { $0.id == segmentID }) else { return }
            var seg = p.segments[i]
            if seg.text == text { return }
            seg = updateSegmentText(seg, newText: text)
            p.segments[i] = seg
            p.snippet = makeSnippet(p.segments)
            if let cues = p.cues { p.cues = cues } // custom cues kept unless reset; text edits don't destroy cue list
        }
    }

    func revertSegment(_ segmentID: String) {
        updateSelectedProject(debounce: false) { p in
            guard let i = p.segments.firstIndex(where: { $0.id == segmentID }) else { return }
            let seg = GoftarKit.revertSegment(p.segments[i])
            p.segments[i] = seg
            p.snippet = makeSnippet(p.segments)
        }
    }

    func toggleSegmentEdited(_ segmentID: String) { /* reserved */ }

    func mergeWithNext(_ segmentID: String) {
        updateSelectedProject(debounce: false) { p in
            guard let i = p.segments.firstIndex(where: { $0.id == segmentID }), i + 1 < p.segments.count else { return }
            let a = p.segments[i], b = p.segments[i + 1]
            let mergedText = (a.text.trimmingCharacters(in: .whitespacesAndNewlines) + " " + b.text.trimmingCharacters(in: .whitespacesAndNewlines)).trimmingCharacters(in: .whitespacesAndNewlines)
            var seg = updateSegmentText(a, newText: mergedText)
            seg.end = max(a.end, b.end)
            seg.words = cleanWords(a.words + b.words)
            if seg.words.isEmpty || seg.edited {
                seg.words = redistributeWords(seg.text, start: seg.start, end: max(seg.end, seg.start + 0.2))
            }
            seg.timing = seg.edited ? "approx" : "exact"
            // Original text stays the original ASR text of the first segment; edited flag reflects divergence.
            if seg.text != a.originalText { seg.edited = true; seg.timing = "approx" }
            p.segments[i] = seg
            p.segments.remove(at: i + 1)
            p.snippet = makeSnippet(p.segments)
        }
    }

    func splitSegment(_ segmentID: String) {
        updateSelectedProject(debounce: false) { p in
            guard let i = p.segments.firstIndex(where: { $0.id == segmentID }) else { return }
            let seg = p.segments[i]
            let words = cleanWords(seg.words)
            guard words.count >= 2 else { return }
            let mid = words.count / 2
            let leftWords = Array(words[0..<mid]), rightWords = Array(words[mid...])
            let leftText = wordsJoined(leftWords), rightText = wordsJoined(rightWords)
            let leftEnd = leftWords.last?.end ?? seg.start
            let rightStart = max(leftEnd, rightWords.first?.start ?? leftEnd)
            var a = seg
            a.words = leftWords; a.text = leftText; a.end = leftEnd; a.edited = leftText != a.originalText; a.timing = a.edited ? "approx" : "exact"
            var b = Segment(start: rightStart, end: max(rightStart, seg.end), text: rightText, words: rightWords, paraBreakBefore: false)
            b.originalText = rightText; b.originalStart = rightStart; b.originalEnd = b.end
            p.segments.insert(b, at: i + 1)
            p.segments[i] = a
            p.snippet = makeSnippet(p.segments)
        }
    }

    func replaceAllInTranscript() {
        let needle = findText
        guard !needle.isEmpty else { return }
        let replacement = replaceText
        updateSelectedProject(debounce: false) { p in
            for i in p.segments.indices where p.segments[i].text.contains(needle) {
                let newText = p.segments[i].text.replacingOccurrences(of: needle, with: replacement)
                p.segments[i] = updateSegmentText(p.segments[i], newText: newText)
            }
            p.snippet = makeSnippet(p.segments)
        }
        showToast(t("studio.replaceDone"))
    }

    // MARK: Subtitle cues

    func autoCues(for p: Project) -> [Cue] {
        Subtitles.buildCues(p.segments, settings: p.cueSettings)
    }

    var currentCues: [Cue] {
        guard let p = selectedProject else { return [] }
        return p.cues ?? Subtitles.buildCues(p.segments, settings: p.cueSettings)
    }

    private func materializeCues(_ p: inout Project) {
        if p.cues == nil { p.cues = Subtitles.buildCues(p.segments, settings: p.cueSettings) }
    }

    func updateCueText(_ cueID: String, text: String) {
        updateSelectedProject { p in
            materializeCues(&p)
            guard let i = p.cues?.firstIndex(where: { $0.id == cueID }) else { return }
            p.cues?[i].text = text
        }
    }
    func updateCueStart(_ cueID: String, value: Double) {
        updateSelectedProject { p in
            materializeCues(&p)
            guard let i = p.cues?.firstIndex(where: { $0.id == cueID }), let c = p.cues?[i] else { return }
            let start = max(0, value); p.cues?[i].start = start; if p.cues![i].end < start + 0.05 { p.cues?[i].end = start + 0.05 }
            _ = c
        }
    }
    func updateCueEnd(_ cueID: String, value: Double) {
        updateSelectedProject { p in
            materializeCues(&p)
            guard let i = p.cues?.firstIndex(where: { $0.id == cueID }), let c = p.cues?[i] else { return }
            p.cues?[i].end = max(c.start + 0.05, value)
        }
    }
    func addCue() {
        updateSelectedProject(debounce: false) { p in
            materializeCues(&p)
            let cues = p.cues ?? []
            let start = cues.last?.end ?? 0
            p.cues?.append(Cue(start: start, end: start + 2, text: ""))
        }
    }
    func deleteCue(_ cueID: String) {
        updateSelectedProject(debounce: false) { p in
            materializeCues(&p)
            p.cues?.removeAll { $0.id == cueID }
        }
    }
    func resetAutoCues() {
        updateSelectedProject(debounce: false) { p in p.cues = nil }
    }

    func exportOptions(format: ExportFormat? = nil) -> ExportOptions {
        var o = ExportOptions()
        o.format = format ?? exportFormat
        o.original = exportOriginal
        o.timestamps = exportTimestamps
        o.speakers = exportSpeakers
        o.includeWords = exportWords
        o.applyOffset = true
        o.normalizePersian = exportNormalizePersian
        o.persianDigits = exportPersianDigits
        return o
    }

    func renderSelectedExport(format: ExportFormat? = nil) -> (text: String, name: String)? {
        guard let p = selectedProject else { return nil }
        let opts = exportOptions(format: format)
        let text = Exporters.render(p, opts)
        let ext = (format ?? exportFormat).rawValue
        let name = Exporters.defaultBaseName(p) + "." + ext
        return (text, name)
    }

    func copySelectedExport() {
        flushSave()
        guard let r = renderSelectedExport() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(r.text, forType: .string)
        showToast(t("studio.copied"))
    }

    func exportSelected(format: ExportFormat? = nil) {
        flushSave()
        guard let r = renderSelectedExport(format: format) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = r.name
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let type = UTType(filenameExtension: (format ?? exportFormat).rawValue) { panel.allowedContentTypes = [type] }
        if panel.runModal() == .OK, let url = panel.url {
            do { try r.text.write(to: url, atomically: true, encoding: .utf8); showToast(t("studio.exportDone", ["name": url.lastPathComponent])) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    // MARK: Live recording

    func resetLiveState() {
        capture.stop()
        livePushTask?.cancel(); livePushTask = nil
        autoDetectTask?.cancel(); autoDetectTask = nil
        liveSessionReady = false
        liveRecordedPCM = []; livePreBuffer = []; pendingLiveChunks = []
        liveCommitted = []; livePartial = []; liveElapsed = 0; liveLevel = 0
        liveError = nil; livePendingProject = nil; liveSavedProjectID = nil; liveDetectedLanguage = nil; liveStopping = false
        liveStatus = .ready
    }

    func liveLanguageChoices() -> [(id: String, label: String, sub: String)] {
        var out: [(String, String, String)] = [("fa", "فارسی", "fa · v2")]
        if installedModels.contains(where: { $0.id == "en-ru-uk" }) { out.append(("en", "English", "en · v2")) }
        out.append(("auto", t("live.auto"), "TinyLID"))
        return out
    }

    func beginNewLiveRecording() {
        guard !liveStatus.isActive else { return }
        Task { await startLive() }
    }

    private func pickModel(forLanguage lang: String) -> String {
        if installedModels.contains(where: { $0.id == "fa" }), Catalog.shared.model("fa")?.langs.contains(where: { $0.code == lang }) == true { return "fa" }
        if let m = installedModels.first(where: { Catalog.shared.model($0.id)?.langs.contains(where: { $0.code == lang }) == true }) { return m.id }
        return installedModels.first?.id ?? "fa"
    }

    private func startLive() async {
        resetLiveState()
        liveStopping = false
        liveStatus = .starting
        liveQuality = settings.defaultQuality
        if liveLanguageOption != "auto" {
            let modelId = pickModel(forLanguage: liveLanguageOption)
            do {
                _ = try await engine.loadModel(modelId)
                let resolved = try await engine.liveStart(modelId: modelId, language: liveLanguageOption, beam: liveQuality.beam, lowCpu: settings.liveLowCpu)
                liveSessionReady = true; liveSessionModel = modelId; liveSessionLanguage = resolved
                engineLoaded = engine.loadedModelIDs()
            } catch {
                liveStatus = .error; liveError = error.localizedDescription; return
            }
        }
        do {
            try await capture.start(
                onChunk: { [weak self] chunk in Task { @MainActor in self?.handleLiveChunk(chunk) } },
                onLevel: { [weak self] level in Task { @MainActor in if self?.liveStatus == .listening { self?.liveLevel = level } } },
                onError: { [weak self] message in Task { @MainActor in self?.handleCaptureFailure(message) } }
            )
            if liveStatus == .starting { liveStatus = .listening }
        } catch AudioError.microphoneDenied {
            await engine.liveCancel(); liveSessionReady = false
            liveStatus = .denied; liveError = AudioError.microphoneDenied.localizedDescription
        } catch {
            await engine.liveCancel(); liveSessionReady = false
            liveStatus = .error; liveError = error.localizedDescription
        }
    }

    private func handleCaptureFailure(_ message: String) {
        guard liveStatus.isActive else { return }
        capture.stop()
        liveStatus = .error; liveError = message
    }

    private func handleLiveChunk(_ chunk: [Float]) {
        guard liveStatus == .listening, !liveStopping else { return }
        liveRecordedPCM.append(contentsOf: chunk)
        liveElapsed = Double(liveRecordedPCM.count) / 16_000.0
        if liveSessionReady {
            pendingLiveChunks.append(chunk)
            drainLive()
        } else {
            livePreBuffer.append(contentsOf: chunk)
            if autoDetectTask == nil, livePreBuffer.count >= 48_000 { startAutoDetect() }
        }
    }

    private func startAutoDetect() {
        let sample = Array(livePreBuffer.prefix(480_000))
        let candidateModel = installedModels.first(where: { $0.id == settings.lastModel })?.id ?? installedModels.first?.id ?? "fa"
        let candidates = languageCandidates(for: candidateModel)
        autoDetectTask = Task { [weak self] in
            guard let self = self else { return }
            var detected: LanguagePrediction? = nil
            for _ in 0..<6 {
                detected = try? await self.engine.detectLanguage(pcm: sample, candidates: candidates)
                if detected != nil { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            guard !Task.isCancelled, self.liveStatus == .listening || self.liveStatus == .paused || self.liveStatus == .processing else { return }
            let lang = detected?.language ?? (self.liveLanguageOption == "en" ? "en" : "fa")
            let resolvedLang = (lang == "fa" || lang == "en") ? lang : (Catalog.shared.model(self.pickModel(forLanguage: lang))?.langs.first(where: { $0.code == lang })?.code ?? "fa")
            let modelId = self.pickModel(forLanguage: resolvedLang)
            let modelLang = Catalog.shared.model(modelId)?.langs.first(where: { $0.code == resolvedLang })?.code ?? Catalog.shared.model(modelId)?.langs.first?.code ?? "fa"
            do {
                _ = try await self.engine.loadModel(modelId)
                _ = try await self.engine.liveStart(modelId: modelId, language: modelLang, beam: self.liveQuality.beam, lowCpu: self.settings.liveLowCpu)
                self.liveSessionReady = true; self.liveSessionModel = modelId; self.liveSessionLanguage = modelLang
                self.liveDetectedLanguage = modelLang
                self.engineLoaded = self.engine.loadedModelIDs()
                if !self.livePreBuffer.isEmpty {
                    self.pendingLiveChunks.append(self.livePreBuffer)
                    self.livePreBuffer = []
                    self.drainLive()
                }
            } catch {
                self.liveError = error.localizedDescription
            }
            self.autoDetectTask = nil
        }
    }

    private func applyLive(_ events: [LiveEvent]) {
        _ = AsrEngine.applyLiveEvents(events, committed: &liveCommitted, partial: &livePartial)
    }

    private func drainLive() {
        guard livePushTask == nil else { return }
        livePushTask = Task { [weak self] in
            guard let self = self else { return }
            while !self.pendingLiveChunks.isEmpty {
                let chunk = self.pendingLiveChunks.removeFirst()
                do { let events = try await self.engine.livePush(chunk); self.applyLive(events) }
                catch { self.liveError = error.localizedDescription }
            }
            self.livePushTask = nil
        }
    }

    func pauseLive() {
        guard liveStatus == .listening else { return }
        capture.stop()
        liveStatus = .paused
        liveLevel = 0
    }

    func resumeLive() {
        guard liveStatus == .paused else { return }
        liveStatus = .listening
        Task {
            do {
                try await capture.start(
                    onChunk: { [weak self] chunk in Task { @MainActor in self?.handleLiveChunk(chunk) } },
                    onLevel: { [weak self] level in Task { @MainActor in if self?.liveStatus == .listening { self?.liveLevel = level } } },
                    onError: { [weak self] message in Task { @MainActor in self?.handleCaptureFailure(message) } }
                )
            } catch { liveStatus = .error; liveError = error.localizedDescription }
        }
    }

    func stopLive() {
        guard liveStatus == .listening || liveStatus == .paused, !liveStopping else { return }
        liveStopping = true
        capture.stop()
        liveStatus = .processing
        liveLevel = 0
        Task { await finishLive() }
    }

    private func finishLive() async {
        let detect = autoDetectTask
        await detect?.value
        if let push = livePushTask { await push.value }
        if liveSessionReady {
            do {
                let events = try await engine.liveFinish()
                applyLive(events)
            } catch { liveError = error.localizedDescription }
        }
        liveSessionReady = false
        livePartial = []
        liveElapsed = Double(liveRecordedPCM.count) / 16_000.0
        guard liveRecordedPCM.count >= 8_000 else {
            liveStatus = .nosignal
            liveError = t("live.noSignalBody")
            return
        }
        let segments = segmentsFromWords(liveCommitted)
        let duration = Double(liveRecordedPCM.count) / 16_000.0
        let stamp = Date()
        let wavURL = AppPaths.mediaDir.appendingPathComponent("take-\(Int(stamp.timeIntervalSince1970)).wav")
        do { try? AppPaths.ensure(); try WAVWriter.write(samples: liveRecordedPCM, to: wavURL) } catch { liveError = error.localizedDescription }
        let df = DateFormatter(); df.locale = Locale(identifier: settings.uiLanguage.localeIdentifier); df.dateFormat = settings.uiLanguage == .fa ? "d MMM، HH:mm" : "MMM d, HH:mm"
        let name = (settings.uiLanguage == .fa ? "ضبط زنده " : "Live recording ") + df.string(from: stamp)
        let langCode = liveSessionLanguage
        let project = Project(
            name: name, createdAt: stamp, updatedAt: stamp, kind: .recording, sourceName: name + ".wav", sourcePath: nil, mediaPath: wavURL.path,
            duration: duration, language: LanguageInfo(asr: langCode, detected: liveDetectedLanguage, confidence: nil),
            modelId: liveSessionModel, quality: liveQuality, refined: true, offset: 0, segments: segments, cues: nil,
            cueSettings: settings.cueSettings, status: .ready, snippet: makeSnippet(segments)
        )
        livePendingProject = project
        liveStatus = .completed
    }

    @discardableResult
    func saveLiveTake() -> String? {
        if let id = liveSavedProjectID { return id }
        guard var project = livePendingProject else { return nil }
        project.updatedAt = Date()
        do {
            try projectStore.save(project)
            liveSavedProjectID = project.id
            refreshProjects()
            showToast(t("live.savedNote"))
            return project.id
        } catch { errorMessage = error.localizedDescription; return nil }
    }

    func openLiveInStudio() {
        guard saveLiveTake() != nil else { return }
        go(.studio)
    }

    func discardLiveTake() {
        if liveStatus.isActive { Task { await engine.liveCancel() } }
        if liveSavedProjectID == nil, let p = livePendingProject, let path = p.mediaPath, path.hasPrefix(AppPaths.mediaDir.path) {
            try? FileManager.default.removeItem(atPath: path)
        }
        resetLiveState()
    }

    // MARK: Media queue

    func addMediaURLs(_ urls: [URL]) {
        var added = 0
        for source in urls {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            try? AppPaths.ensure()
            let ext = source.pathExtension.lowercased()
            let dest = AppPaths.mediaDir.appendingPathComponent("\(UUID().uuidString).\(ext.isEmpty ? "media" : ext)")
            var url = source
            if settings.keepSourceMedia, source.path != dest.path, (try? FileManager.default.copyItem(at: source, to: dest)) != nil { url = dest }
            let attrs = try? FileManager.default.attributesOfItem(atPath: source.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let videoExts: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm", "ts", "mts", "m2ts", "flv", "wmv", "mpg", "mpeg", "vob"]
            var job = MediaJob(name: source.lastPathComponent, url: url, kind: videoExts.contains(ext) ? .video : .audio, container: ext.isEmpty ? "AUDIO" : ext.uppercased(), size: size)
            job.modelId = settings.lastModel
            job.streams = AudioDecoder.probe(url: url)
            let def = job.streams.first(where: { $0.defaultValue }) ?? job.streams.first
            job.selectedStreamID = job.streams.count > 1 ? def?.id : nil
            jobs.append(job); added += 1
        }
        if added > 0 {
            showToast(t("media.added", ["name": num(added)]))
            startQueueIfNeeded()
        }
    }

    private func updateJob(_ id: UUID, _ mutate: (inout MediaJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[i])
    }

    private func startQueueIfNeeded() {
        guard processingTask == nil else { return }
        processingTask = Task { [weak self] in
            guard let self = self else { return }
            while let next = self.jobs.first(where: { $0.status == .queued }) {
                self.queueProcessing = true
                await self.processJob(next.id)
            }
            self.queueProcessing = false
            self.processingTask = nil
        }
    }

    private func processJob(_ id: UUID) async {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        let url = job.url
        updateJob(id) { $0.status = .decoding; $0.progress = 0.03; $0.error = nil; $0.detail = self.t("media.decoding") }
        let token = CancelToken(); decodeToken = token
        defer { decodeToken = nil }
        do {
            let decoded = try await AudioDecoder.decode(url: url, streamIndex: job.selectedStreamID, token: token)
            if Task.isCancelled || jobs.first(where: { $0.id == id })?.status == .cancelled { return }
            updateJob(id) { j in
                j.duration = decoded.duration; j.container = decoded.container; j.usedFFmpeg = decoded.usedFFmpeg
                if j.streams.isEmpty { j.streams = decoded.streams }
                j.status = .detecting; j.progress = 0.07; j.detail = self.t("media.detecting")
            }
            var waitedProvision = 0
            while modelsProvisioning && waitedProvision < 100 { try? await Task.sleep(nanoseconds: 100_000_000); waitedProvision += 1 }
            if installedModels.isEmpty { refreshModels() }
            var modelId = job.modelId.isEmpty ? settings.lastModel : job.modelId
            if !installedModels.contains(where: { $0.id == modelId }) { modelId = installedModels.first?.id ?? "fa" }
            if Catalog.shared.model(modelId) == nil { modelId = "fa" }
            var language: String? = nil
            var detected: String? = nil
            var confidence: Double? = nil
            if settings.autoDetectLanguage {
                let candidates = languageCandidates(for: modelId)
                let sample = Array(decoded.samples.prefix(480_000))
                if let det = try? await engine.detectLanguage(pcm: sample, candidates: candidates), det.probability >= 0.3 {
                    let lang = det.language
                    detected = lang; confidence = Double(det.probability)
                    if let m = installedModels.first(where: { Catalog.shared.model($0.id)?.langs.contains(where: { $0.code == lang }) == true }) {
                        modelId = m.id; language = Catalog.shared.model(m.id)?.langs.first(where: { $0.code == lang })?.code ?? lang
                    }
                }
            }
            if language == nil { language = Catalog.shared.model(modelId)?.langs.first?.code ?? "fa" }
            guard let lang = language else { throw EngineError("The selected language pack has no languages.") }
            updateJob(id) { j in
                j.modelId = modelId; j.language = lang; j.status = .transcribing; j.progress = 0.08; j.detail = self.t("media.transcribing")
            }
            _ = try await engine.loadModel(modelId)
            engineLoaded = engine.loadedModelIDs()
            let t0 = Date()
            let result = try await engine.transcribeFile(modelId: modelId, language: lang, beam: settings.defaultQuality.beam, pcm: decoded.samples, progress: { frac, pos in
                let elapsed = Date().timeIntervalSince(t0)
                Task { @MainActor [weak self] in
                    self?.updateJob(id) { j in
                        guard j.status == .transcribing else { return }
                        j.progress = min(0.99, 0.08 + 0.91 * frac)
                        j.rtf = pos > 0.05 ? elapsed / pos : 0
                        j.eta = j.rtf > 0 ? max(0, (decoded.duration - pos) * j.rtf) : 0
                    }
                }
            })
            if jobs.first(where: { $0.id == id })?.status == .cancelled { return }
            let segments = result.segments
            let stamp = Date()
            let baseName = (job.name as NSString).deletingPathExtension
            let project = Project(
                name: baseName.isEmpty ? job.name : baseName,
                createdAt: stamp, updatedAt: stamp, kind: job.kind, sourceName: job.name, sourcePath: nil, mediaPath: url.path,
                duration: decoded.duration, language: LanguageInfo(asr: result.language.isEmpty ? lang : result.language, detected: detected, confidence: confidence),
                modelId: modelId, quality: settings.defaultQuality, refined: true, offset: 0, segments: segments, cues: nil,
                cueSettings: settings.cueSettings, status: .ready, snippet: makeSnippet(segments)
            )
            try projectStore.save(project)
            updateJob(id) { j in
                j.status = .done; j.progress = 1; j.projectID = project.id; j.words = result.words.filter { !$0.isBreakToken }.count; j.eta = 0
                j.detail = String(format: "%.2f× · %.2f s", result.rtf, result.elapsedMs / 1000.0)
            }
            refreshProjects()
        } catch is CancellationError {
            updateJob(id) { if $0.status != .cancelled { $0.status = .cancelled; $0.detail = self.t("media.cancelled") } }
        } catch AudioError.cancelled {
            updateJob(id) { $0.status = .cancelled; $0.detail = self.t("media.cancelled") }
        } catch {
            updateJob(id) { j in
                if j.status != .cancelled { j.status = .failed; j.error = error.localizedDescription }
            }
        }
    }

    func cancelJob(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if job.status == .queued {
            updateJob(id) { $0.status = .cancelled; $0.detail = self.t("media.cancelled") }
            return
        }
        guard job.status.isActive else { return }
        decodeToken?.cancel()
        engine.cancelCurrentTranscription()
        updateJob(id) { $0.status = .cancelled; $0.detail = self.t("media.cancelled") }
    }

    func retryJob(_ id: UUID) {
        updateJob(id) { j in
            guard j.status == .failed || j.status == .cancelled else { return }
            j.status = .queued; j.progress = 0; j.error = nil; j.projectID = nil; j.words = 0; j.eta = 0; j.rtf = 0; j.detail = ""
        }
        startQueueIfNeeded()
    }

    func removeJob(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if job.status.isActive { cancelJob(id) }
        jobs.removeAll { $0.id == id }
    }

    func openJobTranscript(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), let pid = job.projectID else { return }
        refreshProjects()
        openProject(pid)
    }

    func setJobStream(_ id: UUID, stream: AudioStreamInfo) {
        updateJob(id) { $0.selectedStreamID = stream.id }
    }

    var activeJobCount: Int { jobs.filter { $0.status.isActive || $0.status == .queued }.count }

    // MARK: Models

    func refreshModels() {
        installedModels = store.installedModels()
        updateCache = store.loadUpdateCache()
        if let sel = selectedModelID, installedModels.contains(where: { $0.id == sel }) || Catalog.shared.model(sel) != nil { /* keep */ } else { selectedModelID = installedModels.first?.id ?? "fa" }
        if selectedModelID == nil { selectedModelID = installedModels.first?.id ?? "fa" }
        storageModelsBytes = AppPaths.directorySize(AppPaths.modelsDir)
        engineLoaded = engine.loadedModelIDs()
    }

    func refreshStorageStats() {
        storageModelsBytes = AppPaths.directorySize(AppPaths.modelsDir)
        storageProjectsBytes = AppPaths.directorySize(AppPaths.projectsDir) + (AppPaths.directorySize(AppPaths.supportDir) - storageModelsBytes > 0 ? 0 : 0)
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
            if m.id.lowercased().contains(q) || m.nameEn.lowercased().contains(q) || m.nameNative.lowercased().contains(q) { return true }
            return m.langs.contains { $0.en.lowercased().contains(q) || $0.code.lowercased().contains(q) || $0.native.contains(q) }
        }
    }

    var filteredInstalled: [InstalledModel] {
        let q = modelSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return installedModels }
        return installedModels.filter { m in
            guard let c = m.model else { return m.id.contains(q) }
            return m.id.lowercased().contains(q) || c.nameEn.lowercased().contains(q) || c.nameNative.contains(q) || c.langs.contains { $0.en.lowercased().contains(q) || $0.code.contains(q) }
        }
    }

    func modelDisplayName(_ id: String) -> String {
        guard let c = Catalog.shared.model(id) else { return id }
        return settings.uiLanguage == .fa && !c.nameNative.isEmpty ? "\(c.nameNative) (\(c.nameEn))" : c.nameEn
    }

    func name(for model: CatalogModel) -> String {
        settings.uiLanguage == .fa && !model.nameNative.isEmpty ? model.nameNative : model.nameEn
    }

    private func stageLabel(_ stage: InstallStage) -> String {
        switch stage {
        case .downloading: return t("models.downloading")
        case .verifying: return t("models.verifying")
        case .decompressing, .validating, .activating: return t("models.installing")
        case .done: return tOr("models.installedDoneShort", "Installed", "نصب شد")
        }
    }

    private func progressReporter() -> ClosureProgress {
        ClosureProgress { [weak self] stage, fraction, _ in
            Task { @MainActor [weak self] in
                self?.installStage = self?.stageLabel(stage) ?? ""
                self?.installFraction = fraction
            }
        }
    }

    func checkModelUpdates() {
        guard !checkingUpdates, installingModelID == nil else { return }
        checkingUpdates = true
        Task {
            defer { checkingUpdates = false }
            do {
                let cache = try await store.checkForUpdates()
                updateCache = cache
                refreshModels()
                let statuses = installedModels.map { store.updateStatus(for: $0, cache: cache).state }
                if statuses.allSatisfy({ $0 == .upToDate }) { showToast(t("models.allCurrent")) } else if statuses.contains(.updateAvailable) { showToast(t("models.updateAvailable")) }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func installOrUpdateModel(_ id: String) {
        guard installingModelID == nil else { return }
        guard catalogModel(id) != nil else { return }
        installingModelID = id; installStage = t("models.checking"); installFraction = 0
        let progress = progressReporter()
        Task {
            defer { installingModelID = nil; installStage = ""; installFraction = 0 }
            do {
                let cache: UpdateCache
                if let existing = updateCache, existing.packs[id] != nil {
                    cache = existing
                } else {
                    installStage = t("models.checking")
                    cache = try await store.checkForUpdates()
                    updateCache = cache
                }
                _ = try await store.downloadUpdate(id: id, cache: cache, progress: progress)
                await engine.unloadModel(id)
                refreshModels()
                showToast(t("models.installedToast", ["name": modelDisplayName(id)]))
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func importModelFile(_ id: String, url: URL) {
        guard installingModelID == nil else { return }
        installingModelID = id; installStage = tOr("models.importing", "Importing…", "در حال وارد کردن…"); installFraction = 0.2
        let progress = progressReporter()
        Task {
            defer { installingModelID = nil; installStage = ""; installFraction = 0 }
            do {
                let meta = try await Task.detached(priority: .userInitiated) { try self.store.importLocal(id: id, fileURL: url, progress: progress) }.value
                await engine.unloadModel(id)
                refreshModels()
                showToast(meta.catalogVerified ? t("models.imported") : t("models.unverified"))
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func verifyModel(_ id: String) {
        guard !verifyingIDs.contains(id) else { return }
        verifyingIDs.insert(id)
        Task {
            defer { verifyingIDs.remove(id) }
            do {
                let v = try await Task.detached(priority: .userInitiated) { try self.store.verify(id) }.value
                verifications[id] = v
                if v.ok { showToast(t("models.verified")) } else { errorMessage = t("models.verifyFailedBody") + "\n" + v.detail + "\n" + v.actual }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func rollbackModel(_ id: String) {
        Task {
            do {
                _ = try store.rollback(id)
                await engine.unloadModel(id)
                refreshModels()
                showToast(t("models.rollbackDone"))
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func removeModel(_ id: String) {
        Task {
            do {
                try store.remove(id)
                await engine.unloadModel(id)
                refreshModels()
                showToast(t("models.removedToast", ["name": modelDisplayName(id)]))
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func clearCaches() {
        let fm = FileManager.default
        try? fm.removeItem(at: AppPaths.stagingDir)
        try? AppPaths.ensure()
        // Only remove orphaned update temp files, never model backups.
        refreshStorageStats()
        showToast(t("settings.cacheCleared"))
    }

    // MARK: Diagnostics

    func refreshDiagnostics() async {
        let ps = ProcessInfo.processInfo
        var report = ""
        report += "\(t("app.name")) \(AppInfo.version) (\(AppInfo.build))\n"
        report += "macOS \(ps.operatingSystemVersionString)\n"
        report += "Machine: \(SystemInfo.machine), \(SystemInfo.physicalCores) physical cores, \(SystemInfo.performanceCores) performance cores\n"
        report += "TinyASR API: \(tinyASRLibraryVersion()) (expected \(tinyASRExpectedAPIVersion))\n"
        report += "Threads: \(settings.useThreads ? SystemInfo.performanceCores : 1) (GCD parallel_for), QoS user-initiated\n"
        report += "Installed packs: \(installedModels.map { "\($0.id) [\($0.meta.source.rawValue), TZF\($0.meta.tzfVersion), SHA-256 \($0.meta.sha256.prefix(16))…]" }.joined(separator: "; "))\n"
        report += "Loaded models: \(engineLoaded.sorted().joined(separator: ", "))\n"
        report += "Persistence: SQLite at \(AppPaths.databaseURL.path); \(projects.count) projects, \(projectStore.editedSegmentCount()) edited segments\n"
        report += "Language packs checked at: \(updateCache.map { Format.dateTime($0.checkedAt, settings.uiLanguage) } ?? t("models.never"))\n"
        report += "FFmpeg fallback: \(AudioDecoder.ffmpegPath() ?? "not installed")\n"
        diagnosticReport = report
    }

    func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnosticReport, forType: .string)
        showToast(t("settings.reportCopied"))
    }

    func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "goftar-studio-diagnostics.txt"
        if panel.runModal() == .OK, let url = panel.url {
            do { try diagnosticReport.write(to: url, atomically: true, encoding: .utf8); showToast(t("settings.diagExported")) } catch { errorMessage = error.localizedDescription }
        }
    }
}

enum StudioTab: String, CaseIterable { case transcript, subtitles }

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, recording, transcription, languages, editor, subtitles, performance, storage, privacy, diagnostics, about
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "eye"
        case .recording: return "mic"
        case .transcription: return "waveform"
        case .languages: return "globe"
        case .editor: return "pencil"
        case .subtitles: return "captions.bubble"
        case .performance: return "bolt"
        case .storage: return "externaldrive"
        case .privacy: return "lock.shield"
        case .diagnostics: return "stethoscope"
        case .about: return "info.circle"
        }
    }
}

enum FontRegistrar {
    static func register() {
        let fm = FileManager.default
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("Fonts")); dirs.append(r.appendingPathComponent("Resources/Fonts")) }
        dirs.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("native/Resources/Fonts"))
        dirs.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/Fonts"))
        for dir in dirs {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for f in files where f.pathExtension.lowercased() == "ttf" {
                var err: Unmanaged<CFError>?
                CTFontManagerRegisterFontsForURL(f as CFURL, .process, &err)
            }
            if !files.isEmpty { return }
        }
    }
}

extension Word {
    var isBreakToken: Bool { text == "\n" || text == "\n\n" }
}

extension AsrWord {
    var isBreakToken: Bool { text == "\n" || text == "\n\n" }
}
