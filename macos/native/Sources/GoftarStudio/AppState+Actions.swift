// Menu-driven and panel actions for AppState.
import SwiftUI
import AppKit
import GoftarKit
import UniformTypeIdentifiers

enum LibraryLayout: String { case list, grid }
enum LibraryFilter: String, CaseIterable { case all, audio, video, recording }
enum LibrarySort: String, CaseIterable { case recent, name, longest, oldest }
enum TranscriptViewMode: String, CaseIterable { case edited, original }

extension AppState {
    /// Localised string with an explicit fallback when the ported table has no entry.
    func tOr(_ key: String, _ en: String, _ fa: String) -> String {
        let v = L10n.shared.string(key, settings.uiLanguage)
        return v == key ? (settings.uiLanguage == .fa ? fa : en) : v
    }

    static let editableMediaTypes: [UTType] = {
        var types: [UTType] = [.audio, .movie, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .mpeg4Audio]
        for ext in ["mkv", "avi", "ts", "mts", "m2ts", "webm", "flv", "wmv", "mpg", "mpeg", "vob", "flac", "m4a", "aac", "aiff", "caf", "ogg", "opus", "wma"] {
            if let t = UTType(filenameExtension: ext), !types.contains(t) { types.append(t) }
        }
        return types
    }()

    func importPanel() {
        let panel = NSOpenPanel()
        panel.title = t("media.importTitle")
        panel.prompt = t("media.choose")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = AppState.editableMediaTypes
        if panel.runModal() == .OK {
            addMediaURLs(panel.urls)
            go(.media)
        }
    }

    func importModelPanel(for id: String? = nil) {
        let panel = NSOpenPanel()
        panel.title = t("models.importDialog")
        panel.prompt = t("models.chooseFile")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "tzf"), UTType(filenameExtension: "gz"), .data].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let target: String
        if let id = id { target = id } else {
            let name = url.lastPathComponent.lowercased()
            if let m = Catalog.shared.models.first(where: { name.hasPrefix($0.id.lowercased() + ".") || name == $0.id.lowercased() + ".tzf" || name == $0.id.lowercased() + ".tzf.gz" }) { target = m.id }
            else { target = String(name.replacingOccurrences(of: ".tzf.gz", with: "").replacingOccurrences(of: ".tzf", with: "").replacingOccurrences(of: ".gz", with: "")) }
        }
        importModelFile(target, url: url)
    }

    func newEmptyTranscript() {
        flushSave()
        let stamp = Date()
        let project = Project(
            name: t("studio.untitled"), createdAt: stamp, updatedAt: stamp, kind: .audio, sourceName: "", sourcePath: nil, mediaPath: nil,
            duration: 0, language: LanguageInfo(asr: nil, detected: nil, confidence: nil), modelId: "fa", quality: settings.defaultQuality,
            refined: false, offset: 0, segments: [], cues: nil, cueSettings: settings.cueSettings, status: .ready, snippet: ""
        )
        do {
            try projectStore.save(project)
            refreshProjects()
            selectedProjectID = project.id
            go(.studio)
        } catch { errorMessage = error.localizedDescription }
    }

    func openFind(replace: Bool = false) {
        guard selectedProject != nil else { return }
        if screen != .studio { go(.studio) }
        studioTab = .transcript
        findOpen = true
    }

    func verifyAllInstalled() {
        for m in installedModels { verifyModel(m.id) }
    }

    func captureStopOnQuit() {
        stopMediaOnQuit()
        capture.stop()
        Task { await engine.liveCancel() }
    }

    func translateKindLabel(_ raw: String) -> String {
        switch raw {
        case "audio": return t("common.audio")
        case "video": return t("common.video")
        case "recording": return t("common.recording")
        default: return raw
        }
    }

    var filteredProjects: [Project] {
        var list = projects
        switch libraryFilter {
        case .all: break
        case .audio: list = list.filter { $0.kind == .audio }
        case .video: list = list.filter { $0.kind == .video }
        case .recording: list = list.filter { $0.kind == .recording }
        }
        let q = libraryQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter { p in
                p.name.lowercased().contains(q) || p.sourceName.lowercased().contains(q) || p.snippet.lowercased().contains(q) || p.segments.contains { $0.text.lowercased().contains(q) } || (p.language.asr ?? "").lowercased().contains(q)
            }
        }
        switch librarySort {
        case .recent: list.sort { $0.updatedAt > $1.updatedAt }
        case .oldest: list.sort { $0.updatedAt < $1.updatedAt }
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .longest: list.sort { $0.duration > $1.duration }
        }
        return list
    }

    func wordCount(_ p: Project) -> Int {
        p.segments.reduce(0) { $0 + $1.words.filter { !$0.isBreakToken }.count }
    }
}

extension AppState {
    /// Human readable language label such as "فارسی v2" or "English · en".
    func languageLabel(_ info: LanguageInfo, modelId: String) -> String {
        let code = (info.asr ?? info.detected ?? "").lowercased()
        if code.isEmpty { return t("live.auto") }
        let catalog = Catalog.shared
        var name: String? = nil
        var rtlName = ""
        if let lang = catalog.models.flatMap({ $0.langs }).first(where: { $0.code.lowercased() == code }) {
            name = settings.uiLanguage == .fa ? lang.native : lang.en
            rtlName = lang.native
        }
        let model = catalog.model(modelId)
        let version: String = {
            if let note = model?.note, note.lowercased().contains("v2") { return "v2" }
            if modelId == "fa" || modelId == "en-ru-uk" { return "v2" }
            return modelId
        }()
        if settings.uiLanguage == .fa {
            if let n = name { return "\(n) · \(version)" }
            return "\(code.uppercased()) · \(version)"
        }
        if !rtlName.isEmpty, let n = name { return "\(n) · \(rtlName) \(version)" }
        return "\(name ?? code.uppercased()) · \(version)"
    }

    func editedSegmentCount(_ p: Project) -> Int {
        p.segments.filter { $0.edited || $0.text != $0.originalText }.count
    }

    func revealSelectedProject() {
        guard let p = selectedProject else { return }
        if let media = p.mediaPath, FileManager.default.fileExists(atPath: media) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: media)])
        } else if FileManager.default.fileExists(atPath: AppPaths.databaseURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([AppPaths.databaseURL])
        } else {
            NSWorkspace.shared.open(AppPaths.supportDir)
        }
    }
}
