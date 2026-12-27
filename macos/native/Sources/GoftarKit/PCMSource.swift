// An immutable 16 kHz mono float stream. Media import and playback use bounded reads.
// File readers use immutable length snapshots, including while recording.
import Foundation
import Darwin

public struct PCMSource: Sendable {
    private enum Storage: Sendable {
        case memory([Float])
        case file(FileHandle)
    }
    private let storage: Storage
    public let count: Int
    public var duration: Double { Double(count) / 16_000 }

    public init(samples: [Float]) {
        storage = .memory(samples)
        count = samples.count
    }

    init(recording: FileHandle, count: Int) {
        self.count = count
        storage = .file(recording)
    }

    init(file: FileHandle) throws {
        let bytes = try file.seekToEnd()
        guard bytes > 0, bytes % 4 == 0, bytes <= Int.max else { throw AudioError.noAudioTrack }
        count = Int(bytes / 4)
        storage = .file(file)
    }

    // pread does not share a mutable offset with other readers (ASR, overview, playback).
    public func read(_ range: Range<Int>) throws -> [Float] {
        guard range.lowerBound >= 0, range.upperBound <= count else { throw AudioError.invalidMedia }
        if range.isEmpty { return [] }
        switch storage {
        case .memory(let samples): return Array(samples[range])
        case .file(let file):
            var samples = [Float](repeating: 0, count: range.count)
            try samples.withUnsafeMutableBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = pread(file.fileDescriptor, raw.baseAddress!.advanced(by: offset),
                                  raw.count - offset, off_t(range.lowerBound * 4 + offset))
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw AudioError.invalidMedia }
                    offset += n
                }
            }
            return samples
        }
    }
}

enum ScratchAudio {
    /// mkstemp uses 0600. Unlink before writing any user content, so even a crash
    /// releases the scratch data when the last descriptor closes.
    static func open() throws -> FileHandle {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Goftar-XXXXXX")
        var name = Array(url.path.utf8CString)
        let fd = mkstemp(&name)
        guard fd >= 0 else { throw AudioError.storage }
        guard unlink(name) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) != -1 else {
            Darwin.close(fd)
            throw AudioError.storage
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
