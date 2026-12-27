// An unfinished take has a single owner and a stable identity across launches.
// Audio is the original 16 kHz microphone stream. Its file length is the clock.
import Foundation
import Darwin

public struct RecordingSettings: Codable, Sendable {
    public let started: Date
    public let requestedLanguage: String
    public let candidates: String?
    public var language: String
    public var model: String
    public var detected: String?
    public let quality: QualityMode
    public let lowCPU: Bool
    public let cues: CueSettings
    public var refined = false
    fileprivate let version: Int
    fileprivate let format: String

    public init(started: Date = Date(), requestedLanguage: String, candidates: String?, language: String,
                model: String, quality: QualityMode, lowCPU: Bool, cues: CueSettings) {
        self.started = started
        self.requestedLanguage = requestedLanguage
        self.candidates = candidates
        self.language = language
        self.model = model
        self.quality = quality
        self.lowCPU = lowCPU
        self.cues = cues
        version = 1
        format = "f32le/16000/mono"
    }
}

public enum RecordingIssue: Error, LocalizedError, Sendable, Equatable {
    case space, write, backlog, limit, conflict, unavailable
    case interrupted(String)

    public var errorDescription: String? {
        switch self {
        case .space: return tr("recording.space")
        case .write: return tr("recording.write")
        case .backlog: return tr("recording.backlog")
        case .limit: return tr("recording.limit")
        case .conflict: return tr("recording.conflict")
        case .unavailable: return tr("recovery.unavailable")
        case .interrupted(let message): return message
        }
    }
}

public struct InterruptedRecording: Identifiable, Sendable {
    public var id: UUID { journal.id }
    public let journal: RecordingJournal
    public let settings: RecordingSettings
    public let source: PCMSource
    public let missingSettings: Bool
}

public final class RecordingJournal: Sendable {
    public static var root: URL { AppPaths.supportDir.appendingPathComponent("Recovery", isDirectory: true) }
    public let id: UUID
    public let directory: URL
    public var projectID: String { "prj-" + id.uuidString.lowercased() }
    public var mediaURL: URL { AppPaths.mediaDir.appendingPathComponent("take-\(id.uuidString).wav") }
    private var audioURL: URL { directory.appendingPathComponent("audio.f32") }
    private var checksumURL: URL { directory.appendingPathComponent("audio.sha256") }
    private var preparedURL: URL { directory.appendingPathComponent("final.wav") }
    private var metadata: URL { directory.appendingPathComponent("info.json") }
    private var transcript: URL { directory.appendingPathComponent("committed.jsonl") }
    private let file: FileHandle

    private init(id: UUID, directory: URL, fd: Int32) {
        self.id = id
        self.directory = directory
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    public static func create(id: UUID, settings: RecordingSettings) throws -> RecordingJournal {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try requireDirectory(root)
        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            // O_EXLOCK is a nonblocking, process-lifetime lease. An interrupted
            // writer releases it automatically, even on SIGKILL.
            let flags = O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK
            let fd = open(dir.appendingPathComponent("audio.f32").path, flags, 0o600)
            guard fd >= 0 else { throw errno == ENOSPC ? RecordingIssue.space : .write }
            let journal = RecordingJournal(id: id, directory: dir, fd: fd)
            try journal.checkSpace(samples: 0)
            try journal.update(settings)
            return journal
        } catch {
            // Only our new, empty directory can reach here. Capture has not begun.
            try? removeJournalFiles(in: dir)
            throw error
        }
    }

    public func update(_ settings: RecordingSettings) throws {
        try JSONEncoder().encode(settings).write(to: metadata, options: .atomic)
    }

    public func source(through count: Int) -> PCMSource { PCMSource(recording: file, count: count) }

    public func sampleCount() throws -> Int {
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == 0 || info.st_size >= 4, info.st_size / 4 <= WAVWriter.maximumSamples else {
            throw RecordingIssue.unavailable
        }
        // A short final write can leave one to three bytes of an incomplete sample.
        return Int(info.st_size / 4)
    }

    public func checkSpace(samples: Int, availableBytes: Int64? = nil) throws {
        var disk = statfs()
        guard fstatfs(file.fileDescriptor, &disk) == 0 else { throw RecordingIssue.write }
        let available = availableBytes ?? Int64(disk.f_bavail) * Int64(disk.f_bsize)
        // Leave room for the published WAV, plus metadata, SQLite and a final sync.
        guard available >= Int64(samples) * 2 + 8 * 1024 * 1024 else { throw RecordingIssue.space }
    }

    // Only the serial recording writer appends. pread() on an earlier snapshot
    // cannot move this offset. Never publish a buffer until the write succeeds.
    public func append(_ samples: [Float], at start: Int) throws {
        guard start >= 0, samples.count <= WAVWriter.maximumSamples - start else { throw RecordingIssue.limit }
        try samples.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = pwrite(file.fileDescriptor, bytes.baseAddress!.advanced(by: sent),
                               bytes.count - sent, off_t(start * 4 + sent))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw errno == ENOSPC ? RecordingIssue.space : .write }
                sent += n
            }
        }
    }

    public func synchronize() throws {
        try file.synchronize()
    }

    // One complete newline-delimited transaction per batch of final words.
    // The final TinyPAR replacement is recoverable without rewriting the log.
    public func checkpoint(_ events: [LiveEvent]) throws {
        let committed = events.filter { $0.isCommit || $0.isReplace }
        guard !committed.isEmpty else { return }
        var data = try JSONEncoder().encode(committed)
        data.append(0x0a)
        let fd = open(transcript.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecordingIssue.write }
        let log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? log.close() }
        try log.write(contentsOf: data)
        try log.synchronize()
    }

    public func committedWords() throws -> [AsrWord] {
        guard try Self.regularFile(transcript) != nil else { return [] }
        let duration = Double(try sampleCount()) / 16_000
        let data = try Data(contentsOf: transcript, options: .mappedIfSafe)
        var words = [AsrWord](), partial = [AsrWord]()
        var start = data.startIndex
        for end in data.indices where data[end] == 0x0a {
            let events = try JSONDecoder().decode([LiveEvent].self, from: data[start..<end])
            // Only a torn last line is expected after a crash. A malformed
            // transaction must not silently erase the recovered transcript.
            guard !events.isEmpty, events.allSatisfy({ event in
                guard event.isCommit || event.isReplace, let batch = event.words else { return false }
                return batch.allSatisfy { $0.start >= 0 && $0.end >= $0.start && $0.end <= duration + 1 }
            }) else { throw RecordingIssue.unavailable }
            _ = AsrEngine.applyLiveEvents(events, committed: &words, partial: &partial)
            start = end + 1
        }
        return words
    }

    private static func regularFile(_ url: URL) throws -> stat? {
        var value = stat()
        if lstat(url.path, &value) != 0 {
            if errno == ENOENT { return nil }
            throw RecordingIssue.unavailable
        }
        guard value.st_mode & S_IFMT == S_IFREG else { throw RecordingIssue.conflict }
        return value
    }

    private static func requireDirectory(_ url: URL) throws {
        var value = stat()
        guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFDIR else {
            throw RecordingIssue.conflict
        }
    }

    private func verifyLease() throws {
        try Self.requireDirectory(Self.root)
        try Self.requireDirectory(directory)
        var held = stat()
        guard fstat(file.fileDescriptor, &held) == 0,
              let current = try Self.regularFile(audioURL),
              current.st_dev == held.st_dev, current.st_ino == held.st_ino else { throw RecordingIssue.conflict }
    }

    // A mismatch between two copies alone cannot tell us which one is damaged.
    // Seal the original once, after capture stops and before conversion begins.
    private func checkOriginal(sealIfMissing: Bool = false) throws {
        if let info = try Self.regularFile(checksumURL) {
            guard info.st_size == 64, try String(contentsOf: checksumURL, encoding: .utf8) == Hashing.sha256(fileAt: audioURL)
            else { throw RecordingIssue.unavailable }
        } else if sealIfMissing {
            try Hashing.sha256(fileAt: audioURL).write(to: checksumURL, atomically: true, encoding: .utf8)
        }
    }

    private func ownsPublishedFile() throws -> Bool {
        guard let published = try Self.regularFile(mediaURL) else { return false }
        guard let staged = try Self.regularFile(preparedURL), staged.st_dev == published.st_dev,
              staged.st_ino == published.st_ino else { throw RecordingIssue.conflict }
        return true
    }

    // A hard link publishes a fully written WAV without replacing another file.
    // Keeping the other name in the journal proves ownership after a crash.
    public func prepareWAV(store: ProjectStore = .shared) throws {
        try verifyLease()
        let count = try sampleCount()
        guard count > 0 else { throw RecordingIssue.unavailable }
        let source = source(through: count)
        let published = try ownsPublishedFile()
        let prior = try Self.regularFile(preparedURL)
        if prior != nil, try WAVWriter.matches(preparedURL, source: source) {
            if published { return }
        } else {
            if let prior {
                guard prior.st_size <= 44 + count * 2, try Self.regularFile(checksumURL) != nil,
                      try store.load(projectID) == nil,
                      try !store.referencesMedia(mediaURL.path) else { throw RecordingIssue.conflict }
            }
            try checkOriginal(sealIfMissing: prior == nil)
            if published {
                guard try ownsPublishedFile(), unlink(mediaURL.path) == 0 else { throw RecordingIssue.conflict }
            }
            try WAVWriter.write(source: source, to: preparedURL)
        }
        guard try Self.regularFile(preparedURL)?.st_size == off_t(44 + count * 2) else { throw RecordingIssue.write }
        try FileManager.default.createDirectory(at: AppPaths.mediaDir, withIntermediateDirectories: true)
        guard link(preparedURL.path, mediaURL.path) == 0 else { throw RecordingIssue.write }
    }

    public func export(to destination: URL) throws {
        let target = destination.standardizedFileURL.resolvingSymlinksInPath().path
        let support = AppPaths.supportDir.standardizedFileURL.resolvingSymlinksInPath().path
        guard !target.hasPrefix(support + "/") else { throw RecordingIssue.conflict }
        try WAVWriter.write(source: source(through: sampleCount()), to: destination)
    }

    public func save(_ project: Project, store: ProjectStore) throws {
        guard project.id == projectID, project.mediaPath == mediaURL.path,
              project.duration == Double(try sampleCount()) / 16_000 else { throw RecordingIssue.conflict }
        try prepareWAV(store: store)
        try store.save(project, insertOnly: true)
        // The transaction is the point of no return. A subsequent launch also
        // recognizes this exact file and project if cleanup was interrupted.
        try? resolve()
    }

    public func discard(store: ProjectStore) throws {
        guard try !store.referencesMedia(mediaURL.path), try store.load(projectID) == nil else {
            throw RecordingIssue.conflict
        }
        try resolve(discarding: true)
    }

    private static func isConversionPart(_ name: String) -> Bool {
        name.hasPrefix(".take-") && name.hasSuffix(".tmp") &&
            UUID(uuidString: String(name.dropFirst(6).dropLast(4))) != nil
    }

    // Validate the entire directory before cleanup. Never recurse, follow a
    // link, or remove an unrelated item that happens to be next to a take.
    private static func journalFiles(in dir: URL) throws -> [URL] {
        try requireDirectory(dir)
        let entries = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        for entry in entries {
            let name = entry.lastPathComponent
            guard ["audio.f32", "audio.sha256", "committed.jsonl", "info.json", "final.wav"].contains(name) || isConversionPart(name),
                  try regularFile(entry) != nil else { throw RecordingIssue.conflict }
        }
        return entries
    }

    private static func removeJournalFiles(in dir: URL) throws {
        for entry in try journalFiles(in: dir) {
            guard unlink(entry.path) == 0 else { throw RecordingIssue.write }
        }
        guard rmdir(dir.path) == 0 else { throw RecordingIssue.write }
    }

    private func resolve(discarding: Bool = false) throws {
        try verifyLease()
        _ = try Self.journalFiles(in: directory)
        let done = Self.root.appendingPathComponent(".resolved-" + id.uuidString, isDirectory: true)
        if discarding, try ownsPublishedFile(), unlink(mediaURL.path) != 0 { throw RecordingIssue.write }
        try FileManager.default.moveItem(at: directory, to: done)
        try? Self.removeJournalFiles(in: done)
    }

    public static func interrupted(store: ProjectStore) throws -> (items: [InterruptedRecording], unreadable: Bool) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return ([], false) }
        try requireDirectory(root)
        let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var items = [InterruptedRecording]()
        var unreadable = false
        for dir in entries {
            let name = dir.lastPathComponent
            var folder = stat()
            guard lstat(dir.path, &folder) == 0, folder.st_mode & S_IFMT == S_IFDIR else { continue }
            if name.hasPrefix(".resolved-"), UUID(uuidString: String(name.dropFirst(10))) != nil {
                do { try removeJournalFiles(in: dir) } catch { unreadable = true }
                continue
            }
            guard let id = UUID(uuidString: name) else { continue }
            let audio = dir.appendingPathComponent("audio.f32")
            let fd = open(audio.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK)
            if fd < 0 {
                if errno != EWOULDBLOCK && fm.fileExists(atPath: dir.path) { unreadable = true }
                continue
            }
            let journal = RecordingJournal(id: id, directory: dir, fd: fd)
            do {
                let count = try journal.sampleCount()
                try journal.checkOriginal()
                if count == 0 {
                    if try regularFile(journal.transcript) == nil, try regularFile(journal.preparedURL) == nil,
                       try regularFile(journal.mediaURL) == nil {
                        try journal.resolve()
                    } else { unreadable = true }
                    continue
                }
                if let project = try? store.load(journal.projectID), project.mediaPath == journal.mediaURL.path,
                   (try? journal.ownsPublishedFile()) == true,
                   (try? WAVWriter.matches(journal.mediaURL, source: journal.source(through: count))) == true {
                    try journal.resolve()
                    continue
                }
                // A failed conversion is disposable. Only the original stream
                // and complete, atomically renamed files can be authoritative.
                for part in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                    where isConversionPart(part.lastPathComponent) {
                    if (try? regularFile(part)) != nil { _ = unlink(part.path) }
                }
                let saved = try regularFile(journal.metadata).flatMap { info -> RecordingSettings? in
                    guard info.st_size <= 64 * 1024 else { return nil }
                    return try? JSONDecoder().decode(RecordingSettings.self, from: Data(contentsOf: journal.metadata))
                }
                if let saved, saved.version != 1 || saved.format != "f32le/16000/mono" {
                    unreadable = true
                    continue
                }
                let settings = saved ?? RecordingSettings(
                    started: Date(timeIntervalSince1970: Double(folder.st_birthtimespec.tv_sec)),
                    requestedLanguage: "auto", candidates: nil, language: "fa", model: "fa",
                    quality: .balanced, lowCPU: false, cues: CueSettings())
                items.append(InterruptedRecording(journal: journal, settings: settings,
                                                  source: journal.source(through: count), missingSettings: saved == nil))
            } catch { unreadable = true }
        }
        return (items.sorted { $0.settings.started < $1.settings.started }, unreadable)
    }
}
