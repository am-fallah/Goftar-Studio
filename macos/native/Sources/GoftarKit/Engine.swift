// Model ownership, live sessions and TinyLID run on the engine queue. Each file
// session runs on the serial file queue so a long import cannot stall recording.
// tinyasr.h permits independent sessions on a shared model with a fixed parallel hook.
import Foundation
import Darwin

public struct EngineError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    public init() {}
    public func cancel() { lock.lock(); flag = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

public struct FileTranscriptionResult: Sendable {
    public var words: [AsrWord]
    public var segments: [Segment]
    public var language: String
    public var audioSec: Double
    public var elapsedMs: Double
    public var rtf: Double
    public var firstResultMs: Double?
    public var modelLoadMs: Double?
    public var peakFootprintBytes: UInt64
}

public struct LoadedModelInfo: Sendable {
    public var id: String
    public var loadMs: Double
    public var languages: [String]
    public var chunkMs: UInt32
    public var threads: UInt32
    public var paraError: String?
    public var evicted: [String]
}

public enum SystemInfo {
    /// Performance cores (`hw.perflevel0.physicalcpu`), falling back to all cores.
    public static var performanceCores: UInt32 {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &value, &size, nil, 0) == 0, value > 0 { return UInt32(value) }
        return UInt32(max(1, ProcessInfo.processInfo.activeProcessorCount))
    }
    public static var physicalCores: Int { ProcessInfo.processInfo.processorCount }
    public static var activeCores: Int { ProcessInfo.processInfo.activeProcessorCount }
    public static var memoryBytes: UInt64 { ProcessInfo.processInfo.physicalMemory }
    public static var machine: String {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &value, &size, nil, 0) == 0, value > 0 { return "Apple Silicon" }
        return "Mac"
    }
    public static func peakFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }
}

public final class AsrEngine: @unchecked Sendable {
    public static let shared = AsrEngine()
    private let queue = DispatchQueue(label: "goftar.engine", qos: .userInitiated)
    private let fileQueue = DispatchQueue(label: "goftar.engine.file", qos: .userInitiated)
    private var models: [String: TinyASRModel] = [:]
    private var lastUsed: [String: UInt64] = [:]
    private var tick: UInt64 = 0
    private var activeLive: TinyLiveSession?
    private var liveModelId: String?
    private var lid: TinyLID?
    private let cancelLock = NSLock()
    private var currentToken: CancelToken?
    private var fileModelId: String?

    private func inUse(_ id: String) -> Bool { id == liveModelId || id == fileModelId }

    public init() {}

    public var chunkSamples: Int { 80_000 }

    private var threadsFromSettings: UInt32 {
        SettingsStore.shared.current.useThreads ? max(1, SystemInfo.performanceCores) : 1
    }

    private func evictIfNeeded(keeping id: String) {
        let limit = max(1, SettingsStore.shared.current.maxLoadedModels)
        while models.count > limit {
            let candidates = models.keys.filter { $0 != id && !inUse($0) }.sorted { (lastUsed[$0] ?? 0) < (lastUsed[$1] ?? 0) }
            guard let victim = candidates.first, let m = models.removeValue(forKey: victim) else { break }
            m.free()
            lastUsed.removeValue(forKey: victim)
        }
    }

    /// Loads a pack if it is not already in the LRU cache. Must be called on `queue`.
    private func modelLocked(id: String) throws -> (TinyASRModel, Bool) {
        tick += 1
        if let m = models[id] {
            lastUsed[id] = tick
            // The upstream hook can be changed only while the pack is idle.
            if !inUse(id), m.threads != threadsFromSettings { m.setThreads(threadsFromSettings) }
            return (m, false)
        }
        let path = AppPaths.modelPath(id)
        guard FileManager.default.fileExists(atPath: path.path) else { throw EngineError("The language pack \(id) is not installed.") }
        let vad = AppPaths.vadPath.path
        let para = FileManager.default.fileExists(atPath: AppPaths.paraPath.path) ? AppPaths.paraPath.path : nil
        let m = try TinyASRModel(asrPath: path.path, vadPath: vad, paraPath: para, threads: threadsFromSettings, useGCD: true)
        models[id] = m
        lastUsed[id] = tick
        evictIfNeeded(keeping: id)
        return (m, true)
    }

    public func loadModel(_ id: String) async throws -> LoadedModelInfo {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<LoadedModelInfo, Error>) in
            queue.async {
                do {
                    let before = Set(self.models.keys)
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    let (m, loaded) = try self.modelLocked(id: id)
                    let ms = loaded ? Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0 : 0
                    let evicted = before.subtracting(self.models.keys)
                    cont.resume(returning: LoadedModelInfo(id: id, loadMs: ms, languages: m.languages, chunkMs: m.chunkMs, threads: m.threads, paraError: m.paraError, evicted: Array(evicted)))
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    public func unloadModel(_ id: String) async { await unload(id) }
    public func unloadAll() async { await unload(nil) }

    private func unload(_ id: String?) async {
        // Explicit unloading waits for file ownership to end. Only fileQueue
        // ever waits for queue, so live pushes can keep using queue throughout.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            fileQueue.async {
                self.queue.sync {
                    if id == nil || self.liveModelId == id {
                        self.activeLive?.free()
                        self.activeLive = nil
                        self.liveModelId = nil
                    }
                    for key in Array(self.models.keys) where id == nil || id == key {
                        self.models.removeValue(forKey: key)?.free()
                        self.lastUsed.removeValue(forKey: key)
                    }
                    if id == nil { self.lid?.free(); self.lid = nil }
                }
                cont.resume()
            }
        }
    }

    public func loadedModelIDs() -> [String] { queue.sync { Array(models.keys) } }

    /// The UI can request eviction while a file job or live session owns a model.
    /// Keep packs with a live session or an active file session.
    public func trimIdleModels() async -> [String] {
        await withCheckedContinuation { continuation in
            queue.async {
                let preferences = SettingsStore.shared.current
                if preferences.keepModelLoaded {
                    if let newest = self.lastUsed.max(by: { $0.value < $1.value })?.key {
                        self.evictIfNeeded(keeping: self.liveModelId ?? newest)
                    }
                } else {
                    for key in Array(self.models.keys) where !self.inUse(key) {
                        self.models.removeValue(forKey: key)?.free()
                        self.lastUsed.removeValue(forKey: key)
                    }
                }
                continuation.resume(returning: Array(self.models.keys))
            }
        }
    }

    public func cancelCurrentTranscription() {
        cancelLock.lock(); currentToken?.cancel(); cancelLock.unlock()
    }

    /// File transcription with TinyASR's file API. PCM must be 16 kHz mono float. Calls `progress` with 0...1 and
    /// decoded position in seconds on the file queue (hop from the callback to the main queue for UI).
    public func transcribeFile(modelId: String, language: String, beam: UInt32, hints: String? = nil, pcm: [Float], progress: (@Sendable (Double, Double) -> Void)? = nil) async throws -> FileTranscriptionResult {
        try await transcribeFile(modelId: modelId, language: language, beam: beam, hints: hints,
                                 source: PCMSource(samples: pcm), progress: progress)
    }

    private func register(_ token: CancelToken) {
        cancelLock.lock(); currentToken = token; cancelLock.unlock()
    }

    public func transcribeFile(modelId: String, language: String, beam: UInt32, hints: String? = nil,
                               source pcm: PCMSource, token: CancelToken = CancelToken(),
                               progress: (@Sendable (Double, Double) -> Void)? = nil) async throws -> FileTranscriptionResult {
        register(token)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<FileTranscriptionResult, Error>) in
            fileQueue.async {
                let t0 = DispatchTime.now().uptimeNanoseconds
                var firstMs: Double? = nil
                var loadMs: Double? = nil
                // Finish all cleanup before resuming the caller. A subsequent
                // trim or cancellation must see the final ownership state.
                let outcome = Result<FileTranscriptionResult, Error> {
                    if token.isCancelled { throw CancellationError() }
                    let file = try self.queue.sync {
                        let (model, loaded) = try self.modelLocked(id: modelId)
                        if loaded { loadMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000 }
                        let session = try TinyFileSession(model: model, lang: language, beam: beam, hints: hints)
                        self.fileModelId = modelId
                        return session
                    }
                    defer {
                        file.free()
                        self.queue.sync { self.fileModelId = nil }
                    }
                    var words: [AsrWord] = []
                    let total = Double(pcm.count) / 16_000.0
                    var offset = 0
                    let chunk = self.chunkSamples
                    while offset < pcm.count {
                        if token.isCancelled { throw CancellationError() }
                        let end = min(offset + chunk, pcm.count)
                        let pieces = file.push(try pcm.read(offset..<end))
                        if !pieces.isEmpty, firstMs == nil {
                            firstMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                        }
                        for p in pieces { words.append(contentsOf: p) }
                        offset = end
                        let fraction = total > 0 ? min(1, Double(file.position) / total) : 1
                        progress?(fraction, Double(file.position))
                    }
                    if token.isCancelled { throw CancellationError() }
                    let tail = file.finish()
                    if token.isCancelled { throw CancellationError() }
                    if !tail.isEmpty, firstMs == nil {
                        firstMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                    }
                    for p in tail { words.append(contentsOf: p) }
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                    progress?(1.0, total)
                    let segments = segmentsFromWords(words)
                    return FileTranscriptionResult(words: words, segments: segments, language: file.language, audioSec: total, elapsedMs: elapsed, rtf: total > 0 ? elapsed / 1000.0 / total : 0, firstResultMs: firstMs, modelLoadMs: loadMs, peakFootprintBytes: SystemInfo.peakFootprintBytes())
                }
                self.cancelLock.lock()
                if self.currentToken === token { self.currentToken = nil }
                self.cancelLock.unlock()
                cont.resume(with: outcome)
            }
        }
    }

    // MARK: Live sessions

    public func liveStart(modelId: String, language: String, beam: UInt32 = 2, lowCpu: Bool = false, hints: String? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            queue.async {
                do {
                    let (model, _) = try self.modelLocked(id: modelId)
                    if let old = self.activeLive { old.free(); self.activeLive = nil; self.liveModelId = nil }
                    let s = try TinyLiveSession(model: model, lang: language, beam: beam, lowCpu: lowCpu, hints: hints)
                    self.activeLive = s
                    self.liveModelId = modelId
                    cont.resume(returning: s.language)
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    public func livePush(_ pcm: [Float]) async throws -> [LiveEvent] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[LiveEvent], Error>) in
            queue.async {
                guard let s = self.activeLive else { cont.resume(returning: []); return }
                cont.resume(returning: s.push(pcm))
            }
        }
    }

    /// Read at most one second from the recording on the recognition queue.
    public func livePush(source: PCMSource, range: Range<Int>) async throws -> [LiveEvent] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[LiveEvent], Error>) in
            queue.async {
                do {
                    guard let session = self.activeLive, !range.isEmpty, range.count <= 16_000 else {
                        throw AudioError.invalidMedia
                    }
                    let samples = try source.read(range)
                    cont.resume(returning: session.push(samples))
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    public func liveFinish() async throws -> [LiveEvent] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[LiveEvent], Error>) in
            queue.async {
                guard let s = self.activeLive else { cont.resume(returning: []); return }
                let events = s.finish()
                s.free(); self.activeLive = nil; self.liveModelId = nil
                cont.resume(returning: events)
            }
        }
    }

    public func liveCancel() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                if let s = self.activeLive { s.free(); self.activeLive = nil; self.liveModelId = nil }
                cont.resume()
            }
        }
    }

    /// Applies live events to a word list: commit appends, replace substitutes everything, partial updates the tail preview.
    public static func applyLiveEvents(_ events: [LiveEvent], committed: inout [AsrWord], partial: inout [AsrWord]) -> Bool {
        var final = false
        for ev in events {
            if ev.type == "commit", let w = ev.words { committed.append(contentsOf: w); partial = [] }
            else if ev.type == "replace", let w = ev.words { committed = w; partial = [] }
            else if ev.type == "partial" { partial = (ev.open ?? []) + (ev.tail ?? []) }
            else if ev.type == "eou" { final = true }
        }
        return final
    }

    // MARK: TinyLID

    private func lidLocked() throws -> TinyLID {
        if let l = lid { return l }
        let path = AppPaths.lidPath.path
        guard FileManager.default.fileExists(atPath: path) else { throw EngineError("The TinyLID language detector file is not installed.") }
        let l = try TinyLID(modelPath: path, vadPath: AppPaths.vadPath.path, threads: threadsFromSettings)
        lid = l
        return l
    }

    /// Detects the spoken language among `candidates` (comma separated codes, nil = every class TinyLID knows).
    public func detectLanguage(pcm: [Float], candidates: String? = nil) async throws -> LanguagePrediction? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<LanguagePrediction?, Error>) in
            queue.async {
                do {
                    let l = try self.lidLocked()
                    if let candidates = candidates, !candidates.isEmpty {
                        cont.resume(returning: l.detect(pcm, candidates: candidates))
                    } else {
                        cont.resume(returning: l.predict(pcm).first)
                    }
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    public func lidLanguageCodes() -> [String] { queue.sync { (try? lidLocked().languages) ?? [] } }

    /// Runs Silero VAD through TinyLID and returns speech-only samples (used by diagnostics and tests).
    public func speechOnly(pcm: [Float]) async throws -> [Float] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[Float], Error>) in
            queue.async {
                do { cont.resume(returning: try self.lidLocked().speech(pcm)) } catch { cont.resume(throwing: error) }
            }
        }
    }
}

public func languageCandidates(for modelId: String, preferred: [String] = []) -> String {
    let catalog = Catalog.shared.model(modelId)?.langs.map { $0.code } ?? []
    // Allow TinyLID to choose among every installed pack's languages, like the Web 2.0 release.
    var codes = catalog
    let installed = ModelStore.shared.installedModels()
    let preferredOrder = ["fa", "en", "ru", "uk", "ar", "tr", "de", "fr", "es", "it", "pt"]
    let ordered = installed.sorted { a, b in
        let ia = preferredOrder.firstIndex(where: { a.id == $0 || a.id.hasPrefix($0 + "-") }) ?? Int.max
        let ib = preferredOrder.firstIndex(where: { b.id == $0 || b.id.hasPrefix($0 + "-") }) ?? Int.max
        return ia < ib
    }
    for inst in ordered {
        if let langs = Catalog.shared.model(inst.id)?.langs { for l in langs where !codes.contains(l.code) { codes.append(l.code) } }
    }
    let available = Set(installed.flatMap { $0.model?.langs.map(\.code) ?? [] })
    let all = codes.filter { available.contains($0) }
    let chosen = all.filter { preferred.contains($0) }
    return (chosen.isEmpty ? all : chosen).joined(separator: ",")
}
