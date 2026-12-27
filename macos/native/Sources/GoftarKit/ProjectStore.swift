// SQLite project foundation. Project metadata and cues live in `projects`; every segment is a row in `segments`
// where the untouched TinyASR output (`original_text`, `original_start`, `original_end`) is stored separately
// from the editable `text`, `start` and `end` columns so user edits never overwrite the engine result.
import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum ProjectStoreError: Error, LocalizedError {
    case open(String)
    case sql(String)
    public var errorDescription: String? {
        switch self {
        case .open(let s): return "Could not open the project database: \(s)"
        case .sql(let s): return "Project database error: \(s)"
        }
    }
}

public final class ProjectStore: @unchecked Sendable {
    public static let shared = ProjectStore()
    private let queue = DispatchQueue(label: "goftar.projects")
    private var db: OpaquePointer?
    private let iso = ISO8601DateFormatter()

    public init() {}

    private func openLocked() throws -> OpaquePointer {
        if let db = db { return db }
        try AppPaths.ensure()
        var handle: OpaquePointer?
        if sqlite3_open_v2(AppPaths.databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw ProjectStoreError.open(msg)
        }
        guard let h = handle else { throw ProjectStoreError.open("could not allocate a database handle") }
        let schema = """
        PRAGMA foreign_keys = ON;
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS projects (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at REAL NOT NULL, updated_at REAL NOT NULL,
            kind TEXT NOT NULL, source_name TEXT NOT NULL, source_path TEXT, media_path TEXT,
            duration REAL NOT NULL, language_json TEXT NOT NULL, model_id TEXT NOT NULL, quality TEXT NOT NULL,
            refined INTEGER NOT NULL DEFAULT 0, offset REAL NOT NULL DEFAULT 0, cues_json TEXT,
            cue_settings_json TEXT NOT NULL, status TEXT NOT NULL, snippet TEXT NOT NULL DEFAULT ''
        );
        CREATE TABLE IF NOT EXISTS audio_selection (
            project_id TEXT PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE,
            audio_index INTEGER NOT NULL CHECK(audio_index > 0)
        );
        CREATE TABLE IF NOT EXISTS segments (
            project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
            idx INTEGER NOT NULL, id TEXT NOT NULL, start REAL NOT NULL, end REAL NOT NULL, text TEXT NOT NULL,
            original_text TEXT NOT NULL, original_start REAL NOT NULL, original_end REAL NOT NULL,
            edited INTEGER NOT NULL DEFAULT 0, refined INTEGER NOT NULL DEFAULT 0, speaker TEXT,
            timing TEXT NOT NULL DEFAULT 'exact', para_break INTEGER NOT NULL DEFAULT 1, words_json TEXT NOT NULL,
            PRIMARY KEY (project_id, idx)
        );
        INSERT OR IGNORE INTO meta(key, value) VALUES ('schema_version', '1');
        """
        if sqlite3_exec(h, schema, nil, nil, nil) != SQLITE_OK {
            let message = String(cString: sqlite3_errmsg(h))
            sqlite3_close(h)
            throw ProjectStoreError.sql(message)
        }
        db = h
        return h
    }

    private func exec(_ handle: OpaquePointer, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(err)
            throw ProjectStoreError.sql(msg)
        }
    }

    private func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String?) {
        if let v = value { sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, idx) }
    }
    private func colText(_ stmt: OpaquePointer, _ idx: Int32) -> String { sqlite3_column_text(stmt, idx).map { String(cString: $0) } ?? "" }
    private func colOptText(_ stmt: OpaquePointer, _ idx: Int32) -> String? { sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : colText(stmt, idx) }

    /// A recovered take must never overwrite an existing project or its edits.
    public func save(_ project: Project, insertOnly: Bool = false) throws {
        try queue.sync {
            let h = try openLocked()
            try exec(h, "BEGIN IMMEDIATE")
            do {
                let enc = JSONEncoder()
                let langJSON = String(data: try enc.encode(project.language), encoding: .utf8) ?? "{}"
                let cueSettingsJSON = String(data: try enc.encode(project.cueSettings), encoding: .utf8) ?? "{}"
                let cuesJSON: String? = project.cues.flatMap { try? enc.encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
                let insert = """
                INSERT INTO projects(id,name,created_at,updated_at,kind,source_name,source_path,media_path,duration,language_json,model_id,quality,refined,offset,cues_json,cue_settings_json,status,snippet)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """
                let update = """
                ON CONFLICT(id) DO UPDATE SET name=excluded.name, updated_at=excluded.updated_at, kind=excluded.kind,
                  source_name=excluded.source_name, source_path=excluded.source_path, media_path=excluded.media_path,
                  duration=excluded.duration, language_json=excluded.language_json, model_id=excluded.model_id,
                  quality=excluded.quality, refined=excluded.refined, offset=excluded.offset, cues_json=excluded.cues_json,
                  cue_settings_json=excluded.cue_settings_json, status=excluded.status, snippet=excluded.snippet
                """
                var stmt: OpaquePointer?
                let upsert = insertOnly ? insert : insert + " " + update
                guard sqlite3_prepare_v2(h, upsert, -1, &stmt, nil) == SQLITE_OK, let st = stmt else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
                defer { sqlite3_finalize(st) }
                bindText(st, 1, project.id); bindText(st, 2, project.name)
                sqlite3_bind_double(st, 3, project.createdAt.timeIntervalSince1970); sqlite3_bind_double(st, 4, project.updatedAt.timeIntervalSince1970)
                bindText(st, 5, project.kind.rawValue); bindText(st, 6, project.sourceName); bindText(st, 7, project.sourcePath); bindText(st, 8, project.mediaPath)
                sqlite3_bind_double(st, 9, project.duration); bindText(st, 10, langJSON); bindText(st, 11, project.modelId)
                bindText(st, 12, project.quality.rawValue); sqlite3_bind_int(st, 13, project.refined ? 1 : 0); sqlite3_bind_double(st, 14, project.offset)
                bindText(st, 15, cuesJSON); bindText(st, 16, cueSettingsJSON); bindText(st, 17, project.status.rawValue); bindText(st, 18, project.snippet)
                guard sqlite3_step(st) == SQLITE_DONE else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }

                try updateSelection(project, db: h)
                var del: OpaquePointer?
                guard sqlite3_prepare_v2(h, "DELETE FROM segments WHERE project_id=?", -1, &del, nil) == SQLITE_OK, let d = del else {
                    throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h)))
                }
                defer { sqlite3_finalize(d) }
                bindText(d, 1, project.id)
                guard sqlite3_step(d) == SQLITE_DONE else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
                let ins = "INSERT INTO segments(project_id,idx,id,start,end,text,original_text,original_start,original_end,edited,refined,speaker,timing,para_break,words_json) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
                var segStmt: OpaquePointer?
                guard sqlite3_prepare_v2(h, ins, -1, &segStmt, nil) == SQLITE_OK, let ss = segStmt else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
                defer { sqlite3_finalize(ss) }
                for (i, s) in project.segments.enumerated() {
                    sqlite3_reset(ss); sqlite3_clear_bindings(ss)
                    bindText(ss, 1, project.id); sqlite3_bind_int(ss, 2, Int32(i)); bindText(ss, 3, s.id)
                    sqlite3_bind_double(ss, 4, s.start); sqlite3_bind_double(ss, 5, s.end); bindText(ss, 6, s.text)
                    bindText(ss, 7, s.originalText); sqlite3_bind_double(ss, 8, s.originalStart); sqlite3_bind_double(ss, 9, s.originalEnd)
                    sqlite3_bind_int(ss, 10, s.edited ? 1 : 0); sqlite3_bind_int(ss, 11, s.refined ? 1 : 0); bindText(ss, 12, s.speaker)
                    bindText(ss, 13, s.timing); sqlite3_bind_int(ss, 14, s.paraBreakBefore ? 1 : 0)
                    bindText(ss, 15, String(data: (try? enc.encode(s.words)) ?? Data(), encoding: .utf8) ?? "[]")
                    guard sqlite3_step(ss) == SQLITE_DONE else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
                }
                try exec(h, "COMMIT")
            } catch {
                try? exec(h, "ROLLBACK")
                throw error
            }
        }
    }

    // A companion table keeps existing project rows readable by Phase Three.
    private func updateSelection(_ project: Project, db: OpaquePointer) throws {
        let sql = project.mediaAudioIndex == nil ? "DELETE FROM audio_selection WHERE project_id=?" :
            "INSERT OR REPLACE INTO audio_selection(project_id, audio_index) VALUES(?, ?)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, project.id)
        if let index = project.mediaAudioIndex { sqlite3_bind_int64(statement, 2, Int64(index)) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(db))) }
    }

    private func decodeProject(_ stmt: OpaquePointer, segments: [Segment]?) -> Project? {
        let dec = JSONDecoder()
        let id = colText(stmt, 0)
        let lang = (try? dec.decode(LanguageInfo.self, from: Data(colText(stmt, 9).utf8))) ?? LanguageInfo()
        let cueSettings = (try? dec.decode(CueSettings.self, from: Data(colText(stmt, 15).utf8))) ?? CueSettings()
        let cues: [Cue]? = colOptText(stmt, 14).flatMap { try? dec.decode([Cue].self, from: Data($0.utf8)) }
        var p = Project(
            id: id, name: colText(stmt, 1),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
            kind: ProjectKind(rawValue: colText(stmt, 4)) ?? .audio,
            sourceName: colText(stmt, 5), sourcePath: colOptText(stmt, 6), mediaPath: colOptText(stmt, 7),
            duration: sqlite3_column_double(stmt, 8), language: lang, modelId: colText(stmt, 10),
            quality: QualityMode(rawValue: colText(stmt, 11)) ?? .balanced,
            refined: sqlite3_column_int(stmt, 12) != 0, offset: sqlite3_column_double(stmt, 13),
            segments: segments ?? [], cues: cues, cueSettings: cueSettings,
            status: ProjectStatus(rawValue: colText(stmt, 16)) ?? .ready, snippet: colText(stmt, 17)
        )
        if sqlite3_column_type(stmt, 18) != SQLITE_NULL { p.mediaAudioIndex = Int(sqlite3_column_int64(stmt, 18)) }
        p.segments = segments ?? []
        return p
    }

    private func loadSegments(_ h: OpaquePointer, projectId: String) -> [Segment] {
        let sql = "SELECT id,start,end,text,original_text,original_start,original_end,edited,refined,speaker,timing,para_break,words_json FROM segments WHERE project_id=? ORDER BY idx"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt else { return [] }
        defer { sqlite3_finalize(st) }
        bindText(st, 1, projectId)
        let dec = JSONDecoder()
        var out: [Segment] = []
        while sqlite3_step(st) == SQLITE_ROW {
            let words = (try? dec.decode([Word].self, from: Data(colText(st, 12).utf8))) ?? []
            var s = Segment(id: colText(st, 0), start: sqlite3_column_double(st, 1), end: sqlite3_column_double(st, 2), text: colText(st, 3), words: [], paraBreakBefore: true)
            s.originalText = colText(st, 4); s.originalStart = sqlite3_column_double(st, 5); s.originalEnd = sqlite3_column_double(st, 6)
            s.edited = sqlite3_column_int(st, 7) != 0; s.refined = sqlite3_column_int(st, 8) != 0
            s.speaker = colOptText(st, 9); s.timing = colText(st, 10); s.paraBreakBefore = sqlite3_column_int(st, 11) != 0
            s.words = words
            out.append(s)
        }
        return out
    }

    public func referencesMedia(_ path: String) throws -> Bool {
        try queue.sync {
            let h = try openLocked()
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(h, "SELECT 1 FROM projects WHERE media_path=? LIMIT 1", -1, &statement, nil) == SQLITE_OK,
                  let statement else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, path)
            switch sqlite3_step(statement) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h)))
            }
        }
    }

    public func load(_ id: String) throws -> Project? {
        try queue.sync {
            let h = try openLocked()
            var stmt: OpaquePointer?
            let sql = "SELECT id,name,created_at,updated_at,kind,source_name,source_path,media_path,duration,language_json,model_id,quality,refined,offset,cues_json,cue_settings_json,status,snippet,(SELECT audio_index FROM audio_selection WHERE project_id=projects.id) FROM projects WHERE id=?"
            guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
            defer { sqlite3_finalize(st) }
            bindText(st, 1, id)
            let result = sqlite3_step(st)
            if result == SQLITE_DONE { return nil }
            guard result == SQLITE_ROW else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
            let segs = loadSegments(h, projectId: id)
            return decodeProject(st, segments: segs)
        }
    }

    public func all() throws -> [Project] {
        try queue.sync {
            let h = try openLocked()
            var stmt: OpaquePointer?
            let sql = "SELECT id,name,created_at,updated_at,kind,source_name,source_path,media_path,duration,language_json,model_id,quality,refined,offset,cues_json,cue_settings_json,status,snippet,(SELECT audio_index FROM audio_selection WHERE project_id=projects.id) FROM projects ORDER BY updated_at DESC"
            guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
            defer { sqlite3_finalize(st) }
            var out: [Project] = []
            while sqlite3_step(st) == SQLITE_ROW {
                let id = colText(st, 0)
                let segs = loadSegments(h, projectId: id)
                if var p = decodeProject(st, segments: segs) {
                    p.segments = segs
                    out.append(p)
                }
            }
            return out
        }
    }

    public func delete(_ id: String) throws {
        try queue.sync {
            let h = try openLocked()
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(h, "DELETE FROM projects WHERE id=?", -1, &stmt, nil) == SQLITE_OK, let st = stmt else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
            defer { sqlite3_finalize(st) }
            bindText(st, 1, id)
            guard sqlite3_step(st) == SQLITE_DONE else { throw ProjectStoreError.sql(String(cString: sqlite3_errmsg(h))) }
        }
    }

    public func count() -> Int {
        (try? queue.sync { () -> Int in
            let h = try openLocked()
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(h, "SELECT COUNT(*) FROM projects", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
        }) ?? 0
    }

    /// Counts segments whose editable text differs from the untouched engine text (used by diagnostics and tests).
    public func editedSegmentCount() -> Int {
        (try? queue.sync { () -> Int in
            let h = try openLocked()
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(h, "SELECT COUNT(*) FROM segments WHERE text != original_text", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
        }) ?? 0
    }
}
