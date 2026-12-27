// Application paths, persisted settings and localisation. Everything the app writes lives under
// ~/Library/Application Support/Goftar Studio unless GOFTAR_SUPPORT_DIR overrides it (tests, benchmarks).
import Foundation

public enum AppInfo {
    public static let name = "Goftar Studio"
    public static let edition = "for Mac"
    public static let version = "1.0.0"
    public static let build = "1"
    public static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.goftarstudio.mac"
    public static var isReviewBundle: Bool { bundleIdentifier == "com.goftarstudio.mac.review41" }
    public static let developer = "AmirMohammad Fallah"
    public static let developerEmail = "a.m.fallah@aol.com"
    public static let minimumSystem = "macOS 14.0"
    public static let upstreamRepo = "https://github.com/dkaraush/tinyasr"
    public static let upstreamRevision = "39021c5372df3d311c9968583c60331e03ab097b"
    public static let hfRepo = "TelegramMessenger/TinyASR"
    public static let hfRevision = "7a22af6ecb5b28aab96afb92be6b528b079a4d7d"
}

public enum AppPaths {
    private static let override: URL? = {
        guard let path = ProcessInfo.processInfo.environment["GOFTAR_SUPPORT_DIR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }()
    public static var isIsolated: Bool { override != nil || AppInfo.isReviewBundle }
    public static var hasExplicitSupportPath: Bool { override != nil }

    public static var supportDir: URL {
        if let override { return override }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(AppInfo.isReviewBundle ? "Goftar Studio Review 4.1" : "Goftar Studio", isDirectory: true)
    }
    public static var modelsDir: URL { supportDir.appendingPathComponent("models", isDirectory: true) }
    public static var backupsDir: URL { modelsDir.appendingPathComponent("backups", isDirectory: true) }
    public static var stagingDir: URL { modelsDir.appendingPathComponent("staging", isDirectory: true) }
    public static var projectsDir: URL { supportDir.appendingPathComponent("projects", isDirectory: true) }
    public static var mediaDir: URL { supportDir.appendingPathComponent("media", isDirectory: true) }
    public static var updatesDir: URL { supportDir.appendingPathComponent("updates", isDirectory: true) }
    public static var logsDir: URL { supportDir.appendingPathComponent("logs", isDirectory: true) }
    public static var settingsFile: URL { supportDir.appendingPathComponent("settings.json") }
    public static var databaseURL: URL { supportDir.appendingPathComponent("goftar.sqlite") }
    public static var updateCacheFile: URL { updatesDir.appendingPathComponent("model-updates.json") }
    public static var vadPath: URL { modelsDir.appendingPathComponent("silero_vad.onnx") }
    public static var paraPath: URL { modelsDir.appendingPathComponent("tinypar.tpar") }
    public static var lidPath: URL { modelsDir.appendingPathComponent("tinylid.bin") }

    public static func modelPath(_ id: String) -> URL { modelsDir.appendingPathComponent("\(id).tzf") }
    public static func modelMetaPath(_ id: String) -> URL { modelsDir.appendingPathComponent("\(id).json") }
    public static func backupPath(_ id: String) -> URL { backupsDir.appendingPathComponent("\(id).previous.tzf") }
    public static func backupMetaPath(_ id: String) -> URL { backupsDir.appendingPathComponent("\(id).previous.json") }

    public static func ensure() throws {
        for dir in [supportDir, modelsDir, backupsDir, stagingDir, projectsDir, mediaDir, updatesDir, logsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public static func directorySize(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }
}

// MARK: - Resource loading

public enum ResourceLoader {
    /// Finds a JSON/text resource in either an assembled app bundle (Resources/) or the SwiftPM resource bundle.
    public static func url(forResource name: String, withExtension ext: String? = nil) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL {
            candidates.append(r.appendingPathComponent(name + (ext.map { ".\($0)" } ?? "")))
            candidates.append(r.appendingPathComponent("Resources/" + name + (ext.map { ".\($0)" } ?? "")))
        }
        // The generated Bundle.module accessor can fall back to the build machine
        // or trap when its SwiftPM directory is absent on a standalone Mac.
        if Bundle.main.bundleURL.pathExtension == "app" {
            return candidates.first { fm.fileExists(atPath: $0.path) }
        }
        #if SWIFT_PACKAGE
        if let r = Bundle.module.resourceURL {
            candidates.append(r.appendingPathComponent(name + (ext.map { ".\($0)" } ?? "")))
            candidates.append(r.appendingPathComponent("Resources/" + name + (ext.map { ".\($0)" } ?? "")))
        }
        #endif
        if let r = Bundle(for: BundleToken.self).resourceURL {
            candidates.append(r.appendingPathComponent(name + (ext.map { ".\($0)" } ?? "")))
            candidates.append(r.appendingPathComponent("Resources/" + name + (ext.map { ".\($0)" } ?? "")))
        }
        // Development fallbacks next to the source tree, only used by command line tools run from the repository.
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("Sources/GoftarKit/Resources/" + name + (ext.map { ".\($0)" } ?? "")))
        candidates.append(cwd.appendingPathComponent("native/Sources/GoftarKit/Resources/" + name + (ext.map { ".\($0)" } ?? "")))
        candidates.append(cwd.appendingPathComponent("native/Resources/" + name + (ext.map { ".\($0)" } ?? "")))
        for c in candidates where fm.fileExists(atPath: c.path) { return c }
        return nil
    }
    public static func data(forResource name: String, withExtension ext: String? = nil) -> Data? {
        guard let u = url(forResource: name, withExtension: ext) else { return nil }
        return try? Data(contentsOf: u)
    }
}

private final class BundleToken {}

// MARK: - Localisation

public enum UILanguage: String, Codable, CaseIterable, Sendable {
    case en, fa

    public var isRTL: Bool { self == .fa }
    public var localeIdentifier: String { self == .fa ? "fa-IR" : "en-US" }
    public var displayName: String { self == .fa ? "فارسی" : "English" }
}

public final class L10n: @unchecked Sendable {
    public static let shared = L10n()
    private var tables: [String: [String: String]] = [:]
    private var current: UILanguage = .en

    private init() {
        if let data = ResourceLoader.data(forResource: "Localizable", withExtension: "json"),
           let raw = try? JSONSerialization.jsonObject(with: data) as? [String: [String: String]] {
            tables = raw
        }
    }

    public func setLanguage(_ lang: UILanguage) { current = lang }
    public var language: UILanguage { current }

    /// Looks up a key in the active table, falling back to English and then to the key itself.
    public func string(_ key: String, _ lang: UILanguage? = nil) -> String {
        let l = lang ?? current
        if let v = tables[l.rawValue]?[key] { return v }
        if let v = tables["en"]?[key] { return v }
        return key
    }

    public func format(_ key: String, _ args: [String: String], _ lang: UILanguage? = nil) -> String {
        var s = string(key, lang)
        for (k, v) in args { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
        return s
    }

    public func has(_ key: String) -> Bool { tables[current.rawValue]?[key] != nil || tables["en"]?[key] != nil }

    public var languageCount: (en: Int, fa: Int) { (tables["en"]?.count ?? 0, tables["fa"]?.count ?? 0) }
}

public func tr(_ key: String, _ args: [String: String] = [:]) -> String {
    let s = L10n.shared.format(key, args)
    if args.isEmpty { return s }
    var out = s
    for (k, v) in args { out = out.replacingOccurrences(of: "{\(k)}", with: v) }
    return out
}

// MARK: - Settings

public enum ThemeMode: String, Codable, CaseIterable, Sendable {
    case system, light, dark
}

public enum ExportFormat: String, Codable, CaseIterable, Sendable {
    case txt, md, json, csv, srt, vtt, sbv

    public var fileExtension: String { rawValue }
    public var titleKey: String { "studio.fmt.\(rawValue)" }
}

public enum AccentChoice: String, Codable, CaseIterable, Sendable {
    case blue, graphite, green, pink, amber, ink
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var schema: Int = 1
    public var theme: ThemeMode = .system
    public var uiLanguage: UILanguage = .en
    public var accent: AccentChoice = .blue
    public var reduceMotion: Bool = false
    public var increaseContrast: Bool = false
    public var preferredLanguages: [String] = ["fa", "en"]
    public var defaultQuality: QualityMode = .balanced
    /// Optional keys keep existing preferences readable. Older builds shared
    /// the default file quality with Live Recording.
    public var recordingQuality: QualityMode?
    public var recordingLanguage: String?
    public var startScreen: String?
    public var autoDetectLanguage: Bool = true
    public var persianDigits: Bool = false
    public var normalizePersianDisplay: Bool = false
    public var editorFontSize: Double = 16
    public var showTimestamps: Bool = true
    public var markEdits: Bool = true
    public var autosave: Bool = true
    public var useThreads: Bool = true
    public var keepModelLoaded: Bool = true
    public var maxLoadedModels: Int = 2
    public var liveLowCpu: Bool = false
    public var liveRefine: Bool = true
    public var keepSourceMedia: Bool = true
    public var maxChars: Int = 42
    public var maxLines: Int = 2
    public var maxDuration: Double = 7
    public var minDuration: Double = 0.8
    public var cueHold: Double = 0.35
    public var defaultExportFormat: ExportFormat = .srt
    public var exportTimestamps: Bool = false
    public var exportSpeakers: Bool = false
    public var exportOriginal: Bool = false
    public var exportWords: Bool = false
    public var lastModel: String = "fa"
    /// Optional so settings files written before Phase Three still decode with defaults.
    public var inputDeviceUID: String? = nil

    public init() {}

    public var cueSettings: CueSettings {
        get { CueSettings(maxChars: maxChars, maxLines: maxLines, maxDuration: maxDuration, minDuration: minDuration, hold: cueHold) }
        set { maxChars = newValue.maxChars; maxLines = newValue.maxLines; maxDuration = newValue.maxDuration; minDuration = newValue.minDuration; cueHold = newValue.hold }
    }
}

public final class SettingsStore: @unchecked Sendable {
    public static let shared = SettingsStore()
    private let queue = DispatchQueue(label: "goftar.settings")
    private var cached: AppSettings

    private init() {
        if let data = try? Data(contentsOf: AppPaths.settingsFile),
           let s = try? JSONDecoder().decode(AppSettings.self, from: data) {
            cached = s
        } else {
            cached = AppSettings()
        }
    }

    public var current: AppSettings { queue.sync { cached } }

    @discardableResult
    public func update(_ mutate: (inout AppSettings) -> Void) -> AppSettings {
        queue.sync {
            mutate(&cached)
            saveLocked()
            return cached
        }
    }

    public func replace(_ settings: AppSettings) {
        queue.sync { cached = settings; saveLocked() }
    }

    private func saveLocked() {
        do {
            try AppPaths.ensure()
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(cached).write(to: AppPaths.settingsFile, options: .atomic)
        } catch {
            NSLog("GoftarKit: could not save settings: %@", String(describing: error))
        }
    }
}

public func persistedUIStateURL() -> URL { AppPaths.supportDir.appendingPathComponent("ui-state.json") }

public struct PersistedUIState: Codable, Sendable {
    public var sidebarCollapsed: Bool = false
    public var lastScreen: String = "live"
    public var selectedProjectId: String?
    public var sidebarWidth: Double? = nil
    public init() {}
}

public enum UIStateStore {
    public static func load() -> PersistedUIState {
        if let d = try? Data(contentsOf: persistedUIStateURL()), let s = try? JSONDecoder().decode(PersistedUIState.self, from: d) { return s }
        return PersistedUIState()
    }
    public static func save(_ s: PersistedUIState) {
        try? AppPaths.ensure()
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: persistedUIStateURL(), options: .atomic) }
    }
}

/// True when the text contains Arabic/Hebrew script characters (used to lay out live transcript
/// paragraphs by their content direction even when the interface language is English).
public func containsRightToLeftCharacters(_ text: String) -> Bool {
    for scalar in text.unicodeScalars {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
        default: continue
        }
    }
    return false
}
