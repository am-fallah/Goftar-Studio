// Inspect actual local tracks. AVFoundation is the primary decoder even when the
// filename looks unfamiliar. Unsupported input falls back to the bundled reader.
import Foundation
import AVFoundation
import CoreMedia

public struct AudioStreamInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: Int            // zero-based stream index, including video
    public var audioIndex: Int    // one-based audio track number
    public var codec: String
    public var channels: Int
    public var language: String?
    public var title: String?
    public var defaultValue: Bool
    public var decodable: Bool
}

public struct MediaInspection: Sendable {
    public let streams: [AudioStreamInfo]
    public let video: Bool
    public let duration: Double
    public let container: String
    public let native: Bool

    public var preferred: AudioStreamInfo? {
        streams.first(where: { $0.defaultValue && $0.decodable }) ?? streams.first(where: \.decodable) ?? streams.first
    }
}

public struct DecodedAudio: Sendable {
    public let pcm: PCMSource
    public let inspection: MediaInspection
    public let streamIndex: Int
    public var container: String { inspection.container }
    public var usedFFmpeg: Bool { !inspection.native }
    public var streams: [AudioStreamInfo] { inspection.streams }
    public var duration: Double { pcm.duration }
}

public enum AudioDecoder {
    public static var bundledReaderAvailable: Bool { MediaReader.executable != nil }

    static func check(_ token: CancelToken?) throws {
        if token?.isCancelled == true || Task.isCancelled { throw AudioError.cancelled }
    }

    private static func localAsset(_ url: URL) throws -> AVURLAsset {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw AudioError.invalidMedia
        }
        return AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
    }

    // Display labels only. The reader choice and track metadata never depend on the suffix.
    static func container(_ url: URL, fallback: String) -> String {
        guard let file = try? FileHandle(forReadingFrom: url) else { return fallback }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 4096), header.count >= 12 else { return fallback }
        let magic = String(decoding: header.prefix(4), as: UTF8.self)
        let type = String(decoding: header[8..<12], as: UTF8.self)
        if magic == "RIFF" { return type == "AVI " ? "AVI" : type == "WAVE" ? "WAV" : "RIFF" }
        if magic == "FORM", type == "AIFF" || type == "AIFC" { return "AIFF" }
        if header.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) {
            return header.prefix(512).range(of: Data("webm".utf8)) == nil ? "MKV" : "WebM"
        }
        if header[4..<8].elementsEqual("ftyp".utf8) {
            if type == "qt  " { return "MOV" }
            if type.hasPrefix("M4A") { return "M4A" }
            return "MP4"
        }
        if magic == "fLaC" { return "FLAC" }
        if magic == "OggS" { return "Ogg" }
        if magic.hasPrefix("ID3") && fallback != "MPEGTS" { return "MP3" }
        if fallback == "MPEGTS" { return "MPEG-TS" }
        return fallback
    }

    public static func inspect(url: URL, token: CancelToken? = nil) async throws -> MediaInspection {
        try check(token)
        let asset = try localAsset(url)
        let tracks = (try? await asset.load(.tracks)) ?? []
        var streams: [AudioStreamInfo] = []
        for (index, track) in tracks.enumerated() where track.mediaType == .audio {
            try check(token)
            let formats = try? await track.load(.formatDescriptions)
            let description = formats?.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            let code = (description?.mFormatID ?? 0).bigEndian
            let name = withUnsafeBytes(of: code) { String(decoding: $0, as: UTF8.self) }
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).uppercased()
            let language = try? await track.load(.languageCode)
            let enabled = (try? await track.load(.isEnabled)) ?? streams.isEmpty
            streams.append(AudioStreamInfo(id: index, audioIndex: streams.count + 1, codec: name.isEmpty ? "PCM" : name,
                                           channels: Int(description?.mChannelsPerFrame ?? 0), language: language,
                                           title: nil, defaultValue: enabled, decodable: true))
        }
        try check(token)
        if !streams.isEmpty {
            let time = (try? await asset.load(.duration))?.seconds ?? 0
            let video = tracks.contains { $0.mediaType == .video }
            return MediaInspection(streams: streams, video: video, duration: time.isFinite ? max(0, time) : 0,
                                   container: container(url, fallback: video ? "VIDEO" : "AUDIO"), native: true)
        }
        if !bundledReaderAvailable && tracks.contains(where: { $0.mediaType == .video }) { throw AudioError.noAudioTrack }
        return try await MediaReader.probe(url, token: token)
    }

    public static func decode(url: URL, streamIndex: Int? = nil, token: CancelToken? = nil,
                              inspection existing: MediaInspection? = nil) async throws -> DecodedAudio {
        try check(token)
        var info: MediaInspection
        if let existing { info = existing } else { info = try await inspect(url: url, token: token) }
        let choice: AudioStreamInfo?
        if let streamIndex { choice = info.streams.first { $0.id == streamIndex } }
        else { choice = info.preferred }
        guard var selected = choice else { throw AudioError.unavailableTrack }
        if info.native {
            do {
                let pcm = try await nativeDecode(url: url, track: selected, token: token)
                return DecodedAudio(pcm: pcm, inspection: info, streamIndex: selected.id)
            } catch AudioError.cancelled { throw AudioError.cancelled }
            catch AudioError.storage { throw AudioError.storage }
            catch {
                // Some containers expose a track that CoreAudio cannot decode.
                // Match by audio ordinal only when both readers agree on track count.
                try check(token)
                let other = try await MediaReader.probe(url, token: token)
                guard other.streams.count == info.streams.count,
                      let match = other.streams.first(where: { $0.audioIndex == selected.audioIndex }) else {
                    throw AudioError.unavailableTrack
                }
                info = other
                selected = match
            }
        }
        guard selected.decodable else { throw AudioError.unsupportedCodec }
        let pcm = try await MediaReader.decode(url, index: selected.id, token: token)
        return DecodedAudio(pcm: pcm, inspection: info, streamIndex: selected.id)
    }

    private static func nativeDecode(url: URL, track: AudioStreamInfo, token: CancelToken?) async throws -> PCMSource {
        let asset = try localAsset(url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.indices.contains(track.audioIndex - 1) else { throw AudioError.unavailableTrack }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000.0, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let selected = tracks[track.audioIndex - 1]
        let trackEnd = try? await selected.load(.timeRange).end.seconds
        let output = AVAssetReaderTrackOutput(track: selected, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AudioError.unsupportedCodec }
        reader.add(output)
        try check(token)
        guard reader.startReading() else { throw AudioError.invalidMedia }
        defer { reader.cancelReading() }
        let file = try ScratchAudio.open()
        var written = 0
        while reader.status == .reading {
            try check(token)
            guard let buffer = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(buffer) }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length % 4 == 0 else { throw AudioError.invalidMedia }
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            if pts.isFinite, pts >= 0, pts < Double(Int.max / 64000) {
                let gap = Int((pts * 16_000).rounded()) - written
                if gap > (written == 0 ? 1 : 640), gap <= 16_000 * 600 {
                    written += gap
                    do { try file.seek(toOffset: UInt64(written * 4)) } catch { throw AudioError.storage }
                }
            }
            var offset = 0
            while offset < length {
                let size = min(65536, length - offset)
                var chunk = Data(count: size)
                let status = chunk.withUnsafeMutableBytes { raw -> OSStatus in
                    CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: size, destination: raw.baseAddress!)
                }
                guard status == noErr else { throw AudioError.invalidMedia }
                do { try file.write(contentsOf: chunk) } catch { throw AudioError.storage }
                offset += size
                written += size / 4
            }
        }
        try check(token)
        guard reader.status == .completed else { throw AudioError.invalidMedia }
        // AVAssetReader can report success on a short prefix of a PCM AVI.
        // Compare with this track, never a potentially much longer video.
        if let end = trackEnd, end.isFinite, end - Double(written) / 16_000 > 0.25 {
            throw AudioError.invalidMedia
        }
        return try PCMSource(file: file)
    }
}
