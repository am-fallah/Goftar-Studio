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
        case .media: return "play.rectangle.on.rectangle"
        case .studio: return "text.alignleft"
        case .library: return "books.vertical"
        case .models: return "square.stack.3d.up"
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
    case queued, choosing, decoding, detecting, transcribing, done, failed, cancelled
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
    var keepSource = true
    var quality: QualityMode = .balanced
    var autoDetect = true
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
    @Published var mediaLanguageOverride: String?
    @Published var mediaQualityOverride: QualityMode?

    var mediaLanguage: String {
        if let code = mediaLanguageOverride { return code }
        if settings.autoDetectLanguage { return "auto" }
        return Catalog.shared.model(settings.lastModel)?.langs.first?.code ?? "fa"
    }
    var mediaQuality: QualityMode { mediaQualityOverride ?? settings.defaultQuality }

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
    @Published var liveWaveform: WaveformSnapshot = .empty
    #if GOFTAR_REVIEW
    @Published var waveformStyle: WaveformStyle = .goftar
    let waveformReviewEnabled = CommandLine.arguments.contains("--waveform-review") &&
        !(ProcessInfo.processInfo.environment["GOFTAR_SUPPORT_DIR"] ?? "").isEmpty
    #else
    let waveformStyle = WaveformStyle.goftar
    #endif
    @Published var inputDevices: [AudioInputDevice] = []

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
    @Published var selectedSegmentIDs: Set<String> = []
    @Published var transcriptView: TranscriptViewMode = .edited
    @Published var sidebarWidth: CGFloat = 212
    @Published var lastCopiedKind: String? = nil
    @Published var inspectorVisible: Bool = true
    @Published var inspectorPopoverVisible: Bool = false
    /// Bumped whenever an undoable transcript edit is registered or replayed so menu/button enablement refreshes.
    @Published var undoRevision: Int = 0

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
    private var waveformLevels = WaveformLevels()

    // Undo internals: snapshots are registered on the window's native UndoManager so Edit › Undo works.
    private var lastUndoKey: String?
    private var lastUndoTime: Date = .distantPast
    private var isReplayingUndo = false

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
        sidebarWidth = CGFloat(min(320, max(180, uiState.sidebarWidth ?? 212)))
        inputDevices = AudioInputDevices.list()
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
        if screen == .studio && target != .studio {
            flushSave()
            guard saveState != "error" else { return }
            focusMode = false
        }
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

    /// App setting or the system-wide Reduce Motion accessibility preference.
    var reduceMotion: Bool {
        settings.reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func toggleSidebar() {
        if reduceMotion { sidebarCollapsed.toggle() }
        else { withAnimation(.easeInOut(duration: 0.18)) { sidebarCollapsed.toggle() } }
        uiState.sidebarCollapsed = sidebarCollapsed
        uiState.sidebarWidth = Double(sidebarWidth)
        UIStateStore.save(uiState)
    }

    func setSidebarWidth(_ width: CGFloat, persist: Bool = false) {
        sidebarWidth = min(320, max(180, width.rounded()))
        if persist {
            uiState.sidebarWidth = Double(sidebarWidth)
            UIStateStore.save(uiState)
        }
    }

    // MARK: Input devices

    var selectedInputUID: String? {
        get { settings.inputDeviceUID }
    }

    var selectedInputDevice: AudioInputDevice? {
        if let uid = settings.inputDeviceUID, !uid.isEmpty { return inputDevices.first { $0.uid == uid } }
        return inputDevices.first { $0.isDefault }
    }

    var inputDeviceLabel: String {
        if let d = selectedInputDevice { return d.name }
        if let uid = settings.inputDeviceUID, !uid.isEmpty { return tOr("live.inputUnavailable", "Selected input unavailable", "ورودی انتخاب‌شده در دسترس نیست") }
        return t("live.inputDefault")
    }

    func refreshInputDevices() {
        inputDevices = AudioInputDevices.list()
    }

    func selectInputDevice(_ uid: String) {
        applySettings { $0.inputDeviceUID = uid.isEmpty ? nil : uid }
        refreshInputDevices()
    }

    // MARK: Projects

    var selectedProject: Project? {
        guard let id = selectedProjectID else { return nil }
        return projects.first { $0.id == id }
    }

    func refreshProjects() {
        flushSave()
        guard saveState != "error" else { return }
        do { projects = try projectStore.all() } catch { errorMessage = error.localizedDescription }
        if let id = selectedProjectID, !projects.contains(where: { $0.id == id }) { selectedProjectID = nil }
    }

    func openProject(_ id: String) {
        flushSave()
        selectedProjectID = id
        selectedSegmentID = nil
        selectedSegmentIDs = []
        studioTab = .transcript
        findOpen = false
        uiState.selectedProjectId = id
        go(.studio)
    }

    /// Applies an edit to the selected project. Passing `undoKey` registers a coalesced snapshot on the
    /// window's native UndoManager; continuous text typing leaves undo to the focused NSTextView.
    func updateSelectedProject(debounce: Bool = true, undoKey: String? = nil, actionName: String? = nil, _ mutate: (inout Project) -> Void) {
        guard let id = selectedProjectID, let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        let before = projects[idx]
        var p = projects[idx]
        mutate(&p)
        guard p != before else { return }
        p.updatedAt = Date()
        if p.snippet.isEmpty { p.snippet = makeSnippet(p.segments) }
        projects[idx] = p
        if let key = undoKey { registerUndo(previous: before, key: key, actionName: actionName ?? t("studio.undoEdit")) }
        if debounce { scheduleSave() } else { saveSelectedProject() }
    }

    private var windowUndoManager: UndoManager? {
        NSApp?.keyWindow?.undoManager ?? NSApp?.mainWindow?.undoManager
    }

    private func registerUndo(previous: Project, key: String, actionName: String) {
        guard !isReplayingUndo, let um = windowUndoManager else { return }
        let now = Date()
        if lastUndoKey == key, now.timeIntervalSince(lastUndoTime) < 1.2, !um.isUndoing, !um.isRedoing {
            lastUndoTime = now
            return
        }
        lastUndoKey = key
        lastUndoTime = now
        um.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restoreProjectSnapshot(previous, actionName: actionName) }
        }
        um.setActionName(actionName)
        undoRevision &+= 1
    }

    /// Restores a project snapshot during undo or redo, registering the inverse action.
    func restoreProjectSnapshot(_ snapshot: Project, actionName: String) {
        guard let idx = projects.firstIndex(where: { $0.id == snapshot.id }) else { return }
        let current = projects[idx]
        if let um = windowUndoManager {
            isReplayingUndo = true
            um.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated { target.restoreProjectSnapshot(current, actionName: actionName) }
            }
            um.setActionName(actionName)
            isReplayingUndo = false
        }
        var restored = snapshot
        restored.updatedAt = Date()
        projects[idx] = restored
        selectedProjectID = snapshot.id
        selectedSegmentIDs = selectedSegmentIDs.intersection(Set(snapshot.segments.map { $0.id }))
        if let sel = selectedSegmentID, !restored.segments.contains(where: { $0.id == sel }) {
            selectedSegmentID = selectedSegmentIDs.first
        }
        lastUndoKey = nil
        undoRevision &+= 1
        saveSelectedProject()
    }

    var canUndoTranscript: Bool { windowUndoManager?.canUndo ?? false }
    var canRedoTranscript: Bool { windowUndoManager?.canRedo ?? false }

    func undoTranscript() {
        guard let um = windowUndoManager, um.canUndo else { return }
        lastUndoKey = nil
        um.undo()
        undoRevision &+= 1
    }
    func redoTranscript() {
        guard let um = windowUndoManager, um.canRedo else { return }
        lastUndoKey = nil
        um.redo()
        undoRevision &+= 1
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
        if saveState == "saving" || saveState == "error" { saveSelectedProject() }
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
        let media = projects.first { $0.id == id }?.mediaPath
        do {
            try projectStore.delete(id)
            // Duplicated and restored projects may still own the same audio.
            if let media, !projects.contains(where: { $0.id != id && $0.mediaPath == media }) {
                let file = URL(fileURLWithPath: media).standardizedFileURL
                if file.deletingLastPathComponent().path == AppPaths.mediaDir.standardizedFileURL.path,
                   (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    try? FileManager.default.removeItem(at: file)
                }
            }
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
        updateSelectedProject(debounce: false, undoKey: "revert-\(segmentID)", actionName: t("studio.restore")) { p in
            guard let i = p.segments.firstIndex(where: { $0.id == segmentID }) else { return }
            let seg = GoftarKit.revertSegment(p.segments[i])
            p.segments[i] = seg
            p.snippet = makeSnippet(p.segments)
        }
    }

    func toggleSegmentEdited(_ segmentID: String) { /* reserved */ }

    func mergeWithNext(_ segmentID: String) {
        updateSelectedProject(debounce: false, undoKey: "merge-\(segmentID)", actionName: t("studio.merge")) { p in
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
        updateSelectedProject(debounce: false, undoKey: "split-\(segmentID)", actionName: t("studio.split")) { p in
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
        updateSelectedProject(debounce: false, undoKey: "replaceAll-\(UUID().uuidString)", actionName: t("studio.replaceAll")) { p in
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
        updateSelectedProject(undoKey: "cueStart-\(cueID)", actionName: t("studio.cues")) { p in
            materializeCues(&p)
            guard let i = p.cues?.firstIndex(where: { $0.id == cueID }) else { return }
            let start = max(0, value); p.cues?[i].start = start; if p.cues![i].end < start + 0.05 { p.cues?[i].end = start + 0.05 }
        }
    }
    func updateCueEnd(_ cueID: String, value: Double) {
        updateSelectedProject(undoKey: "cueEnd-\(cueID)", actionName: t("studio.cues")) { p in
            materializeCues(&p)
            guard let i = p.cues?.firstIndex(where: { $0.id == cueID }), let c = p.cues?[i] else { return }
            p.cues?[i].end = max(c.start + 0.05, value)
        }
    }
    func addCue() {
        updateSelectedProject(debounce: false, undoKey: "addCue-\(UUID().uuidString)", actionName: t("studio.addCue")) { p in
            materializeCues(&p)
            let cues = p.cues ?? []
            let start = cues.last?.end ?? 0
            p.cues?.append(Cue(start: start, end: start + 2, text: ""))
        }
    }
    func deleteCue(_ cueID: String) {
        updateSelectedProject(debounce: false, undoKey: "deleteCue-\(cueID)", actionName: t("studio.cues")) { p in
            materializeCues(&p)
            p.cues?.removeAll { $0.id == cueID }
        }
    }
    func resetAutoCues() {
        updateSelectedProject(debounce: false, undoKey: "resetCues-\(UUID().uuidString)", actionName: t("studio.resetAuto")) { p in p.cues = nil }
    }
    func setSpeaker(_ segmentID: String, speaker: String) {
        updateSelectedProject(undoKey: "speaker-\(segmentID)", actionName: t("studio.speaker")) { p in
            guard let i = p.segments.firstIndex(where: { $0.id == segmentID }) else { return }
            let trimmed = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            p.segments[i].speaker = trimmed.isEmpty ? nil : trimmed
        }
    }

    // MARK: Paragraph selection

    func isSegmentSelected(_ id: String) -> Bool { selectedSegmentIDs.contains(id) }

    func selectSegment(_ id: String, toggle: Bool) {
        if toggle {
            if selectedSegmentIDs.contains(id) {
                selectedSegmentIDs.remove(id)
                if selectedSegmentID == id { selectedSegmentID = selectedSegmentIDs.isEmpty ? nil : selectedSegmentIDs.first }
            } else {
                selectedSegmentIDs.insert(id)
                if selectedSegmentID == nil { selectedSegmentID = id }
            }
        } else {
            selectedSegmentIDs = [id]
            selectedSegmentID = id
        }
    }

    func clearSegmentSelection() {
        selectedSegmentID = nil
        selectedSegmentIDs = []
    }

    func selectAllSegments() {
        guard let p = selectedProject else { return }
        selectedSegmentIDs = Set(p.segments.map { $0.id })
        if selectedSegmentID == nil { selectedSegmentID = p.segments.first?.id }
    }

    /// Segments currently selected, in transcript order.
    var orderedSelectedSegments: [Segment] {
        guard let p = selectedProject else { return [] }
        let picked = p.segments.filter { selectedSegmentIDs.contains($0.id) }
        if !picked.isEmpty { return picked }
        if let id = selectedSegmentID, let seg = p.segments.first(where: { $0.id == id }) { return [seg] }
        return []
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

    // MARK: Clipboard

    func copyToast(kind: TranscriptCopyKind, original: Bool = false) -> String {
        switch kind {
        case .cleanText, .paragraphs, .continuous:
            return tOr("copy.done.text", "Copied as text", "به‌صورت متن رونوشت شد")
        case .timestamps:
            return tOr("copy.done.timestamps", "Copied with timestamps", "با زمان‌ها رونوشت شد")
        case .speakers:
            return tOr("copy.done.speakers", "Copied with speaker labels", "با نام گویندگان رونوشت شد")
        case .markdown:
            return tOr("copy.done.markdown", "Copied as Markdown", "به‌صورت مارک‌داون رونوشت شد")
        case .srt, .vtt, .sbv:
            return tOr("copy.done.subtitles", "Subtitles copied", "زیرنویس رونوشت شد")
        }
    }

    /// Copies a full transcript, a subset of paragraphs or the persisted full selection using the shared
    /// export serializers. Never mutates the stored project.
    @discardableResult
    func copyTranscript(kind: TranscriptCopyKind, project: Project? = nil, original: Bool = false, segments: [Segment]? = nil, confirm: Bool = true) -> Bool {
        guard let target = project ?? selectedProject else { return false }
        if target.id == selectedProjectID { flushSave() }
        let latest = projects.first(where: { $0.id == target.id }) ?? target
        let text = TranscriptClipboard.render(project: latest, kind: kind, original: original, segments: segments)
        return writeClipboard(text, kind: kind, original: original, confirm: confirm)
    }

    @discardableResult
    func copyProjectTranscript(id: String, kind: TranscriptCopyKind) -> Bool {
        guard let p = projects.first(where: { $0.id == id }) else { return false }
        if id == selectedProjectID { flushSave() }
        let latest = projects.first(where: { $0.id == id }) ?? p
        return writeClipboard(TranscriptClipboard.render(project: latest, kind: kind), kind: kind, original: false)
    }

    @discardableResult
    func copySegment(_ segmentID: String, kind: TranscriptCopyKind, original: Bool = false) -> Bool {
        guard let seg = selectedProject?.segments.first(where: { $0.id == segmentID }) else { return false }
        flushSave()
        return writeClipboard(TranscriptClipboard.renderSegment(seg, kind: kind, original: original), kind: kind, original: original)
    }

    /// Copies the current multi-paragraph selection (or the single focused paragraph) in the given profile.
    @discardableResult
    func copySelectedSegments(kind: TranscriptCopyKind, original: Bool = false) -> Bool {
        let segs = orderedSelectedSegments
        guard let first = segs.first else { return false }
        if segs.count == 1 {
            return copySegment(first.id, kind: kind, original: original)
        }
        return copyTranscript(kind: kind, original: original, segments: segs)
    }

    /// Default full-transcript copy: clean text without timestamps, paragraph structure preserved.
    @discardableResult
    func copySelectedExport() -> Bool {
        copyTranscript(kind: .cleanText, project: selectedProject, original: false)
    }

    /// Copies the Export sheet preview using the sheet's chosen format and options.
    @discardableResult
    func copyExportText() -> Bool {
        flushSave()
        guard let r = renderSelectedExport() else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(r.text, forType: .string)
        showToast(tOr("copy.done.export", "Copied using export settings", "با تنظیمات خروجی رونوشت شد"))
        return true
    }

    @discardableResult
    private func writeClipboard(_ text: String, kind: TranscriptCopyKind, original: Bool, confirm: Bool = true) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if confirm { showToast(tOr("copy.none", "Nothing to copy", "چیزی برای رونوشت نیست")) }
            return false
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        lastCopiedKind = kind.rawValue
        if confirm { showToast(copyToast(kind: kind, original: original)) }
        return true
    }

    // MARK: Transcript backup archives

    func encodeSelectedBackup() -> (text: String, name: String)? {
        guard let p = selectedProject else { return nil }
        guard let text = try? ProjectArchiveCodec.encode(p) else { return nil }
        return (text, Exporters.defaultBaseName(p) + ".goftar.json")
    }

    func exportBackupPanel() {
        flushSave()
        guard let r = encodeSelectedBackup() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = r.name
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let type = UTType(filenameExtension: "json") { panel.allowedContentTypes = [type] }
        if panel.runModal() == .OK, let url = panel.url {
            do { try r.text.write(to: url, atomically: true, encoding: .utf8); showToast(tOr("library.backupDone", "Backup saved", "پشتیبان ذخیره شد")) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    /// Imports a portable `.goftar.json` transcript backup as a new project with fresh identifiers.
    @discardableResult
    func importBackup(from url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else { throw ProjectArchiveError.invalidFormat }
        let archive = try ProjectArchiveCodec.decode(text)
        let suffix = tOr("library.backupSuffix", " (imported)", " (واردشده)")
        let restored = ProjectArchiveCodec.restoredCopy(from: archive, nameSuffix: suffix)
        try AppPaths.ensure()
        try projectStore.save(restored)
        refreshProjects()
        selectedProjectID = restored.id
        uiState.selectedProjectId = restored.id
        UIStateStore.save(uiState)
        showToast(tOr("library.importBackupDone", "Backup imported", "پشتیبان وارد شد"))
        return restored.id
    }

    func importBackupPanel() {
        let panel = NSOpenPanel()
        panel.title = tOr("library.importBackup", "Import transcript backup", "ورود پشتیبان متن")
        panel.prompt = tOr("library.importBackupAction", "Import", "ورود")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if let type = UTType(filenameExtension: "json") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try importBackup(from: url)
            go(.library)
        } catch { errorMessage = error.localizedDescription }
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
        waveformLevels.reset(); liveWaveform = .empty
        liveCommitted = []; livePartial = []; liveElapsed = 0; liveLevel = 0
        liveError = nil; livePendingProject = nil; liveSavedProjectID = nil; liveDetectedLanguage = nil; liveStopping = false
        liveStatus = .ready
    }

    func languageChoices() -> [(id: String, label: String)] {
        var items: [(id: String, label: String)] = [("auto", t("live.auto"))]
        var seen = Set<String>()
        let models = installedModels.compactMap(\.model).sorted { $0.id == "fa" && $1.id != "fa" }
        for lang in models.flatMap(\.langs) where seen.insert(lang.code).inserted {
            let label = lang.code == "fa" ? "فارسی" : lang.code == "en" ? "English" : (isRTL ? lang.native : lang.en)
            items.append((lang.code, label))
        }
        return items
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
        refreshInputDevices()
        do {
            try await capture.start(
                deviceUID: settings.inputDeviceUID,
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

    /// Handles route changes, device removal, sleep and capture failures. A take with enough audio is
    /// settled and kept instead of being discarded; capture always stops and the waveform freezes.
    private func handleCaptureFailure(_ message: String) {
        guard liveStatus.isActive, !liveStopping else { return }
        capture.stop()
        liveError = message
        if liveStatus == .paused { liveStatus = .error; return }
        if liveRecordedPCM.count >= 8_000 {
            liveStopping = true
            liveLevel = 0
            liveStatus = .processing
            Task { await finishLive(interruptedMessage: message) }
        } else {
            liveLevel = 0
            liveStatus = .error
        }
    }

    private func handleLiveChunk(_ chunk: [Float]) {
        guard liveStatus == .listening, !liveStopping else { return }
        liveRecordedPCM.append(contentsOf: chunk)
        liveElapsed = Double(liveRecordedPCM.count) / 16_000.0
        waveformLevels.ingest(samples: chunk, barSamples: WaveformLevels.liveWindow)
        liveWaveform = waveformLevels.snapshot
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
                    deviceUID: settings.inputDeviceUID,
                    onChunk: { [weak self] chunk in Task { @MainActor in self?.handleLiveChunk(chunk) } },
                    onLevel: { [weak self] level in Task { @MainActor in if self?.liveStatus == .listening { self?.liveLevel = level } } },
                    onError: { [weak self] message in Task { @MainActor in self?.handleCaptureFailure(message) } }
                )
            } catch { capture.stop(); liveStatus = .error; liveError = error.localizedDescription }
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

    private func finishLive(interruptedMessage: String? = nil) async {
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
            liveError = interruptedMessage ?? t("live.noSignalBody")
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
        let source = PCMSource(samples: liveRecordedPCM)
        liveWaveform = await Task.detached { (try? WaveformSnapshot.overview(source)) ?? .empty }.value
        livePendingProject = project
        if let message = interruptedMessage { liveError = message }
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
            liveError = nil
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
            guard source.isFileURL, let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            var job = MediaJob(name: source.lastPathComponent, url: source, kind: .audio,
                               container: source.pathExtension.uppercased(), size: Int64(values.fileSize ?? 0))
            let language = mediaLanguage
            job.autoDetect = language == "auto"
            job.language = job.autoDetect ? nil : language
            job.modelId = job.autoDetect ? settings.lastModel : pickModel(forLanguage: language)
            job.quality = mediaQuality
            job.keepSource = settings.keepSourceMedia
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
            while !Task.isCancelled, let next = self.jobs.first(where: { $0.status == .queued }) {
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
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        updateJob(id) { $0.status = .decoding; $0.progress = 0.03; $0.error = nil; $0.detail = self.t("media.decoding") }
        let token = CancelToken()
        decodeToken = token
        defer { decodeToken = nil }
        do {
            let inspection = try await AudioDecoder.inspect(url: url, token: token)
            guard !token.isCancelled else { return }
            guard inspection.streams.contains(where: \.decodable) else { throw AudioError.unsupportedCodec }
            let needsChoice = inspection.streams.count > 1 && job.selectedStreamID == nil
            updateJob(id) { j in
                j.container = inspection.container
                j.kind = inspection.video ? .video : .audio
                if inspection.duration > 0 { j.duration = inspection.duration }
                j.streams = inspection.streams
                if needsChoice {
                    j.status = .choosing
                    j.progress = 0
                    j.selectedStreamID = inspection.preferred?.id
                }
            }
            // Let other queued jobs advance while the user chooses the track.
            if needsChoice { return }
            let decoded = try await AudioDecoder.decode(url: url, streamIndex: job.selectedStreamID, token: token, inspection: inspection)
            if token.isCancelled { return }
            updateJob(id) { j in
                j.duration = decoded.duration; j.container = decoded.container; j.usedFFmpeg = decoded.usedFFmpeg
                j.streams = decoded.streams
                j.selectedStreamID = decoded.streamIndex
                j.status = .detecting; j.progress = 0.07; j.detail = self.t("media.detecting")
            }
            var waitedProvision = 0
            while modelsProvisioning && waitedProvision < 100 && !token.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000); waitedProvision += 1 }
            guard !token.isCancelled else { return }
            if installedModels.isEmpty { refreshModels() }
            var modelId = job.modelId.isEmpty ? settings.lastModel : job.modelId
            if !installedModels.contains(where: { $0.id == modelId }) { modelId = installedModels.first?.id ?? "fa" }
            if Catalog.shared.model(modelId) == nil { modelId = "fa" }
            var language: String? = job.autoDetect ? nil : job.language
            if let code = language, Catalog.shared.model(modelId)?.langs.contains(where: { $0.code == code }) != true {
                throw EngineError(t("media.missingModel"))
            }
            var detected: String? = nil
            var confidence: Double? = nil
            if job.autoDetect {
                let candidates = languageCandidates(for: modelId)
                let sample = try decoded.pcm.read(0..<min(480_000, decoded.pcm.count))
                if let det = try? await engine.detectLanguage(pcm: sample, candidates: candidates), det.probability >= 0.3 {
                    let lang = det.language
                    detected = lang; confidence = Double(det.probability)
                    if let m = installedModels.first(where: { Catalog.shared.model($0.id)?.langs.contains(where: { $0.code == lang }) == true }) {
                        modelId = m.id; language = Catalog.shared.model(m.id)?.langs.first(where: { $0.code == lang })?.code ?? lang
                    }
                }
            }
            guard !token.isCancelled else { return }
            if language == nil { language = Catalog.shared.model(modelId)?.langs.first?.code ?? "fa" }
            guard let lang = language else { throw EngineError("The selected language pack has no languages.") }
            updateJob(id) { j in
                j.modelId = modelId; j.language = lang; j.status = .transcribing; j.progress = 0.08; j.detail = self.t("media.transcribing")
            }
            _ = try await engine.loadModel(modelId)
            guard !token.isCancelled else { return }
            engineLoaded = engine.loadedModelIDs()
            let t0 = Date()
            let result = try await engine.transcribeFile(modelId: modelId, language: lang, beam: job.quality.beam, source: decoded.pcm, token: token, progress: { [weak self] frac, pos in
                let elapsed = Date().timeIntervalSince(t0)
                Task { @MainActor [weak self] in
                    self?.updateJob(id) { j in
                        guard !token.isCancelled, j.status == .transcribing else { return }
                        j.progress = min(0.99, 0.08 + 0.91 * frac)
                        j.rtf = pos > 0.05 ? elapsed / pos : 0
                        j.eta = j.rtf > 0 ? max(0, (decoded.duration - pos) * j.rtf) : 0
                    }
                }
            })
            guard !token.isCancelled else { return }
            let managed = job.keepSource ? try await ManagedMedia.copy(url, token: token) : nil
            var committed = false
            defer { if !committed, let managed { try? FileManager.default.removeItem(at: managed) } }
            guard !token.isCancelled else { return }
            let segments = result.segments
            let stamp = Date()
            let baseName = (job.name as NSString).deletingPathExtension
            var project = Project(
                name: baseName.isEmpty ? job.name : baseName,
                createdAt: stamp, updatedAt: stamp, kind: decoded.inspection.video ? .video : .audio, sourceName: job.name, sourcePath: nil, mediaPath: (managed ?? url).path,
                duration: decoded.duration, language: LanguageInfo(asr: result.language.isEmpty ? lang : result.language, detected: detected, confidence: confidence),
                modelId: modelId, quality: job.quality, refined: true, offset: 0, segments: segments, cues: nil,
                cueSettings: settings.cueSettings, status: .ready, snippet: makeSnippet(segments)
            )
            if decoded.streams.count > 1 {
                project.mediaAudioIndex = decoded.streams.first { $0.id == decoded.streamIndex }?.audioIndex
            }
            try projectStore.save(project)
            committed = true
            updateJob(id) { j in
                j.status = .done; j.progress = 1; j.projectID = project.id; j.words = result.words.filter { !$0.isBreakToken }.count; j.eta = 0
                j.detail = String(format: "%.2f× · %.2f s", result.rtf, result.elapsedMs / 1000.0)
            }
            flushSave()
            refreshProjects()
        } catch is CancellationError {
            guard !token.isCancelled else { return }
            updateJob(id) { if $0.status != .cancelled { $0.status = .cancelled; $0.detail = self.t("media.cancelled") } }
        } catch AudioError.cancelled {
            guard !token.isCancelled else { return }
            updateJob(id) { $0.status = .cancelled; $0.detail = self.t("media.cancelled") }
        } catch {
            guard !token.isCancelled else { return }
            updateJob(id) { j in
                if j.status != .cancelled { j.status = .failed; j.error = error.localizedDescription }
            }
        }
    }

    func cancelJob(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if job.status == .queued || job.status == .choosing {
            updateJob(id) { $0.status = .cancelled; $0.detail = self.t("media.cancelled") }
            return
        }
        guard job.status.isActive else { return }
        decodeToken?.cancel()
        updateJob(id) { $0.status = .cancelled; $0.detail = self.t("media.cancelled") }
    }

    func retryJob(_ id: UUID) {
        updateJob(id) { j in
            guard j.status == .failed || j.status == .cancelled else { return }
            j.status = .queued; j.selectedStreamID = nil; j.progress = 0; j.error = nil; j.projectID = nil; j.words = 0; j.eta = 0; j.rtf = 0; j.detail = ""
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
        updateJob(id) { job in
            if job.status == .choosing && stream.decodable { job.selectedStreamID = stream.id }
        }
    }

    func confirmTrack(_ id: UUID) {
        updateJob(id) { j in
            guard j.status == .choosing, j.streams.contains(where: { $0.id == j.selectedStreamID && $0.decodable }) else { return }
            j.status = .queued
        }
        startQueueIfNeeded()
    }

    func stopMediaOnQuit() {
        decodeToken?.cancel()
        processingTask?.cancel()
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
        report += "Local media reader: \(AudioDecoder.bundledReaderAvailable ? "FFmpeg 9.1" : "unavailable")\n"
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
