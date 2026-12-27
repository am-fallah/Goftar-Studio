// goftar-bench: command line harness for the native TinyASR engine and shared GoftarKit layers.
// Subcommands: run, live, lid, decode, store, export. Output is JSON on stdout for reproducible records.
import Foundation
import GoftarKit
import CTinyASR
import AVFoundation
import Darwin
import CryptoKit

func nowMs() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000.0 }

func peakRSSBytes() -> UInt64 {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return UInt64(usage.ru_maxrss)
}

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6 + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
}

func jsonPrint(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

func arg(_ args: [String], _ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func hasFlag(_ args: [String], _ name: String) -> Bool { args.contains(name) }
func intArg(_ args: [String], _ name: String, _ def: Int) -> Int { arg(args, name).flatMap { Int($0) } ?? def }

func perfCoreCount() -> UInt32 {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    if sysctlbyname("hw.perflevel0.physicalcpu", &value, &size, nil, 0) == 0, value > 0 { return UInt32(value) }
    return UInt32(max(1, ProcessInfo.processInfo.activeProcessorCount))
}

@main
struct GoftarBench {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            fputs("usage: goftar-bench <run|live|lid|decode|store|export> [options]\n", stderr)
            exit(2)
        }
        do {
            switch args[1] {
            case "run": try runFile(args)
            case "live": try await runLive(args)
            case "lid": try runLID(args)
            case "decode": try await runDecode(args)
            case "store": try await runStore(args)
            case "export": try runExport(args)
            case "waveform": try runWaveform(args)
            case "backup": try runBackup(args)
            case "devices": try runDevices()
            default:
                fputs("unknown subcommand: \(args[1])\n", stderr); exit(2)
            }
        } catch {
            fputs("goftar-bench: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    // MARK: run (file transcription with optional cancellation)

    static func runFile(_ args: [String]) throws {
        guard let asr = arg(args, "--asr"), let vad = arg(args, "--vad"), let wavPath = arg(args, "--wav"), let lang = arg(args, "--lang") else {
            fputs("run: --asr <tzf> --vad <onnx> --wav <wav> --lang <code> [--para <tpar>] [--beam N] [--threads N] [--hints text] [--cancel-after-ms N]\n", stderr); exit(2)
        }
        let para = arg(args, "--para")
        let beam = UInt32(intArg(args, "--beam", 2))
        let threads = UInt32(intArg(args, "--threads", Int(perfCoreCount())))
        let hints = arg(args, "--hints")
        let cancelAfter = arg(args, "--cancel-after-ms").flatMap { Double($0) }
        let wav = try WAVFile.read(url: URL(fileURLWithPath: wavPath))

        let tLoad0 = nowMs()
        let model = try TinyASRModel(asrPath: asr, vadPath: vad, paraPath: para, threads: max(1, threads), useGCD: true)
        let loadMs = nowMs() - tLoad0

        final class CancelState: @unchecked Sendable { var cancelled = false; var triggerMs: Double = 0; let lock = NSLock() }
        let cancelState = CancelState()
        // Only create the timer source when a cancellation is actually scheduled: releasing a never-resumed
        // dispatch source traps in libdispatch.
        var timer: DispatchSourceTimer?
        if let after = cancelAfter {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            t.schedule(deadline: .now() + .milliseconds(Int(after)))
            t.setEventHandler { cancelState.lock.lock(); cancelState.cancelled = true; cancelState.triggerMs = nowMs(); cancelState.lock.unlock() }
            t.resume()
            timer = t
        }
        defer { timer?.cancel() }

        let cpu0 = cpuSeconds(); let rssBefore = peakRSSBytes()
        let t0 = nowMs()
        let file = try TinyFileSession(model: model, lang: lang, beam: beam, hints: hints)
        var words: [AsrWord] = []
        var piecesCount = 0
        var firstMs: Double? = nil
        var offset = 0
        var cancelled = false
        let chunk = 80_000
        let totalSamples = wav.samples.count
        while offset < totalSamples {
            cancelState.lock.lock(); let stop = cancelState.cancelled; cancelState.lock.unlock()
            if stop { cancelled = true; break }
            let end = min(offset + chunk, totalSamples)
            let pieces = file.push(Array(wav.samples[offset..<end]))
            if !pieces.isEmpty {
                if firstMs == nil { firstMs = nowMs() - t0 }
                piecesCount += pieces.count
                for p in pieces { words.append(contentsOf: p) }
            }
            offset = end
        }
        cancelState.lock.lock(); let wasCancelled = cancelState.cancelled; let trigger = cancelState.triggerMs; cancelState.lock.unlock()
        if wasCancelled { cancelled = true }
        if !cancelled {
            let tail = file.finish()
            if !tail.isEmpty, firstMs == nil { firstMs = nowMs() - t0 }
            for p in tail { words.append(contentsOf: p); piecesCount += 1 }
        }
        let endMs = nowMs()
        file.free()
        let ms = endMs - t0
        let cpu = cpuSeconds() - cpu0
        let dur = Double(totalSamples) / 16_000.0
        let wallSec = ms / 1000.0
        let segments = cancelled ? [] : segmentsFromWords(words)
        let text = segments.map { $0.text }.joined(separator: "\n\n")
        let outWords: [Word] = cancelled ? words.map { Word(text: $0.text, start: $0.start, end: $0.end, join: $0.join) } : segments.flatMap { $0.words }
        let wordList = outWords.map { w -> [String: Any] in
            var d: [String: Any] = ["text": w.text, "start": w.start, "end": w.end]
            if w.join == true { d["join"] = true }
            return d
        }
        var out: [String: Any] = [
            "apiVersion": Int(tinyASRLibraryVersion()),
            "languages": model.languages,
            "chunkMs": Int(model.chunkMs),
            "paraError": model.paraError ?? NSNull(),
            "audioSec": dur,
            "totalSamples": totalSamples,
            "threads": Int(max(1, threads)),
            "beam": Int(beam),
            "loadMs": loadMs,
            "ms": ms,
            "rtf": wallSec / dur,
            "firstResultMs": firstMs ?? NSNull(),
            "words": wordList.count,
            "segments": segments.count,
            "pieces": piecesCount,
            "text": text,
            "segmentsText": cancelled ? [] : segments.map { ["start": $0.start, "end": $0.end, "text": $0.text] as [String: Any] },
            "wordTimings": wordList,
            "cancelled": cancelled,
            "cancelLatencyMs": cancelled ? max(0, endMs - trigger) : NSNull(),
            "cpuSeconds": cpu,
            "cpuUtilization": wallSec > 0 ? cpu / wallSec : 0,
            "peakRSSMB": Double(max(rssBefore, peakRSSBytes())) / 1_048_576.0,
            "footprintMB": Double(SystemInfo.peakFootprintBytes()) / 1_048_576.0,
            "physicalCores": SystemInfo.physicalCores,
            "performanceCores": Int(perfCoreCount())
        ]
        out["model"] = URL(fileURLWithPath: asr).lastPathComponent
        jsonPrint(out)
    }

    // MARK: live (streaming session fed from a WAV)

    static func runLive(_ args: [String]) async throws {
        guard let asr = arg(args, "--asr"), let vad = arg(args, "--vad"), let wavPath = arg(args, "--wav"), let lang = arg(args, "--lang") else {
            fputs("live: --asr <tzf> --vad <onnx> --wav <wav> --lang <code> [--para <tpar>] [--beam N] [--threads N] [--low-cpu] [--realtime]\n", stderr); exit(2)
        }
        let beam = UInt32(intArg(args, "--beam", 2))
        let threads = UInt32(intArg(args, "--threads", Int(perfCoreCount())))
        let wav = try WAVFile.read(url: URL(fileURLWithPath: wavPath))
        let tLoad = nowMs()
        let model = try TinyASRModel(asrPath: asr, vadPath: vad, paraPath: arg(args, "--para"), threads: max(1, threads), useGCD: true)
        let loadMs = nowMs() - tLoad
        let t0 = nowMs()
        let session = try TinyLiveSession(model: model, lang: lang, beam: beam, lowCpu: hasFlag(args, "--low-cpu"))
        let realtime = hasFlag(args, "--realtime")
        var committed: [AsrWord] = []
        var partial: [AsrWord] = []
        var eventCount = 0; var commits = 0; var replaces = 0; var eous = 0; var partialEvents = 0; var eouHigh = 0
        var firstMs: Double? = nil
        var offset = 0
        let chunk = 1600
        while offset < wav.samples.count {
            let end = min(offset + chunk, wav.samples.count)
            let events = session.push(Array(wav.samples[offset..<end]))
            if !events.isEmpty, firstMs == nil { firstMs = nowMs() - t0 }
            eventCount += events.count
            for e in events {
                if e.isCommit { commits += 1 } else if e.isReplace { replaces += 1 } else if e.isPartial { partialEvents += 1 } else if e.isEndOfTurn { eous += 1; if (e.p ?? 0) > 0.5 { eouHigh += 1 } }
            }
            _ = AsrEngine.applyLiveEvents(events, committed: &committed, partial: &partial)
            offset = end
            if realtime { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        let finalEvents = session.finish()
        if !finalEvents.isEmpty, firstMs == nil { firstMs = nowMs() - t0 }
        for e in finalEvents {
            if e.isCommit { commits += 1 } else if e.isReplace { replaces += 1 } else if e.isPartial { partialEvents += 1 } else if e.isEndOfTurn { eous += 1; if (e.p ?? 0) > 0.5 { eouHigh += 1 } }
        }
        _ = AsrEngine.applyLiveEvents(finalEvents, committed: &committed, partial: &partial)
        let ms = nowMs() - t0
        session.free(); model.free()
        let words = committed.map { w -> [String: Any] in ["text": w.text, "start": w.start, "end": w.end] }
        jsonPrint([
            "audioSec": Double(wav.samples.count) / 16_000.0, "loadMs": loadMs, "ms": ms, "firstEventMs": firstMs ?? NSNull(),
            "threads": Int(threads), "beam": Int(beam), "language": lang, "committedWords": words.count,
            "commits": commits, "replaces": replaces, "partialEvents": partialEvents, "eou": eous, "eouHigh": eouHigh,
            "finalEvents": finalEvents.count, "text": wordsJoined(committed.map { Word(text: $0.text, start: $0.start, end: $0.end, join: $0.join) }),
            "words": words, "peakRSSMB": Double(peakRSSBytes()) / 1_048_576.0
        ])
    }

    // MARK: lid

    static func runLID(_ args: [String]) throws {
        guard let modelPath = arg(args, "--model"), let wavPath = arg(args, "--wav") else {
            fputs("lid: --model <tinylid.bin> --wav <wav> [--vad <onnx>] [--candidates fa,en] [--threads N]\n", stderr); exit(2)
        }
        let wav = try WAVFile.read(url: URL(fileURLWithPath: wavPath))
        let t0 = nowMs()
        let lid = try TinyLID(modelPath: modelPath, vadPath: arg(args, "--vad"), threads: UInt32(intArg(args, "--threads", Int(perfCoreCount()))))
        let loadMs = nowMs() - t0
        let t1 = nowMs()
        let candidates = arg(args, "--candidates")
        let detected = lid.detect(wav.samples, candidates: candidates ?? lid.languages.filter { $0 != "nospeech" }.joined(separator: ","))
        let detectMs = nowMs() - t1
        let t2 = nowMs()
        let top = lid.predict(wav.samples).prefix(5)
        let predictMs = nowMs() - t2
        let t3 = nowMs()
        let speech = lid.speech(wav.samples)
        let speechMs = nowMs() - t3
        jsonPrint([
            "classes": lid.languages.count, "languageCount": lid.languages.count, "loadMs": loadMs,
            "detected": detected?.language ?? NSNull(), "confidence": detected.map { Double($0.probability) } ?? NSNull(),
            "detectMs": detectMs, "predictMs": predictMs,
            "top": top.map { ["language": $0.language, "p": Double($0.probability)] as [String: Any] },
            "speechSec": Double(speech.count) / 16_000.0, "speechMs": speechMs,
            "audioSec": Double(wav.samples.count) / 16_000.0
        ])
    }

    // MARK: decode (AVFoundation / bundled FFmpeg reader)

    static func runDecode(_ args: [String]) async throws {
        guard let path = arg(args, "--input") else { fputs("decode: --input <file> [--stream N] [--out-wav <wav>]\n", stderr); exit(2) }
        let url = URL(fileURLWithPath: path)
        let stream = arg(args, "--stream").flatMap { Int($0) }
        let token = CancelToken()
        var streams: [AudioStreamInfo] = []
        let t0 = nowMs()
        var result: [String: Any] = ["input": url.lastPathComponent, "ffmpegAvailable": AudioDecoder.bundledReaderAvailable]
        do {
            let inspection = try await AudioDecoder.inspect(url: url, token: token)
            streams = inspection.streams
            result["video"] = inspection.video
            result["avFoundationTracks"] = inspection.native ? streams.count : 0
            if let delay = arg(args, "--cancel-decode-ms").flatMap(Int.init) {
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delay)) { token.cancel() }
            }
            let decoded = try await AudioDecoder.decode(url: url, streamIndex: stream, token: token, inspection: inspection)
            let ms = nowMs() - t0
            if let out = arg(args, "--out-wav") { try WAVWriter.write(samples: decoded.pcm.read(0..<decoded.pcm.count), to: URL(fileURLWithPath: out)) }
            result["ok"] = true
            result["samples"] = decoded.pcm.count
            result["audioSec"] = decoded.duration
            result["container"] = decoded.container
            result["usedFFmpeg"] = decoded.usedFFmpeg
            result["streamIndex"] = decoded.streamIndex
            if let lang = arg(args, "--transcribe-as") {
                let model = lang == "en" ? "en-ru-uk" : "fa"
                let transcript = try await AsrEngine.shared.transcribeFile(modelId: model, language: lang,
                    beam: 2, source: decoded.pcm, token: token)
                let text = transcript.segments.map { $0.text }.joined(separator: "\n\n")
                result["textSHA256"] = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
                result["words"] = transcript.segments.reduce(0) { $0 + $1.words.filter { !$0.isBreak }.count }
                result["firstStart"] = transcript.segments.first?.start ?? 0
                result["lastEnd"] = transcript.segments.last?.end ?? 0
            }
            result["streams"] = decoded.streams.map { ["id": $0.id, "audioIndex": $0.audioIndex, "codec": $0.codec, "channels": $0.channels, "language": $0.language ?? "", "title": $0.title ?? "", "default": $0.defaultValue] as [String: Any] }
            result["decodeMs"] = ms
            result["peakRSSMB"] = Double(peakRSSBytes()) / 1_048_576.0
        } catch {
            result["ok"] = false
            result["error"] = error.localizedDescription
            result["decodeMs"] = nowMs() - t0
            result["streams"] = streams.map { ["id": $0.id, "audioIndex": $0.audioIndex, "codec": $0.codec, "channels": $0.channels, "language": $0.language ?? "", "title": $0.title ?? "", "default": $0.defaultValue] as [String: Any] }
        }
        jsonPrint(result)
    }

    // MARK: store (self-contained model-store and persistence checks in GOFTAR_SUPPORT_DIR)

    static func runStore(_ args: [String]) async throws {
        let action = args.count > 2 ? args[2] : "selftest"
        let store = ModelStore.shared
        switch action {
        case "provision":
            let installed = try store.provisionBundledIfNeeded()
            jsonPrint(["installed": installed, "modelsDir": AppPaths.modelsDir.path, "installedModels": store.installedModels().map { ["id": $0.id, "sha256": $0.meta.sha256, "source": $0.meta.source.rawValue, "catalogVerified": $0.meta.catalogVerified, "hasBackup": $0.hasBackup] as [String: Any] }])
        case "status":
            let cache = store.loadUpdateCache()
            let list = store.installedModels().map { m -> [String: Any] in
                let st = store.updateStatus(for: m, cache: cache)
                return ["id": m.id, "source": m.meta.source.rawValue, "catalogVerified": m.meta.catalogVerified, "sha256": m.meta.sha256, "hasBackup": m.hasBackup, "state": st.state.rawValue, "copy": m.model?.nameEn ?? ""]
            }
            if let data = try? JSONSerialization.data(withJSONObject: ["cache": (cache.map { ["checkedAt": ISO8601DateFormatter().string(from: $0.checkedAt), "revision": $0.release.revision, "packs": $0.packs.count] as [String: Any] } ?? NSNull()) as Any, "models": list], options: [.prettyPrinted, .sortedKeys]) {
                FileHandle.standardOutput.write(data); print("")
            }
        case "verify":
            guard let id = arg(args, "--id") else { exit(2) }
            let v = try store.verify(id)
            jsonPrint(["id": v.id, "ok": v.ok, "expected": v.expected, "actual": v.actual, "detail": v.detail])
        case "rollback":
            guard let id = arg(args, "--id") else { exit(2) }
            let meta = try store.rollback(id)
            jsonPrint(["id": id, "sha256": meta.sha256, "source": meta.source.rawValue, "installedAt": ISO8601DateFormatter().string(from: meta.installedAt)])
        case "remove":
            guard let id = arg(args, "--id") else { exit(2) }
            try store.remove(id)
            jsonPrint(["removed": id])
        case "import":
            guard let id = arg(args, "--id"), let file = arg(args, "--file") else { exit(2) }
            let p = ProgressPrinter()
            let meta = try store.importLocal(id: id, fileURL: URL(fileURLWithPath: file), progress: p)
            jsonPrint(["id": meta.id, "sha256": meta.sha256, "rawBytes": meta.rawBytes, "source": meta.source.rawValue, "catalogVerified": meta.catalogVerified, "hasBackup": store.installedModel(id)?.hasBackup ?? false])
        case "check-updates":
            let cache = try await store.checkForUpdates()
            let installed = store.installedModels().map { m -> [String: Any] in
                let st = store.updateStatus(for: m, cache: cache)
                return ["id": m.id, "state": st.state.rawValue, "installedGz": st.installedGzSha256 ?? "", "latestGz": st.latestGzSha256 ?? ""]
            }
            jsonPrint(["revision": cache.release.revision, "commitTitle": cache.release.commitTitle ?? "", "packs": cache.packs.count, "installed": installed] as [String: Any])
        case "update":
            guard let id = arg(args, "--id"), let cache = store.loadUpdateCache() else { fputs("update: --id and a previous check-updates run are required\n", stderr); exit(2) }
            let p = ProgressPrinter()
            let meta = try await store.downloadUpdate(id: id, cache: cache, progress: p)
            jsonPrint(["id": meta.id, "sha256": meta.sha256, "source": meta.source.rawValue, "upstreamRevision": meta.upstreamRevision ?? "", "hasBackup": store.installedModel(id)?.hasBackup ?? false] as [String: Any])
        case "selftest":
            try await SelfTest.run()
        default:
            fputs("store: unknown action \(action)\n", stderr); exit(2)
        }
    }

    // MARK: waveform (envelope cost per captured PCM buffer)

    static func runWaveform(_ args: [String]) throws {
        guard let wavPath = arg(args, "--wav") else {
            fputs("waveform: --wav <wav> [--capacity 512] [--bar-samples 160] [--repeats 20]\n", stderr); exit(2)
        }
        let capacity = max(8, intArg(args, "--capacity", 512))
        let barSamples = max(1, intArg(args, "--bar-samples", WaveformLevels.liveWindow))
        let repeats = max(1, intArg(args, "--repeats", 20))
        let wav = try WAVFile.read(url: URL(fileURLWithPath: wavPath))
        let samples = wav.samples
        let barsPerPass = samples.count / barSamples
        // Warm-up pass (not measured) so allocation and branch prediction are settled.
        var warm = WaveformLevels(capacity: capacity)
        warm.ingest(samples: samples, barSamples: barSamples)
        let t0 = nowMs()
        var peakLevel: Float = 0
        var maxBars = 0
        var nonZero = 0
        for _ in 0..<repeats {
            var levels = WaveformLevels(capacity: capacity)
            levels.ingest(samples: samples, barSamples: barSamples)
            peakLevel = max(peakLevel, levels.bars.max() ?? 0)
            maxBars = max(maxBars, levels.bars.count)
            nonZero += levels.bars.filter { $0 > 0 }.count
        }
        let elapsedMs = nowMs() - t0
        let audioSeconds = Double(samples.count) / 16000.0
        let msPerPass = elapsedMs / Double(repeats)
        let totalBars = barsPerPass * repeats
        jsonPrint([
            "wav": wavPath,
            "samples": samples.count,
            "audioSeconds": (audioSeconds * 1000).rounded() / 1000,
            "capacity": capacity,
            "barSamples": barSamples,
            "barsPerPass": barsPerPass,
            "repeats": repeats,
            "maxBarsRetained": maxBars,
            "nonZeroRetained": nonZero / repeats,
            "msPerPass": (msPerPass * 1000).rounded() / 1000,
            "usPerBar": ((elapsedMs * 1000 / Double(max(1, totalBars))) * 100).rounded() / 100,
            "overheadPercentOfRealtime": ((msPerPass / (audioSeconds * 1000)) * 100 * 10000).rounded() / 10000,
            "msPerAudioSecond": ((msPerPass / audioSeconds) * 1000).rounded() / 1000,
            "peakLevel": (Double(peakLevel) * 1000).rounded() / 1000,
            "barsPerPassAfterCapacity": min(capacity, barsPerPass),
            "peakRSSBytes": peakRSSBytes()
        ])
    }

    // MARK: backup (real transcript-archive round trip through SQLite)

    static func runBackup(_ args: [String]) throws {
        let action = args.count > 2 ? args[2] : "selftest"
        let store = ProjectStore.shared
        switch action {
        case "seed":
            guard let out = arg(args, "--out") else { fputs("backup seed: --out <file.goftar.json> required\n", stderr); exit(2) }
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            var p = Project(name: "Backup round trip", createdAt: now, updatedAt: now, kind: .audio, sourceName: "fa-scientists.wav", sourcePath: "/example/Downloads/fa-scientists.wav", mediaPath: "/example/Downloads/fa-scientists.wav", duration: 6.6, language: LanguageInfo(asr: "fa", detected: "fa"), modelId: "fa", segments: [
                Segment(id: "seg-1", start: 0.4, end: 3.2, text: "دانشمندان\u{200C}ایرانی، Hello 2026!", words: [Word(text: "دانشمندان\u{200C}ایرانی،", start: 0.4, end: 1.5), Word(text: "Hello", start: 1.5, end: 2.1), Word(text: "2026!", start: 2.1, end: 3.2)], paraBreakBefore: false),
                Segment(id: "seg-2", start: 3.4, end: 6.2, text: "خط دوم متن", words: [Word(text: "خط", start: 3.4, end: 4.0), Word(text: "دوم", start: 4.0, end: 5.1), Word(text: "متن", start: 5.1, end: 6.2)], paraBreakBefore: true)
            ])
            p.segments[0].originalText = "دانشمندان ایرانی Hello 2026"
            p.segments[0].edited = true
            p.segments[0].speaker = "گوینده ۱"
            p.segments[1].speaker = "گوینده ۲"
            p.cues = [Cue(id: "cue-1", start: 0.4, end: 3.2, text: "دانشمندان ایرانی، Hello 2026!"), Cue(id: "cue-2", start: 3.4, end: 6.2, text: "خط دوم متن")]
            p.cueSettings.maxChars = 42
            p.offset = 1.5
            try store.save(p)
            let text = try ProjectArchiveCodec.encode(p, date: now)
            try text.write(to: URL(fileURLWithPath: out), atomically: true, encoding: .utf8)
            jsonPrint(["action": "seed", "projectId": p.id, "segments": p.segments.count, "cues": p.cues?.count ?? 0, "archiveBytes": text.utf8.count, "archivePath": out, "storeCount": store.count()])
        case "import":
            guard let file = arg(args, "--file") else { fputs("backup import: --file <file.goftar.json> required\n", stderr); exit(2) }
            let text = try String(contentsOfFile: file, encoding: .utf8)
            let archive = try ProjectArchiveCodec.decode(text)
            let restored = ProjectArchiveCodec.restoredCopy(from: archive)
            try store.save(restored)
            let reloaded = try store.load(restored.id)
            let roundTrip = try ProjectArchiveCodec.encode(archive.project)
            _ = roundTrip
            let diff = reloadDiff(reloaded, restored)
            let contentDiff = diff.filter { $0 != "createdAt" && $0 != "updatedAt" }
            let deltaUs = reloaded.map { abs($0.createdAt.timeIntervalSince(restored.createdAt)) + abs($0.updatedAt.timeIntervalSince(restored.updatedAt)) } ?? -1
            jsonPrint([
                "action": "import",
                "sourceProjectId": archive.project.id,
                "restoredId": restored.id,
                "freshId": restored.id != archive.project.id,
                "name": restored.name,
                "segments": restored.segments.count,
                "cues": restored.cues?.count ?? 0,
                "editedText": restored.segments.first?.text ?? "",
                "originalText": restored.segments.first?.originalText ?? "",
                "edited": restored.segments.first?.edited ?? false,
                "speaker": restored.segments.first?.speaker ?? "",
                "mediaPath": restored.mediaPath ?? "",
                "sourcePath": restored.sourcePath ?? "",
                "offset": restored.offset,
                "contentMatches": contentDiff.isEmpty,
                "contentDiff": contentDiff,
                "timestampDeltaSeconds": deltaUs,
                "storeCount": store.count()
            ])
        case "list":
            let all = try store.all()
            jsonPrint(["action": "list", "count": all.count, "projects": all.map { ["id": $0.id, "name": $0.name, "segments": $0.segments.count, "text": $0.segments.first?.text ?? "", "original": $0.segments.first?.originalText ?? "", "speaker": $0.segments.first?.speaker ?? "", "cues": $0.cues?.count ?? 0, "offset": $0.offset] as [String: Any] }])
        case "selftest":
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let p = Project(name: "Round trip", createdAt: now, updatedAt: now, kind: .audio, sourceName: "x.wav", duration: 3, segments: [Segment(id: "s1", start: 0, end: 3, text: "سلام\u{200C}دنیا", words: [], paraBreakBefore: false)])
            let text = try ProjectArchiveCodec.encode(p)
            let restored = ProjectArchiveCodec.restoredCopy(from: try ProjectArchiveCodec.decode(text))
            try store.save(restored)
            let loaded = try store.load(restored.id)
            jsonPrint(["ok": loaded == restored, "schema": ProjectArchiveCodec.schema, "count": store.count()])
        default:
            fputs("backup: unknown action \(action)\n", stderr); exit(2)
        }
    }

    static func reloadDiff(_ r: Project?, _ b: Project) -> [String] {
        guard let r = r else { return ["nil"] }
        var d: [String] = []
        if r.id != b.id { d.append("id") }
        if r.createdAt != b.createdAt { d.append("createdAt") }
        if r.updatedAt != b.updatedAt { d.append("updatedAt") }
        if r.segments != b.segments { d.append("segments") }
        if r.cues != b.cues { d.append("cues") }
        if r.cueSettings != b.cueSettings { d.append("cueSettings") }
        if r.language != b.language { d.append("language") }
        if r.mediaPath != b.mediaPath { d.append("mediaPath") }
        if r.offset != b.offset { d.append("offset") }
        if r.duration != b.duration { d.append("duration") }
        if r.snippet != b.snippet { d.append("snippet") }
        if r.kind != b.kind { d.append("kind") }
        if r.status != b.status { d.append("status") }
        if r.quality != b.quality { d.append("quality") }
        if r.refined != b.refined { d.append("refined") }
        if r.name != b.name { d.append("name") }
        return d
    }

    // MARK: devices (audio input enumeration)

    static func runDevices() throws {
        let list = AudioInputDevices.list()
        let defaultName = AudioInputDevices.defaultInputName()
        let defaultUID = list.first(where: { $0.isDefault })?.uid ?? ""
        jsonPrint([
            "count": list.count,
            "defaultName": defaultName ?? "",
            "defaultUID": defaultUID,
            "resolvedDefaultID": Int(AudioInputDevices.deviceID(forUID: defaultUID) ?? 0),
            "devices": list.map { ["uid": $0.uid, "name": $0.name, "deviceID": Int($0.deviceID), "isDefault": $0.isDefault] as [String: Any] }
        ])
    }

    // MARK: export

    static func runExport(_ args: [String]) throws {
        guard let input = arg(args, "--input") else { fputs("export: --input <project.json> [--format srt] [--out file]\n", stderr); exit(2) }
        let dec = JSONDecoder()
        let data = try Data(contentsOf: URL(fileURLWithPath: input))
        let project = try dec.decode(Project.self, from: data)
        var opts = ExportOptions()
        if let f = arg(args, "--format"), let format = ExportFormat(rawValue: f) { opts.format = format }
        opts.original = hasFlag(args, "--original")
        opts.timestamps = hasFlag(args, "--timestamps")
        opts.includeWords = hasFlag(args, "--words")
        opts.persianDigits = hasFlag(args, "--persian-digits")
        opts.normalizePersian = hasFlag(args, "--normalize")
        opts.baseName = Exporters.defaultBaseName(project)
        let text = Exporters.render(project, opts)
        if let out = arg(args, "--out") { try text.write(toFile: out, atomically: true, encoding: .utf8) }
        else { FileHandle.standardOutput.write(Data(text.utf8)) }
    }
}

final class ProgressPrinter: ModelStoreProgress, @unchecked Sendable {
    private let lock = NSLock()
    private var last = ""
    func report(_ stage: InstallStage, _ fraction: Double, _ detail: String) {
        lock.lock(); defer { lock.unlock() }
        let line = "\(stage.rawValue) \(Int(fraction * 100))% \(detail)"
        if line != last { last = line; fputs("[\(line)]\n", stderr) }
    }
}
