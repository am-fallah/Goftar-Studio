// Low-level Swift wrapper around the pinned TinyASR C API (API version 10).
// One Swift object owns one C object; callers serialise access to an object (see Engine.swift).
import Foundation
import CTinyASR

public enum TinyASRError: Error, LocalizedError, Sendable {
    case apiMismatch(expected: UInt32, actual: UInt32)
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .apiMismatch(let expected, let actual):
            return "TinyASR API version mismatch: expected \(expected), library reports \(actual)."
        case .message(let text):
            return text
        }
    }
}

/// GCD trampoline passed to tinyasr_set_parallel_for / tinylid_set_parallel_for.
/// `dispatch_apply_f` semantics: the task receives (ctx, index) and the call returns when every task finished.
private func goftarGCDParallelFor(_ user: UnsafeMutableRawPointer?, _ n: Int, _ task: (@convention(c) (UnsafeMutableRawPointer?, Int) -> Void)?, _ ctx: UnsafeMutableRawPointer?) {
    guard let task = task else { return }
    if n <= 1 {
        if n == 1 { task(ctx, 0) }
        return
    }
    DispatchQueue.concurrentPerform(iterations: n) { index in
        task(ctx, index)
    }
}

/// Monotonic seconds for live sessions (uptime clock, unaffected by wall clock changes).
private func goftarMonotonicClock() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0
}

public let tinyASRExpectedAPIVersion: UInt32 = 10
public let tinyASRBeamFast: UInt32 = 1
public let tinyASRBeamBalanced: UInt32 = 2
public let tinyASRBeamAccurate: UInt32 = 4

public func tinyASRLibraryVersion() -> UInt32 {
    tinyasr_version()
}

private func errorText(_ buffer: [CChar]) -> String {
    let s = String(cString: buffer)
    return s.isEmpty ? "TinyASR reported an unspecified error." : s
}

// MARK: - Words and events

public struct AsrWord: Codable, Hashable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var join: Bool?

    public init(text: String, start: Double, end: Double, join: Bool? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.join = join
    }
}

public struct LiveEvent: Codable, Sendable {
    public var type: String
    public var words: [AsrWord]?
    public var open: [AsrWord]?
    public var tail: [AsrWord]?
    public var at: Double?
    public var p: Double?

    public var isCommit: Bool { type == "commit" }
    public var isReplace: Bool { type == "replace" }
    public var isPartial: Bool { type == "partial" }
    public var isEndOfTurn: Bool { type == "eou" }
}

// MARK: - Model

public final class TinyASRModel {
    public let handle: OpaquePointer
    public let languages: [String]
    public let chunkMs: UInt32
    public private(set) var threads: UInt32
    public let asrPath: String
    private var freed = false

    /// Loads a `.tzf` model and Silero VAD from disk, optionally attaches TinyPAR, and installs the GCD parallel hook.
    public init(asrPath: String, vadPath: String, paraPath: String?, threads: UInt32, useGCD: Bool = true) throws {
        let version = tinyasr_version()
        guard version == tinyASRExpectedAPIVersion else {
            throw TinyASRError.apiMismatch(expected: tinyASRExpectedAPIVersion, actual: version)
        }
        var err = [CChar](repeating: 0, count: 512)
        let loaded = asrPath.withCString { a in
            vadPath.withCString { v in
                tinyasr_load_file(a, v, &err, err.count)
            }
        }
        guard let model = loaded else {
            throw TinyASRError.message(errorText(err))
        }
        self.handle = model
        self.asrPath = asrPath

        let count = tinyasr_lang_count(model)
        var langs: [String] = []
        if count > 0 {
            for i in 0..<count {
                if let c = tinyasr_lang(model, i) {
                    langs.append(String(cString: c))
                }
            }
        }
        self.languages = langs
        self.chunkMs = tinyasr_chunk_ms(model)
        self.threads = max(1, threads)

        if useGCD {
            tinyasr_set_parallel_for(model, goftarGCDParallelFor, nil, max(1, threads))
        } else {
            tinyasr_set_threads(model, max(1, threads))
        }

        if let paraPath = paraPath {
            var perr = [CChar](repeating: 0, count: 512)
            let ok = paraPath.withCString { p in
                tinyasr_set_para_file(model, p, &perr, perr.count)
            }
            if ok == 0 {
                // Paragraphing is optional; the model still transcribes without it.
                NSLog("GoftarKit: paragraph model rejected: %@", errorText(perr))
                self.paraError = errorText(perr)
            } else {
                self.paraError = nil
            }
        } else {
            self.paraError = nil
        }
    }

    public let paraError: String?

    public func setThreads(_ n: UInt32) {
        threads = max(1, n)
        tinyasr_set_parallel_for(handle, goftarGCDParallelFor, nil, threads)
    }

    public func free() {
        guard !freed else { return }
        freed = true
        tinyasr_free(handle)
    }

    deinit {
        if !freed { tinyasr_free(handle) }
        freed = true
    }
}

// MARK: - File session

/// One file transcription. Not thread-safe; the owner serialises calls.
public final class TinyFileSession {
    private let handle: OpaquePointer
    private var freed = false

    public init(model: TinyASRModel, lang: String, beam: UInt32, hints: String? = nil) throws {
        var err = [CChar](repeating: 0, count: 512)
        let created: OpaquePointer? = lang.withCString { l in
            tinyasr_file_new(model.handle, l, beam, &err, err.count)
        }
        guard let f = created else {
            throw TinyASRError.message(errorText(err))
        }
        self.handle = f
        if let hints = hints?.trimmingCharacters(in: .whitespacesAndNewlines), !hints.isEmpty {
            hints.withCString { h in
                tinyasr_file_set_context(f, h, nil, nil, 0)
            }
        }
    }

    public var language: String {
        guard let p = tinyasr_file_lang(handle) else { return "" }
        return String(cString: p)
    }

    /// 0...1 of audio pushed so far (the C API reports the same value).
    public var progress: Float { tinyasr_file_progress(handle) }
    /// Decoded position in seconds.
    public var position: Float { tinyasr_file_position(handle) }

    private func drain() -> [[AsrWord]] {
        var pieces: [[AsrWord]] = []
        let decoder = JSONDecoder()
        while let raw = tinyasr_file_next(handle) {
            let text = String(cString: raw)
            guard !text.isEmpty, let data = text.data(using: .utf8) else { continue }
            if let words = try? decoder.decode([AsrWord].self, from: data) {
                pieces.append(words)
            }
        }
        return pieces
    }

    /// Pushes mono 16 kHz float samples and returns any pieces that became ready.
    public func push(_ pcm: [Float]) -> [[AsrWord]] {
        guard !pcm.isEmpty else { return [] }
        pcm.withUnsafeBufferPointer { buf in
            tinyasr_file_push(handle, buf.baseAddress, buf.count)
        }
        return drain()
    }

    /// Signals end of audio and returns the remaining pieces.
    public func finish() -> [[AsrWord]] {
        tinyasr_file_finish(handle)
        return drain()
    }

    public func free() {
        guard !freed else { return }
        freed = true
        tinyasr_file_free(handle)
    }

    deinit {
        if !freed { tinyasr_file_free(handle) }
        freed = true
    }
}

// MARK: - Live session

/// One streaming session. Not thread-safe; the owner serialises calls.
public final class TinyLiveSession {
    private let handle: OpaquePointer
    private var freed = false
    private let decoder = JSONDecoder()

    public init(model: TinyASRModel, lang: String, beam: UInt32 = 1, lowCpu: Bool = false, hints: String? = nil) throws {
        var err = [CChar](repeating: 0, count: 512)
        let created: OpaquePointer? = lang.withCString { l in
            tinyasr_session_new(model.handle, l, goftarMonotonicClock, beam, lowCpu ? 1 : 0, &err, err.count)
        }
        guard let s = created else {
            throw TinyASRError.message(errorText(err))
        }
        self.handle = s
        if let hints = hints?.trimmingCharacters(in: .whitespacesAndNewlines), !hints.isEmpty {
            hints.withCString { h in
                tinyasr_session_set_context(s, h, nil, nil, 0)
            }
        }
    }

    public var language: String {
        guard let p = tinyasr_session_lang(handle) else { return "" }
        return String(cString: p)
    }

    private func parse(_ raw: UnsafePointer<CChar>?) -> [LiveEvent] {
        guard let raw = raw else { return [] }
        let text = String(cString: raw)
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return [] }
        return (try? decoder.decode([LiveEvent].self, from: data)) ?? []
    }

    public func push(_ pcm: [Float]) -> [LiveEvent] {
        guard !pcm.isEmpty else { return [] }
        let raw: UnsafePointer<CChar>? = pcm.withUnsafeBufferPointer { buf in
            tinyasr_session_push(handle, buf.baseAddress, buf.count)
        }
        return parse(raw)
    }

    public func finish() -> [LiveEvent] {
        parse(tinyasr_session_finish(handle))
    }

    public func free() {
        guard !freed else { return }
        freed = true
        tinyasr_session_free(handle)
    }

    deinit {
        if !freed { tinyasr_session_free(handle) }
        freed = true
    }
}

// MARK: - TinyLID

public struct LanguagePrediction: Sendable {
    public let language: String
    public let probability: Float
}

public final class TinyLID {
    private let handle: OpaquePointer
    public let languages: [String]
    private var freed = false

    public init(modelPath: String, vadPath: String?, threads: UInt32) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: modelPath))
        let loaded: OpaquePointer? = data.withUnsafeBytes { raw -> OpaquePointer? in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return tinylid_load(base, raw.count)
        }
        guard let lid = loaded else {
            throw TinyASRError.message("The TinyLID model file could not be loaded.")
        }
        self.handle = lid
        if let vadPath = vadPath, let vad = try? Data(contentsOf: URL(fileURLWithPath: vadPath)) {
            vad.withUnsafeBytes { raw in
                _ = tinylid_set_vad(lid, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
            }
        }
        if threads > 1 {
            tinylid_set_parallel_for(lid, goftarGCDParallelFor, nil, threads)
        }
        let n = tinylid_num_languages(lid)
        var langs: [String] = []
        if n > 0 {
            for i in 0..<n {
                if let c = tinylid_language(lid, i) { langs.append(String(cString: c)) }
            }
        }
        self.languages = langs
    }

    /// Runs Silero VAD and returns only the speech stretches, end to end.
    public func speech(_ pcm: [Float]) -> [Float] {
        guard !pcm.isEmpty else { return [] }
        var out = [Float](repeating: 0, count: pcm.count)
        let written: Int64 = pcm.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                tinylid_speech(handle, src.baseAddress, src.count, dst.baseAddress)
            }
        }
        guard written > 0 else { return [] }
        return Array(out.prefix(Int(written)))
    }

    /// Full class probabilities for the supplied audio (1 to 768 kHz, first 30 s used).
    public func predict(_ pcm: [Float], sampleRate: UInt32 = 16000, exact: Bool = true) -> [LanguagePrediction] {
        let n = languages.count
        guard n > 0, !pcm.isEmpty else { return [] }
        var probs = [Float](repeating: 0, count: n)
        let rc: Int32 = pcm.withUnsafeBufferPointer { src in
            probs.withUnsafeMutableBufferPointer { dst in
                tinylid_predict(handle, src.baseAddress, src.count, sampleRate, exact ? 1 : 0, dst.baseAddress)
            }
        }
        guard rc == 0 else { return [] }
        var out: [LanguagePrediction] = []
        for (i, lang) in languages.enumerated() {
            out.append(LanguagePrediction(language: lang, probability: probs[i]))
        }
        return out.sorted { $0.probability > $1.probability }
    }

    /// Chooses one language among comma separated candidates using VAD filtered speech.
    public func detect(_ pcm: [Float], candidates: String) -> LanguagePrediction? {
        guard !pcm.isEmpty else { return nil }
        var langBuf = [CChar](repeating: 0, count: 64)
        var p: Float = 0
        let rc: Int32 = pcm.withUnsafeBufferPointer { src in
            candidates.withCString { cand in
                tinylid_detect(handle, src.baseAddress, src.count, cand, &langBuf, langBuf.count, &p)
            }
        }
        guard rc == 1 else { return nil }
        let lang = String(cString: langBuf)
        return lang.isEmpty ? nil : LanguagePrediction(language: lang, probability: p)
    }

    public func free() {
        guard !freed else { return }
        freed = true
        tinylid_free(handle)
    }

    deinit {
        if !freed { tinylid_free(handle) }
        freed = true
    }
}
