// Language-pack catalogue, filesystem model store and official upstream updates.
// Installs are staged, SHA-256 verified, checked against the bundled runtime (TZF version and a real load),
// activated atomically and keep one previous working copy for rollback. Network access happens only in
// checkForUpdates() and downloadUpdate(), both triggered explicitly by the user.
import Foundation
import CryptoKit
import CTinyASR

public struct CatalogLang: Codable, Hashable, Sendable {
    public var code: String
    public var en: String
    public var native: String
    public var rtl: Bool
}

public struct CatalogModel: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var file: String
    public var gzFile: String
    public var index: Int
    public var nameEn: String
    public var nameNative: String
    public var gzBytes: Int
    public var rawBytes: Int
    public var sha256: String
    public var chunkMs: Int
    public var featured: Int
    public var note: String?
    public var langs: [CatalogLang]
    public var upstreamGzSha256: String?
    public var upstreamGzBytes: Int?
}

public struct HelperAsset: Codable, Hashable, Sendable {
    public var gzFile: String
    public var rawSha256: String
    public var gzSha256: String
}

public struct UpstreamInfo: Codable, Hashable, Sendable {
    public var name: String?
    public var hfRepo: String
    public var hfRevision: String
    public var runtime: String?
    public var url: String?
}

public struct Catalog: Codable, Sendable {
    public var generatedFrom: String
    public var upstream: UpstreamInfo
    public var pinnedRevision: String
    public var helperAssets: [String: HelperAsset]
    public var models: [CatalogModel]

    public static let shared: Catalog = {
        guard let data = ResourceLoader.data(forResource: "catalog", withExtension: "json"),
              let c = try? JSONDecoder().decode(Catalog.self, from: data) else {
            fatalError("GoftarKit: catalog.json is missing from the app resources")
        }
        return c
    }()

    public func model(_ id: String) -> CatalogModel? { models.first { $0.id == id } }
}

// MARK: - Errors and hashing

public enum ModelStoreError: Error, LocalizedError, Sendable {
    case unknownPack(String)
    case sourceNotFound(String)
    case hashMismatch(expected: String, actual: String)
    case incompatible(String)
    case loadFailed(String)
    case missingBackup(String)
    case http(Int)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unknownPack(let id): return "The language pack \"\(id)\" is not in the TinyASR catalogue."
        case .sourceNotFound(let name): return "The bundled engine file \(name) could not be found."
        case .hashMismatch(let e, let a): return "Checksum mismatch. Expected \(e.prefix(16))…, got \(a.prefix(16))…."
        case .incompatible(let why): return "The language pack is not compatible with this version of the engine: \(why)"
        case .loadFailed(let why): return "The engine could not load the language pack: \(why)"
        case .missingBackup(let id): return "There is no previous version of \(id) to roll back to."
        case .http(let code): return "The model source returned HTTP \(code)."
        case .badResponse(let why): return why
        }
    }
}

public enum Hashing {
    public static func sha256(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    public static func sha256(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        // A Swift concurrency worker may outlive several successive model
        // checks. Release bridged NSData after each chunk, including during setup.
        while true {
            let atEnd = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return true }
                hasher.update(data: chunk)
                return false
            }
            if atEnd { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Model metadata

public enum ModelSourceKind: String, Codable, Sendable {
    case bundled, downloaded, imported
}

public struct ModelMeta: Codable, Sendable {
    public var id: String
    public var file: String
    public var sha256: String
    public var rawBytes: Int
    public var tzfVersion: Int
    public var source: ModelSourceKind
    public var installedAt: Date
    public var upstreamRevision: String?
    public var upstreamGzSha256: String?
    public var upstreamGzBytes: Int?
    public var catalogVerified: Bool

    public init(id: String, file: String, sha256: String, rawBytes: Int, tzfVersion: Int, source: ModelSourceKind, installedAt: Date = Date(), upstreamRevision: String? = nil, upstreamGzSha256: String? = nil, upstreamGzBytes: Int? = nil, catalogVerified: Bool) {
        self.id = id
        self.file = file
        self.sha256 = sha256
        self.rawBytes = rawBytes
        self.tzfVersion = tzfVersion
        self.source = source
        self.installedAt = installedAt
        self.upstreamRevision = upstreamRevision
        self.upstreamGzSha256 = upstreamGzSha256
        self.upstreamGzBytes = upstreamGzBytes
        self.catalogVerified = catalogVerified
    }
}

public struct InstalledModel: Codable, Identifiable, Sendable {
    public var id: String
    public var meta: ModelMeta
    public var hasBackup: Bool
    public var backupMeta: ModelMeta?
    public var fileBytes: Int64

    public var model: CatalogModel? { Catalog.shared.model(id) }
}

public struct UpstreamPack: Codable, Hashable, Sendable {
    public var id: String
    public var file: String
    public var gzSha256: String
    public var gzBytes: Int
}

public struct UpdateRelease: Codable, Hashable, Sendable {
    public var revision: String
    public var lastModified: String?
    public var commitTitle: String?
    public var commitDate: String?
}

public struct UpdateCache: Codable, Sendable {
    public var checkedAt: Date
    public var release: UpdateRelease
    public var packs: [String: UpstreamPack]
}

public enum UpdateState: String, Sendable {
    case local, upToDate, updateAvailable, requiresAppUpdate
}

public struct ModelUpdateStatus: Sendable {
    public var modelId: String
    public var state: UpdateState
    public var installedRevision: String?
    public var installedGzSha256: String?
    public var latestRevision: String?
    public var latestGzSha256: String?
    public var latestGzBytes: Int?
    public var requiredTzfVersion: Int?
}

public enum InstallStage: String, Sendable {
    case downloading, verifying, decompressing, validating, activating, done
}

public protocol ModelStoreProgress: AnyObject, Sendable {
    func report(_ stage: InstallStage, _ fraction: Double, _ detail: String)
}

public final class ClosureProgress: ModelStoreProgress, @unchecked Sendable {
    private let handler: @Sendable (InstallStage, Double, String) -> Void
    public init(_ handler: @escaping @Sendable (InstallStage, Double, String) -> Void) { self.handler = handler }
    public func report(_ stage: InstallStage, _ fraction: Double, _ detail: String) { handler(stage, fraction, detail) }
}

// MARK: - Store

public final class ModelStore: @unchecked Sendable {
    public static let shared = ModelStore()
    public static let maxTZFVersion = 7
    private let fm = FileManager.default

    public init() {}

    // MARK: Paths

    /// Places the app may find bundled compressed engine files: app resources, SwiftPM bundle, or the vendor tree for dev builds.
    private func bundledGzURL(_ name: String) -> URL? {
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL {
            candidates.append(r.appendingPathComponent("Models/\(name)"))
            candidates.append(r.appendingPathComponent(name))
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            return candidates.first { fm.fileExists(atPath: $0.path) }
        }
        if let r = ResourceLoader.url(forResource: "catalog", withExtension: "json")?.deletingLastPathComponent() {
            candidates.append(r.appendingPathComponent("Models/\(name)"))
            candidates.append(r.deletingLastPathComponent().appendingPathComponent("Resources/Models/\(name)"))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("vendor/tinyasr-src/models/\(name)"))
        candidates.append(cwd.appendingPathComponent("native/Resources/Models/\(name)"))
        candidates.append(cwd.appendingPathComponent("../vendor/tinyasr-src/models/\(name)"))
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    // MARK: Provisioning

    /// Decompresses helper assets (Silero VAD, TinyPAR, TinyLID) and the bundled language packs on first launch.
    /// Existing recorded packs are left in place. Returns installed pack IDs.
    @discardableResult
    public func provisionBundledIfNeeded(progress: ModelStoreProgress? = nil) throws -> [String] {
        try AppPaths.ensure()
        // Helper files are needed before any pack can be runtime-validated.
        try provisionHelper("silero_vad.onnx", progress: progress)
        try provisionHelper("tinypar.tpar", progress: progress)
        try provisionHelper("tinylid.bin", progress: progress)
        var installed: [String] = []
        for id in ["fa", "en-ru-uk"] {
            // A newer manual download or an imported pack may have a different
            // checksum from the bundle. First launch must never downgrade it.
            if let meta = readMeta(id), meta.id == id, fm.fileExists(atPath: AppPaths.modelPath(id).path) {
                installed.append(id)
                continue
            }
            if fm.fileExists(atPath: AppPaths.modelPath(id).path) {
                throw ModelStoreError.incompatible("missing metadata for \(id). Import the existing file to verify it.")
            }
            if let url = bundledGzURL("\(id).tzf.gz") {
                try installFromGzip(id: id, gzURL: url, source: .bundled, gzSha: nil, gzBytes: nil, upstreamRevision: Catalog.shared.pinnedRevision, progress: progress)
                installed.append(id)
            } else {
                throw ModelStoreError.sourceNotFound("\(id).tzf.gz")
            }
        }
        return installed
    }

    private func provisionHelper(_ name: String, progress: ModelStoreProgress?) throws {
        let dest = AppPaths.modelsDir.appendingPathComponent(name)
        let expected = Catalog.shared.helperAssets[name]?.rawSha256
        if fm.fileExists(atPath: dest.path), let expected = expected, (try? Hashing.sha256(fileAt: dest)) == expected { return }
        guard let asset = Catalog.shared.helperAssets[name], let gz = bundledGzURL(asset.gzFile) else {
            if fm.fileExists(atPath: dest.path) { return }
            throw ModelStoreError.sourceNotFound(name)
        }
        let staged = AppPaths.stagingDir.appendingPathComponent("\(name).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: staged) }
        progress?.report(.decompressing, 0.3, name)
        let rc = gz.path.withCString { s in staged.path.withCString { d in goftar_gunzip_file(s, d) } }
        guard rc == 0 else { throw ModelStoreError.incompatible("could not decompress \(asset.gzFile)") }
        let actual = try Hashing.sha256(fileAt: staged)
        guard actual == asset.rawSha256 else {
            try? fm.removeItem(at: staged)
            throw ModelStoreError.hashMismatch(expected: asset.rawSha256, actual: actual)
        }
        guard rename(staged.path, dest.path) == 0 else {
            throw ModelStoreError.loadFailed(String(cString: strerror(errno)))
        }
    }

    // MARK: Reading state

    public func readMeta(_ id: String) -> ModelMeta? {
        guard let data = try? Data(contentsOf: AppPaths.modelMetaPath(id)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ModelMeta.self, from: data)
    }

    public func writeMeta(_ meta: ModelMeta) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(meta).write(to: AppPaths.modelMetaPath(meta.id), options: .atomic)
    }

    public func backupMeta(_ id: String) -> ModelMeta? {
        guard let data = try? Data(contentsOf: AppPaths.backupMetaPath(id)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ModelMeta.self, from: data)
    }

    public func installedModels() -> [InstalledModel] {
        var out: [InstalledModel] = []
        for m in Catalog.shared.models {
            let path = AppPaths.modelPath(m.id)
            guard fm.fileExists(atPath: path.path), let meta = readMeta(m.id) else { continue }
            let backupFile = AppPaths.backupPath(m.id)
            let size = (try? fm.attributesOfItem(atPath: path.path)[.size] as? NSNumber)?.int64Value ?? 0
            out.append(InstalledModel(id: m.id, meta: meta, hasBackup: fm.fileExists(atPath: backupFile.path) && backupMeta(m.id)?.id == m.id, backupMeta: backupMeta(m.id), fileBytes: size))
        }
        return out
    }

    public func installedModel(_ id: String) -> InstalledModel? {
        guard fm.fileExists(atPath: AppPaths.modelPath(id).path), let meta = readMeta(id) else { return nil }
        return InstalledModel(id: id, meta: meta, hasBackup: fm.fileExists(atPath: AppPaths.backupPath(id).path) && backupMeta(id)?.id == id, backupMeta: backupMeta(id), fileBytes: (try? fm.attributesOfItem(atPath: AppPaths.modelPath(id).path)[.size] as? NSNumber)?.int64Value ?? 0)
    }

    public func helpersReady() -> Bool {
        fm.fileExists(atPath: AppPaths.vadPath.path) && fm.fileExists(atPath: AppPaths.paraPath.path) && fm.fileExists(atPath: AppPaths.lidPath.path)
    }

    // MARK: Verification

    public struct Verification: Sendable {
        public var id: String
        public var ok: Bool
        public var expected: String
        public var actual: String
        public var detail: String
    }

    /// Full check: SHA-256 against recorded metadata, catalogue checksum where applicable, TZF container version.
    public func verify(_ id: String) throws -> Verification {
        let path = AppPaths.modelPath(id)
        guard fm.fileExists(atPath: path.path), let meta = readMeta(id) else { throw ModelStoreError.unknownPack(id) }
        let actual = try Hashing.sha256(fileAt: path)
        let catalog = Catalog.shared.model(id)
        var expected = meta.sha256
        var detail = "Matches the installed record."
        if meta.catalogVerified, let c = catalog {
            expected = c.sha256
            detail = "Matches the pinned upstream checksum."
        }
        let tzf = Int(path.path.withCString { goftar_tzf_version($0) })
        guard actual == expected else { return Verification(id: id, ok: false, expected: expected, actual: actual, detail: "The file on disk differs from its recorded checksum.") }
        guard tzf >= 1, tzf <= ModelStore.maxTZFVersion else { return Verification(id: id, ok: false, expected: expected, actual: actual, detail: "TZF version \(tzf) is not supported.") }
        return Verification(id: id, ok: true, expected: expected, actual: actual, detail: detail + " TZF\(tzf).")
    }

    // MARK: Staged install

    /// Decompresses a gzip pack into staging, verifying the compressed identity when supplied, then installs the raw TZF.
    @discardableResult
    public func installFromGzip(id: String, gzURL: URL, source: ModelSourceKind, gzSha: String?, gzBytes: Int?, upstreamRevision: String?, progress: ModelStoreProgress? = nil) throws -> ModelMeta {
        try AppPaths.ensure()
        guard Catalog.shared.model(id) != nil else { throw ModelStoreError.unknownPack(id) }
        if let expectedGz = gzSha {
            let actualGz = try Hashing.sha256(fileAt: gzURL)
            guard actualGz == expectedGz else { throw ModelStoreError.hashMismatch(expected: expectedGz, actual: actualGz) }
        }
        let staged = AppPaths.stagingDir.appendingPathComponent("\(id).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: staged) }
        progress?.report(.decompressing, 0.5, "\(id).tzf")
        let rc = gzURL.path.withCString { s in staged.path.withCString { d in goftar_gunzip_file(s, d) } }
        guard rc == 0 else { throw ModelStoreError.incompatible("the gzip file could not be decompressed") }
        let gzHash = gzSha ?? (try? Hashing.sha256(fileAt: gzURL))
        let gzSize = gzBytes ?? ((try? fm.attributesOfItem(atPath: gzURL.path)[.size] as? Int) ?? nil)
        return try activateStaged(id: id, staged: staged, source: source, upstreamRevision: upstreamRevision, upstreamGzSha256: gzHash, upstreamGzBytes: gzSize, progress: progress)
    }

    /// Imports a local `.tzf` (or `.tzf.gz`) file for a known catalogue pack.
    @discardableResult
    public func importLocal(id: String, fileURL: URL, progress: ModelStoreProgress? = nil) throws -> ModelMeta {
        try AppPaths.ensure()
        guard Catalog.shared.model(id) != nil else { throw ModelStoreError.unknownPack(id) }
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue else { throw ModelStoreError.sourceNotFound(fileURL.lastPathComponent) }
        let lower = fileURL.lastPathComponent.lowercased()
        if lower.hasSuffix(".gz") {
            return try installFromGzip(id: id, gzURL: fileURL, source: .imported, gzSha: nil, gzBytes: nil, upstreamRevision: nil, progress: progress)
        }
        let staged = AppPaths.stagingDir.appendingPathComponent("\(id).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: staged) }
        try fm.copyItem(at: fileURL.resolvingSymlinksInPath(), to: staged)
        return try activateStaged(id: id, staged: staged, source: .imported, upstreamRevision: nil,
                                  upstreamGzSha256: nil, upstreamGzBytes: nil, progress: progress)
    }

    /// Validates a staged raw TZF, backs up the previous copy, activates atomically and records fresh metadata.
    @discardableResult
    public func activateStaged(id: String, staged: URL, source: ModelSourceKind, upstreamRevision: String?, upstreamGzSha256: String?, upstreamGzBytes: Int?, progress: ModelStoreProgress? = nil) throws -> ModelMeta {
        guard let catalog = Catalog.shared.model(id) else { throw ModelStoreError.unknownPack(id) }
        progress?.report(.verifying, 0.6, "SHA-256")
        let raw = try Hashing.sha256(fileAt: staged)
        let size = Int((try fm.attributesOfItem(atPath: staged.path)[.size] as? NSNumber)?.int64Value ?? 0)
        let tzf = Int(staged.path.withCString { goftar_tzf_version($0) })
        guard tzf >= 1, tzf <= ModelStore.maxTZFVersion else {
            throw ModelStoreError.incompatible("TZF container version \(tzf) is not supported by TinyASR API \(tinyASRLibraryVersion())")
        }
        let catalogVerified = raw == catalog.sha256
        if !catalogVerified && source == .bundled {
            throw ModelStoreError.hashMismatch(expected: catalog.sha256, actual: raw)
        }
        if !catalogVerified, let actual = Catalog.shared.models.first(where: { $0.sha256 == raw }) {
            throw ModelStoreError.incompatible("this pack contains \(actual.nameEn), not \(catalog.nameEn).")
        }
        // Runtime compatibility validation: the pinned C library must actually load the pack with the bundled VAD.
        progress?.report(.validating, 0.75, "TinyASR")
        do {
            let model = try TinyASRModel(asrPath: staged.path, vadPath: AppPaths.vadPath.path, paraPath: nil, threads: 1, useGCD: false)
            model.free()
        } catch {
            throw ModelStoreError.loadFailed(error.localizedDescription)
        }

        progress?.report(.activating, 0.9, id)
        let dest = AppPaths.modelPath(id)
        // Keep the last usable backup if the current file failed verification.
        if let old = readMeta(id), old.id == id, fm.fileExists(atPath: dest.path), try verify(id).ok {
            let backup = AppPaths.stagingDir.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: backup) }
            try fm.copyItem(at: dest, to: backup)
            try replace(backup, at: AppPaths.backupPath(id), record: old, sidecar: AppPaths.backupMetaPath(id))
        }
        let pinned = source == .imported && catalogVerified
        let meta = ModelMeta(id: id, file: catalog.file, sha256: raw, rawBytes: size, tzfVersion: tzf,
                             source: source, upstreamRevision: pinned ? Catalog.shared.pinnedRevision : upstreamRevision,
                             upstreamGzSha256: pinned ? catalog.upstreamGzSha256 : upstreamGzSha256,
                             upstreamGzBytes: pinned ? catalog.upstreamGzBytes : upstreamGzBytes, catalogVerified: catalogVerified)
        try replace(staged, at: dest, record: meta, sidecar: AppPaths.modelMetaPath(id))
        progress?.report(.done, 1.0, id)
        return meta
    }

    /// Keep a link to the original until the corresponding JSON has also
    /// committed. A failed sidecar write must not leave the new model active.
    private func replace(_ staged: URL, at destination: URL, record: ModelMeta, sidecar: URL) throws {
        let bytes = try encodeMeta(record)
        let previous = AppPaths.stagingDir.appendingPathComponent(UUID().uuidString)
        let restoring = fm.fileExists(atPath: destination.path)
        if restoring { try fm.linkItem(at: destination, to: previous) }
        guard rename(staged.path, destination.path) == 0 else {
            let reason = String(cString: strerror(errno))
            try? fm.removeItem(at: previous)
            throw ModelStoreError.loadFailed(reason)
        }
        do {
            try bytes.write(to: sidecar, options: .atomic)
            if restoring { try? fm.removeItem(at: previous) }
        } catch {
            if restoring {
                guard rename(previous.path, destination.path) == 0 else {
                    throw ModelStoreError.loadFailed("could not restore the previous file at \(previous.path)")
                }
            } else {
                try fm.removeItem(at: destination)
            }
            throw error
        }
    }

    private func encodeMeta(_ meta: ModelMeta) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(meta)
    }

    /// Restores the previous working copy saved by the last activation.
    @discardableResult
    public func rollback(_ id: String) throws -> ModelMeta {
        guard Catalog.shared.model(id) != nil else { throw ModelStoreError.unknownPack(id) }
        let bkp = AppPaths.backupPath(id)
        guard fm.fileExists(atPath: bkp.path), let old = backupMeta(id), old.id == id else {
            throw ModelStoreError.missingBackup(id)
        }
        let staged = AppPaths.stagingDir.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staged) }
        try fm.copyItem(at: bkp, to: staged)
        let digest = try Hashing.sha256(fileAt: staged)
        guard digest == old.sha256 else { throw ModelStoreError.hashMismatch(expected: old.sha256, actual: digest) }
        try replace(staged, at: AppPaths.modelPath(id), record: old, sidecar: AppPaths.modelMetaPath(id))
        try? fm.removeItem(at: bkp)
        try? fm.removeItem(at: AppPaths.backupMetaPath(id))
        return old
    }

    public func remove(_ id: String) throws {
        guard Catalog.shared.model(id) != nil else { throw ModelStoreError.unknownPack(id) }
        for file in [AppPaths.modelPath(id), AppPaths.modelMetaPath(id), AppPaths.backupPath(id), AppPaths.backupMetaPath(id)]
        where fm.fileExists(atPath: file.path) {
            try fm.removeItem(at: file)
        }
    }

    // MARK: Manual upstream updates

    public var upstreamAPI: String { "https://huggingface.co/api/models/\(Catalog.shared.upstream.hfRepo)" }
    public func upstreamDownloadURL(revision: String, file: String) -> URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let encRev = revision.addingPercentEncoding(withAllowedCharacters: allowed) ?? revision
        let encFile = file.addingPercentEncoding(withAllowedCharacters: allowed) ?? file
        return URL(string: "https://huggingface.co/\(Catalog.shared.upstream.hfRepo)/resolve/\(encRev)/models/\(encFile)")
    }

    public func loadUpdateCache() -> UpdateCache? {
        guard let data = try? Data(contentsOf: AppPaths.updateCacheFile) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(UpdateCache.self, from: data)
    }

    private func saveUpdateCache(_ cache: UpdateCache) {
        try? AppPaths.ensure()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(cache) { try? d.write(to: AppPaths.updateCacheFile, options: .atomic) }
    }

    private func fetchJSON(_ url: URL, timeout: TimeInterval = 25) async throws -> Any {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ModelStoreError.badResponse("The model source returned an unreadable response.") }
        guard (200..<300).contains(http.statusCode) else { throw ModelStoreError.http(http.statusCode) }
        return try JSONSerialization.jsonObject(with: data)
    }

    private static let hexSHA1 = try! NSRegularExpression(pattern: "^[0-9a-f]{40}$")
    private static let hexSHA256 = try! NSRegularExpression(pattern: "^[0-9a-f]{64}$")
    private func isHex(_ s: String, _ re: NSRegularExpression) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Asks Hugging Face for the current revision and per-pack Git LFS identity. Only called from an explicit user action.
    public func checkForUpdates() async throws -> UpdateCache {
        let info = try await fetchJSON(URL(string: upstreamAPI)!)
        guard let infoObj = info as? [String: Any], let revision = infoObj["sha"] as? String, isHex(revision, Self.hexSHA1) else {
            throw ModelStoreError.badResponse("Hugging Face did not report a valid repository revision.")
        }
        let release = UpdateRelease(revision: revision, lastModified: infoObj["lastModified"] as? String, commitTitle: nil, commitDate: nil)
        let tree = try await fetchJSON(URL(string: "\(upstreamAPI)/tree/\(revision)/models")!)
        guard let list = tree as? [[String: Any]] else { throw ModelStoreError.badResponse("The model source returned an unexpected file list.") }
        var packs: [String: UpstreamPack] = [:]
        for entry in list {
            guard (entry["type"] as? String) == "file", let path = entry["path"] as? String else { continue }
            let file = URL(fileURLWithPath: path).lastPathComponent
            guard path == "models/\(file)", file.hasSuffix(".tzf.gz") else { continue }
            let id = String(file.dropLast(".tzf.gz".count))
            guard Catalog.shared.model(id) != nil else { continue }
            guard let lfs = entry["lfs"] as? [String: Any], let oid = lfs["oid"] as? String, isHex(oid, Self.hexSHA256),
                  let size = entry["size"] as? Int, size > 0 else { continue }
            packs[id] = UpstreamPack(id: id, file: file, gzSha256: oid, gzBytes: size)
        }
        guard !packs.isEmpty else { throw ModelStoreError.badResponse("The model source did not list any TinyASR language packs.") }
        var releaseInfo = release
        if let commits = try? await fetchJSON(URL(string: "\(upstreamAPI)/commits/main?limit=1")!, timeout: 10) as? [[String: Any]],
           let first = commits.first {
            releaseInfo.commitTitle = first["title"] as? String
            releaseInfo.commitDate = first["date"] as? String
        }
        let cache = UpdateCache(checkedAt: Date(), release: releaseInfo, packs: packs)
        saveUpdateCache(cache)
        return cache
    }

    public func updateStatus(for installed: InstalledModel, cache: UpdateCache?) -> ModelUpdateStatus {
        let id = installed.id
        let catalog = Catalog.shared.model(id)
        let installedGz = installed.meta.upstreamGzSha256 ?? (installed.meta.catalogVerified ? catalog?.upstreamGzSha256 : nil)
        let installedRev = installed.meta.upstreamRevision ?? (installed.meta.catalogVerified ? Catalog.shared.pinnedRevision : nil)
        guard let cache = cache, let latest = cache.packs[id] else {
            return ModelUpdateStatus(modelId: id, state: .local, installedRevision: installedRev, installedGzSha256: installedGz, latestRevision: nil, latestGzSha256: nil, latestGzBytes: nil, requiredTzfVersion: nil)
        }
        let state: UpdateState
        // The bundled packs are the gzip files shipped in the upstream repository, while the release assets listed by
        // the update check are recompressed uploads of the same raw model. When the installed raw model matches the
        // pinned raw checksum and the latest release asset matches the pinned transport checksum, the content is
        // identical, so the pack is up to date even though the gzip bytes differ.
        let pinnedRawMatches = installed.meta.catalogVerified && installed.meta.sha256 == catalog?.sha256
        let latestIsPinned = catalog?.upstreamGzSha256 == latest.gzSha256
        if installedGz == latest.gzSha256 || (pinnedRawMatches && latestIsPinned) {
            state = .upToDate
        } else {
            // If a newer upstream pack needs a newer TZF container than this app reads, it is not installable here.
            state = .updateAvailable
        }
        return ModelUpdateStatus(modelId: id, state: state, installedRevision: installedRev, installedGzSha256: installedGz, latestRevision: cache.release.revision, latestGzSha256: latest.gzSha256, latestGzBytes: latest.gzBytes, requiredTzfVersion: nil)
    }

    /// Downloads the official pack for `id` at the cached revision, verifies compressed identity, decompresses,
    /// runtime-validates and activates with backup. Progress reports downloaded bytes for the first 45%, then stages.
    public func downloadUpdate(id: String, cache: UpdateCache, progress: ModelStoreProgress? = nil) async throws -> ModelMeta {
        guard let catalog = Catalog.shared.model(id), let pack = cache.packs[id], let url = upstreamDownloadURL(revision: cache.release.revision, file: pack.file) else {
            throw ModelStoreError.unknownPack(id)
        }
        try AppPaths.ensure()
        let gzTemp = AppPaths.stagingDir.appendingPathComponent("\(id).\(UUID().uuidString).tzf.gz")
        defer { try? fm.removeItem(at: gzTemp) }
        progress?.report(.downloading, 0.02, pack.file)
        let delegate = DownloadProgressDelegate { fraction in
            progress?.report(.downloading, 0.02 + 0.43 * fraction, pack.file)
        }
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (tempURL, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse else { throw ModelStoreError.badResponse("The download returned an unreadable response.") }
        guard (200..<300).contains(http.statusCode) else { throw ModelStoreError.http(http.statusCode) }
        try? fm.removeItem(at: gzTemp)
        try fm.moveItem(at: tempURL, to: gzTemp)
        let actualGz = try Hashing.sha256(fileAt: gzTemp)
        guard actualGz == pack.gzSha256 else { throw ModelStoreError.hashMismatch(expected: pack.gzSha256, actual: actualGz) }
        let gzSize = Int((try fm.attributesOfItem(atPath: gzTemp.path)[.size] as? NSNumber)?.int64Value ?? 0)
        guard gzSize == pack.gzBytes else { throw ModelStoreError.hashMismatch(expected: "\(pack.gzBytes) bytes", actual: "\(gzSize) bytes") }
        let staged = AppPaths.stagingDir.appendingPathComponent("\(id).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: staged) }
        progress?.report(.decompressing, 0.52, "\(catalog.file)")
        let rc = gzTemp.path.withCString { s in staged.path.withCString { d in goftar_gunzip_file(s, d) } }
        guard rc == 0 else { throw ModelStoreError.incompatible("the downloaded gzip file could not be decompressed") }
        return try activateStaged(id: id, staged: staged, source: .downloaded, upstreamRevision: cache.release.revision, upstreamGzSha256: pack.gzSha256, upstreamGzBytes: pack.gzBytes, progress: progress)
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    init(_ onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }
}
