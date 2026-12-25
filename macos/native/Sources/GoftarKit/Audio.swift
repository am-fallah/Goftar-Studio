// Media decoding to 16 kHz mono float PCM, plus microphone capture.
// AVFoundation (AVAssetReader + AVAudioConverter) is the primary path. Containers AVFoundation cannot open
// (MKV, AVI, MPEG-TS, ...) are handed to a system FFmpeg executable when the user has one installed; FFmpeg is
// never bundled with the app. Capture uses AVAudioEngine with a 16 kHz mono converter.
import Foundation
import AVFoundation
import CoreMedia
import CoreAudio
import Darwin

public enum AudioError: Error, LocalizedError, Sendable {
    case noAudioTrack
    case unsupported(String)
    case decodeFailed(String)
    case cancelled
    case microphoneDenied
    case microphoneUnavailable
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noAudioTrack: return "No audio track was found in this file."
        case .unsupported(let s): return s
        case .decodeFailed(let s): return s
        case .cancelled: return "Cancelled"
        case .microphoneDenied: return "Microphone access is off. Allow Goftar Studio in System Settings › Privacy & Security › Microphone."
        case .microphoneUnavailable: return "No microphone input device is available."
        case .captureFailed(let s): return s
        }
    }
}

public struct AudioStreamInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: Int          // absolute stream index used by ffmpeg -map
    public var audioIndex: Int  // 1-based audio track number shown to the user
    public var codec: String
    public var channels: Int
    public var language: String?
    public var title: String?
    public var defaultValue: Bool
}

public struct DecodedAudio: Sendable {
    public var samples: [Float]
    public var container: String
    public var usedFFmpeg: Bool
    public var streams: [AudioStreamInfo]
    public var streamIndex: Int?
    public var duration: Double { Double(samples.count) / 16_000.0 }
}

public enum AudioDecoder {
    public static func ffmpegPath() -> String? {
        if ProcessInfo.processInfo.environment["GOFTAR_NO_FFMPEG"] == "1" { return nil }
        if let env = ProcessInfo.processInfo.environment["GOFTAR_FFMPEG"], FileManager.default.isExecutableFile(atPath: env) { return env }
        for p in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] where FileManager.default.isExecutableFile(atPath: p) { return p }
        return nil
    }

    public static func ffprobePath(near ffmpeg: String) -> String? {
        let sibling = URL(fileURLWithPath: ffmpeg).deletingLastPathComponent().appendingPathComponent("ffprobe").path
        if FileManager.default.isExecutableFile(atPath: sibling) { return sibling }
        for p in ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"] where FileManager.default.isExecutableFile(atPath: p) { return p }
        return nil
    }

    private static let ffmpegExtensions: Set<String> = ["mkv", "avi", "ts", "mts", "m2ts", "mpg", "mpeg", "vob", "flv", "wmv", "wma", "asf", "mxf", "3gp", "amr", "rm", "rmvb", "divx", "ogv"]

    /// Probes audio streams using ffprobe (returns [] when unavailable).
    public static func probe(url: URL) -> [AudioStreamInfo] {
        guard let ffmpeg = ffmpegPath(), let ffprobe = ffprobePath(near: ffmpeg) else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffprobe)
        p.arguments = ["-v", "error", "-show_streams", "-of", "json", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let streams = obj["streams"] as? [[String: Any]] else { return [] }
        var audio: [AudioStreamInfo] = []
        var n = 0
        for s in streams where (s["codec_type"] as? String) == "audio" {
            n += 1
            let tags = s["tags"] as? [String: Any] ?? [:]
            let disp = s["disposition"] as? [String: Any] ?? [:]
            audio.append(AudioStreamInfo(
                id: s["index"] as? Int ?? n - 1,
                audioIndex: n,
                codec: (s["codec_name"] as? String ?? "audio").uppercased(),
                channels: s["channels"] as? Int ?? 0,
                language: (tags["language"] as? String) ?? (tags["LANGUAGE"] as? String),
                title: (tags["title"] as? String) ?? (tags["TITLE"] as? String),
                defaultValue: (disp["default"] as? Int ?? 0) == 1
            ))
        }
        return audio
    }

    /// Decodes a media file to 16 kHz mono float PCM. AVFoundation is tried first; only unsupported containers or
    /// failed native decodes fall back to an installed FFmpeg executable. `streamIndex` selects an ffprobe stream id.
    public static func decode(url: URL, streamIndex: Int? = nil, token: CancelToken? = nil) async throws -> DecodedAudio {
        let ext = url.pathExtension.lowercased()
        let force = streamIndex != nil || ffmpegExtensions.contains(ext)
        if !force {
            do {
                let samples = try await decodeWithAVFoundation(url: url, token: token)
                if !samples.isEmpty {
                    return DecodedAudio(samples: samples, container: ext.isEmpty ? "AUDIO" : ext.uppercased(), usedFFmpeg: false, streams: [], streamIndex: nil)
                }
            } catch AudioError.cancelled { throw AudioError.cancelled }
            catch { /* fall through to optional FFmpeg */ }
        }
        if let samples = try decodeWithFFmpeg(url: url, streamIndex: streamIndex, token: token) {
            let streams = probe(url: url)
            return DecodedAudio(samples: samples.samples, container: samples.container, usedFFmpeg: true, streams: streams, streamIndex: samples.streamIndex)
        }
        if streamIndex != nil { throw AudioError.unsupported("The selected audio track could not be read. Install FFmpeg to open this container.") }
        throw AudioError.unsupported("This file could not be decoded by AVFoundation. Install FFmpeg (for example with Homebrew) to open MKV, AVI or MPEG-TS files.")
    }

    // MARK: AVFoundation

    private static func decodeWithAVFoundation(url: URL, token: CancelToken?) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch { throw AudioError.decodeFailed(error.localizedDescription) }
        guard let track = tracks.first else { throw AudioError.noAudioTrack }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw AudioError.decodeFailed(error.localizedDescription) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AudioError.decodeFailed("AVAssetReader rejected the audio output.") }
        reader.add(output)
        guard reader.startReading() else { throw AudioError.decodeFailed(reader.error?.localizedDescription ?? "AVAssetReader could not start.") }

        var samples: [Float] = []
        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 {
            samples.reserveCapacity(Int(duration.seconds * 16_000))
        }
        defer { reader.cancelReading() }
        while reader.status == .reading {
            if token?.isCancelled == true { reader.cancelReading(); throw AudioError.cancelled }
            guard let buffer = output.copyNextSampleBuffer() else { break }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            if count > 0 {
                var chunk = [Float](repeating: 0, count: count)
                let status = chunk.withUnsafeMutableBytes { raw -> OSStatus in
                    guard let base = raw.baseAddress else { return -1 }
                    return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
                }
                if status == noErr { samples.append(contentsOf: chunk) }
            }
            CMSampleBufferInvalidate(buffer)
        }
        if reader.status == .failed { throw AudioError.decodeFailed(reader.error?.localizedDescription ?? "The file could not be read.") }
        if token?.isCancelled == true { throw AudioError.cancelled }
        return samples
    }

    // MARK: FFmpeg (optional external executable, never bundled)

    private static func decodeWithFFmpeg(url: URL, streamIndex: Int?, token: CancelToken?) throws -> (samples: [Float], container: String, streamIndex: Int?)? {
        guard let ffmpeg = ffmpegPath() else { return nil }
        let streams = probe(url: url)
        let chosen: AudioStreamInfo?
        if let idx = streamIndex { chosen = streams.first { $0.id == idx } ?? streams.first { $0.audioIndex == idx } }
        else { chosen = streams.first(where: { $0.defaultValue }) ?? streams.first }
        guard let stream = chosen else {
            if streams.isEmpty && !ffmpegExtensions.contains(url.pathExtension.lowercased()) { return nil }
            throw AudioError.noAudioTrack
        }
        if token?.isCancelled == true { throw AudioError.cancelled }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-v", "error", "-nostdin", "-i", url.path, "-map", "0:\(stream.id)", "-vn", "-ac", "1", "-ar", "16000", "-f", "f32le", "pipe:1"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if token?.isCancelled == true { throw AudioError.cancelled }
        guard p.terminationStatus == 0, data.count >= 4 else {
            if p.terminationStatus != 0 { throw AudioError.decodeFailed("FFmpeg could not decode the audio track (exit \(p.terminationStatus)).") }
            return nil
        }
        let count = data.count / MemoryLayout<Float>.size
        var samples = [Float](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0, count: count * 4) }
        let container = url.pathExtension.isEmpty ? "MEDIA" : url.pathExtension.uppercased()
        return (samples, container + " · FFmpeg", stream.id)
    }
}

/// Writes 16 kHz mono 16-bit PCM WAV files, used by live capture persistence and tests.
public enum WAVWriter {
    public static func write(samples: [Float], to url: URL, sampleRate: Int = 16_000) throws {
        var data = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(samples.count * 2)
        data.append(Data("RIFF".utf8)); u32(36 + byteCount); data.append(Data("WAVE".utf8))
        data.append(Data("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        data.append(Data("data".utf8)); u32(byteCount)
        var pcm = [Int16](repeating: 0, count: samples.count)
        for i in samples.indices {
            let v = max(-1, min(1, samples[i]))
            pcm[i] = Int16(v * 32767.0)
        }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Microphone capture

/// Captures the default input device, converts to 16 kHz mono float and delivers small chunks on a background queue.
public final class MicrophoneCapture: @unchecked Sendable {
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private let queue = DispatchQueue(label: "goftar.capture", qos: .userInitiated)
    public private(set) var isRunning = false

    public init() {}

    /// Requests microphone permission (first call shows the macOS prompt) and starts capture.
    public func start(onChunk: @escaping @Sendable ([Float]) -> Void, onLevel: @escaping @Sendable (Float) -> Void, onError: @escaping @Sendable (String) -> Void) async throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .denied || status == .restricted { throw AudioError.microphoneDenied }
        if status == .notDetermined {
            let granted = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) }
            }
            if !granted { throw AudioError.microphoneDenied }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.startLocked(onChunk: onChunk, onLevel: onLevel, onError: onError); cont.resume() }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    private func startLocked(onChunk: @escaping @Sendable ([Float]) -> Void, onLevel: @escaping @Sendable (Float) -> Void, onError: @escaping @Sendable (String) -> Void) throws {
        if isRunning { stopLocked() }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw AudioError.microphoneUnavailable }
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            throw AudioError.captureFailed("Could not create the 16 kHz capture format.")
        }
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw AudioError.captureFailed("Could not create the audio sample-rate converter.")
        }
        self.converter = converter
        let ratio = inFormat.sampleRate / 16_000.0
        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, _ in
            guard let self = self, self.isRunning else { return }
            let frames = Double(buffer.frameLength) / ratio
            let capacity = AVAudioFrameCount(max(64, frames + 64))
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
            var handed = false
            var err: NSError?
            let status = converter.convert(to: out, error: &err) { _, outStatus in
                if handed { outStatus.pointee = .noDataNow; return nil }
                handed = true
                outStatus.pointee = .haveData
                return buffer
            }
            if status == .error || out.frameLength == 0 { return }
            guard let ptr = out.floatChannelData?[0] else { return }
            let chunk = Array(UnsafeBufferPointer(start: ptr, count: Int(out.frameLength)))
            var sum: Float = 0
            for v in chunk { sum += v * v }
            let rms = (sum / Float(max(1, chunk.count))).squareRoot()
            onLevel(min(1, rms * 6))
            onChunk(chunk)
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw AudioError.captureFailed(error.localizedDescription)
        }
        self.engine = engine
        isRunning = true
    }

    public func stop() {
        queue.async {
            self.stopLocked()
        }
    }

    private func stopLocked() {
        isRunning = false
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        converter = nil
    }
}
