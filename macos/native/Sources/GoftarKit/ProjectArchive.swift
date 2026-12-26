// Portable transcript backup archive (JSON). Media files are not embedded; a restored project keeps
// its metadata, cues, speaker labels and separate original/edited text, and receives fresh IDs so
// importing can never overwrite an existing project.
import Foundation

public struct ProjectArchive: Codable, Sendable {
    public var schema: String
    public var exportedAt: Date
    public var app: String
    public var appVersion: String
    public var project: Project

    public init(schema: String = ProjectArchiveCodec.schema, exportedAt: Date = Date(), app: String = AppInfo.name, appVersion: String = AppInfo.version, project: Project) {
        self.schema = schema
        self.exportedAt = exportedAt
        self.app = app
        self.appVersion = appVersion
        self.project = project
    }
}

public enum ProjectArchiveError: Error, LocalizedError, Sendable {
    case invalidFormat
    case unsupportedSchema(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .invalidFormat: return "This file is not a Goftar Studio transcript backup."
        case .unsupportedSchema(let s): return "This backup uses an unsupported schema: \(s)."
        case .empty: return "The backup file is empty."
        }
    }
}

public enum ProjectArchiveCodec {
    public static let schema = "goftar.project-archive.v1"

    public static func encode(_ project: Project, date: Date = Date()) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        let archive = ProjectArchive(exportedAt: date, project: project)
        let data = try enc.encode(archive)
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func decode(_ text: String) throws -> ProjectArchive {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ProjectArchiveError.empty }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = text.data(using: .utf8), let archive = try? dec.decode(ProjectArchive.self, from: data) else {
            throw ProjectArchiveError.invalidFormat
        }
        guard archive.schema == schema else { throw ProjectArchiveError.unsupportedSchema(archive.schema) }
        guard archive.project.segments.allSatisfy({ !$0.id.isEmpty }) else { throw ProjectArchiveError.invalidFormat }
        return archive
    }

    /// Validates and sanitizes an imported project, assigning fresh IDs for the project, segments and cues.
    public static func restoredCopy(from archive: ProjectArchive, date: Date = Date(), nameSuffix: String = "") -> Project {
        var p = archive.project
        p.id = "prj-" + UUID().uuidString.lowercased()
        p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Imported transcript" : p.name + nameSuffix
        p.createdAt = date
        p.updatedAt = date
        // A path from another Mac or backup location cannot be trusted; drop it if it does not exist.
        if let m = p.mediaPath, !FileManager.default.fileExists(atPath: m) { p.mediaPath = nil }
        p.sourcePath = nil
        p.status = p.status == .transcribing ? .ready : p.status
        var seenSeg = Set<String>()
        p.segments = p.segments.map { s in
            var c = s
            let start = max(0, s.start)
            c.start = start
            c.end = max(start, s.end)
            c.originalStart = max(0, s.originalStart)
            c.originalEnd = max(c.originalStart, s.originalEnd)
            c.speaker = (s.speaker ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s.speaker
            if c.id.isEmpty || seenSeg.contains(c.id) { c.id = "seg-" + UUID().uuidString.lowercased() }
            seenSeg.insert(c.id)
            return c
        }
        if let cues = p.cues {
            var seenCue = Set<String>()
            p.cues = cues.map { c in
                var copy = c
                copy.start = max(0, c.start)
                copy.end = max(copy.start, c.end)
                if copy.id.isEmpty || seenCue.contains(copy.id) { copy.id = "cue-" + UUID().uuidString.lowercased() }
                seenCue.insert(copy.id)
                return copy
            }
        }
        p.offset = max(-3600, min(3600, p.offset))
        return p
    }
}
