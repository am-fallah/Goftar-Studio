// Run only the signed, bundled audio reader. Each child receives a seekable
// input descriptor, an anonymous output descriptor and a small fixed command.
import Foundation

enum MediaReader {
    static var executable: URL? {
        let bundle = Bundle.main
        let file: URL
        if bundle.bundleURL.pathExtension == "app" {
            file = bundle.bundleURL.appendingPathComponent("Contents/Helpers/GoftarMedia")
        } else {
            // SwiftPM CLI tests use the product of the same reader build.
            guard bundle.executableURL?.lastPathComponent == "goftar-bench",
                  ProcessInfo.processInfo.environment["GOFTAR_NO_FFMPEG"] != "1" else { return nil }
            file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("build/media-libraries/GoftarMedia")
        }
        return FileManager.default.isExecutableFile(atPath: file.path) ? file : nil
    }

    private struct Report: Decodable {
        let streams: [AudioStreamInfo]
        let video: Bool
        let format: String
        let duration: Double
    }

    static func probe(_ url: URL, token: CancelToken?) async throws -> MediaInspection {
        let result = try await request(url, arguments: ["probe"], token: token)
        guard try result.seekToEnd() <= 1_048_576 else { throw AudioError.invalidMedia }
        try result.seek(toOffset: 0)
        guard let data = try result.readToEnd(),
              let report = try? JSONDecoder().decode(Report.self, from: data) else { throw AudioError.invalidMedia }
        guard !report.streams.isEmpty else { throw AudioError.noAudioTrack }
        let format = report.format.split(separator: ",").first.map { $0.uppercased() } ?? "MEDIA"
        return MediaInspection(streams: report.streams, video: report.video, duration: report.duration,
                               container: AudioDecoder.container(url, fallback: format), native: false)
    }

    static func decode(_ url: URL, index: Int, token: CancelToken?) async throws -> PCMSource {
        let output = try await request(url, arguments: ["decode", String(index)], token: token)
        return try PCMSource(file: output)
    }

    private static func request(_ url: URL, arguments: [String], token: CancelToken?) async throws -> FileHandle {
        try AudioDecoder.check(token)
        guard let executable else { throw AudioError.readerUnavailable }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let output = try ScratchAudio.open()
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        child.environment = ["LC_ALL": "C"]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { throw AudioError.readerUnavailable }
        // Poll while there is work only. No pipe can fill and block a cancelled
        // decoder. A stalled file is timed out, not a long but productive decode.
        var lastSize: off_t = 0
        var lastChange = ContinuousClock.now
        var info = stat()
        do {
            while child.isRunning {
                try AudioDecoder.check(token)
                if fstat(output.fileDescriptor, &info) == 0, info.st_size != lastSize {
                    lastSize = info.st_size
                    lastChange = .now
                }
                if lastChange.duration(to: .now) > .seconds(30) { throw AudioError.invalidMedia }
                try await Task.sleep(nanoseconds: 12_000_000)
            }
        } catch {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
            throw error
        }
        try AudioDecoder.check(token)
        guard child.terminationReason == .exit else { throw AudioError.invalidMedia }
        switch child.terminationStatus {
        case 0: return output
        case 2: throw AudioError.noAudioTrack
        case 3: throw AudioError.unsupportedCodec
        case 5: throw AudioError.storage
        default: throw AudioError.invalidMedia
        }
    }
}
