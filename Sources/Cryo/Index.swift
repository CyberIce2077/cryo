import Foundation
import SQLite3

/// Full-text search over the transcripts: a SQLite FTS5 index with one row per turn. Only a cache, the .md files are
/// the truth: a missing, stale or damaged index is rebuilt from them. The app and `cryo mcp` share it, so WAL and a busy timeout.
enum Index {
    static var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Cryo/index.sqlite")
    private static let schema = """
        CREATE TABLE IF NOT EXISTS files(name TEXT PRIMARY KEY, mtime REAL, date REAL);
        CREATE VIRTUAL TABLE IF NOT EXISTS turns USING fts5(name UNINDEXED, speaker, time UNINDEXED, text, tokenize = 'porter unicode61');
        """
    private static func open() throws -> DB { try DB(url, schema: schema) }

    struct Hit {
        let meeting: String
        let date: Date
        let speaker: String
        let time: String
        let snippet: String
    }

    /// Makes the index match the folder's transcripts: new and changed files (by mtime) are read again, gone ones dropped.
    /// What a sync changed, so the app can tell the user.
    struct Changes {
        var added = 0, updated = 0, removed = 0
        var any: Bool { added + updated + removed > 0 }
    }

    /// The app runs this after any change in the meetings folder (not at launch); `cryo mcp` just reads the index.
    @discardableResult
    static func sync(folder: URL = Meetings.folder) -> Changes {
        for _ in 0..<2 {
            do {
                let db = try open()
                try db.rows("BEGIN IMMEDIATE")
                do {
                    let changes = try update(db, folder)
                    try db.rows("COMMIT")
                    return changes
                } catch {
                    _ = try? db.rows("ROLLBACK")
                    throw error
                }
            } catch let e as SQLError where e.busy {
                return Changes() // busy elsewhere; the next change in the folder syncs again
            } catch {
                for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            }
        }
        return Changes()
    }

    /// Drops one meeting right away (delete_meeting), not at the app's next sync. Never creates the index. Turns go
    /// first: if this fails halfway, the leftover files row makes the next sync clean up the rest.
    static func remove(_ name: String) {
        guard FileManager.default.fileExists(atPath: url.path), let db = try? open() else { return }
        _ = try? db.rows("DELETE FROM turns WHERE name = ?", name)
        _ = try? db.rows("DELETE FROM files WHERE name = ?", name)
    }

    private static func update(_ db: DB, _ folder: URL) throws -> Changes {
        var changes = Changes()
        var known: [String: (mtime: Double, date: Double)] = [:]
        for r in try db.rows("SELECT name, mtime, date FROM files") {
            known[r[0] as? String ?? ""] = (r[1] as? Double ?? -1, r[2] as? Double ?? -1)
        }
        var todo: [(name: String, md: URL, mtime: Double, date: Double)] = [], stale: [String] = []
        for m in Meetings.all(in: folder) {
            guard let md = m.transcript else { continue }
            let mtime = (try? md.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
            let date = m.date.timeIntervalSince1970
            let old = known.removeValue(forKey: m.name)
            if let old, old.mtime == mtime {
                if old.date != date { try db.rows("UPDATE files SET date = ? WHERE name = ?", date, m.name) }
                continue
            }
            if old != nil { stale.append(m.name) }
            old == nil ? (changes.added += 1) : (changes.updated += 1)
            todo.append((m.name, md, mtime, date))
        }
        changes.removed = known.count
        stale += known.keys
        if !stale.isEmpty {
            for name in stale { try db.rows("DELETE FROM files WHERE name = ?", name) }
            // One pass over the turns for all of them: name isn't indexed, so each delete by name would be a full scan.
            try db.rows("DELETE FROM turns WHERE name NOT IN (SELECT name FROM files)")
        }
        for t in todo {
            guard let text = try? String(contentsOf: t.md, encoding: .utf8) else { continue } // tried again next time
            try db.rows("INSERT INTO files VALUES (?, ?, ?)", t.name, t.mtime, t.date)
            for line in text.components(separatedBy: "\n") {
                if let turn = turn(line) { try db.rows("INSERT INTO turns VALUES (?, ?, ?, ?)", t.name, turn.speaker, turn.time, turn.text) }
            }
        }
        return changes
    }

    /// Best matches first, one hit per turn, matches in [brackets]. FTS5 syntax ("phrase", OR, NOT, NEAR, prefix*) on
    /// the spoken text; text that isn't valid syntax is searched as plain words. Meetings starting in from..<to.
    static func search(_ query: String, from: Date? = nil, to: Date? = nil, speaker: String? = nil, limit: Int = 20) -> [Hit] {
        match(query) { db, q in
            try db.rows("""
                SELECT turns.name, files.date, speaker, time, snippet(turns, 3, '[', ']', '…', 16)
                FROM turns JOIN files ON files.name = turns.name
                WHERE turns MATCH ?1 AND files.date >= ?2 AND files.date < ?3 AND (?4 IS NULL OR speaker = ?4)
                ORDER BY bm25(turns) LIMIT ?5
                """, q, from?.timeIntervalSince1970 ?? -.greatestFiniteMagnitude,
                to?.timeIntervalSince1970 ?? .greatestFiniteMagnitude, speaker, limit)
        }.map {
            Hit(meeting: $0[0] as? String ?? "", date: Date(timeIntervalSince1970: $0[1] as? Double ?? 0),
                speaker: $0[2] as? String ?? "", time: $0[3] as? String ?? "", snippet: $0[4] as? String ?? "")
        }
    }

    /// Meetings whose transcript has every word, each also as the start of a longer one, as typed in a search field.
    static func meetings(matching query: String) -> Set<String> {
        let words = query.split(whereSeparator: \.isWhitespace).map { quote($0) + "*" }.joined(separator: " ")
        return Set(match(words) { db, q in try db.rows("SELECT DISTINCT name FROM turns WHERE turns MATCH ?", q) }.compactMap { $0[0] as? String })
    }

    /// Runs the query on the text column (not the speaker labels), then again with each word taken literally.
    private static func match(_ query: String, _ run: (DB, String) throws -> [[Any?]]) -> [[Any?]] {
        // Searching never creates or rebuilds the index: that's the app's job.
        guard FileManager.default.fileExists(atPath: url.path), let db = try? open() else { return [] }
        let plain = query.split(whereSeparator: \.isWhitespace).map(quote).joined(separator: " ")
        for q in [query, plain] {
            if let rows = try? run(db, "text : (\(q))") { return rows }
        }
        return []
    }

    private static func quote(_ word: Substring) -> String { "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    /// "**Speaker 1** [00:01:23]: text", as Transcript.markdown writes a turn.
    static func turn(_ line: String) -> (speaker: String, time: String, text: String)? {
        guard line.hasPrefix("**"), let name = line.range(of: "** ["),
              let time = line.range(of: "]: ", range: name.upperBound..<line.endIndex) else { return nil }
        return (String(line[line.index(line.startIndex, offsetBy: 2)..<name.lowerBound]),
                String(line[name.upperBound..<time.lowerBound]), String(line[time.upperBound...]))
    }
}

struct SQLError: Error {
    let code: Int32
    var busy: Bool { code == SQLITE_BUSY || code == SQLITE_LOCKED }
}

/// Just enough SQLite: one connection, statements prepared once and reused. Shared by the app and `cryo mcp`, so WAL
/// and a busy timeout.
final class DB {
    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ url: URL, schema: String) throws {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try check(sqlite3_open(url.path, &db))
        sqlite3_busy_timeout(db, 5000)
        try check(sqlite3_exec(db, "PRAGMA journal_mode = WAL;\n" + schema, nil, nil, nil))
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close_v2(db)
    }

    private func check(_ code: Int32) throws {
        if code != SQLITE_OK, code != SQLITE_DONE { throw SQLError(code: code) }
    }

    @discardableResult
    func rows(_ sql: String, _ args: Any?...) throws -> [[Any?]] { try rows(sql, args: args) }

    @discardableResult
    func rows(_ sql: String, args: [Any?]) throws -> [[Any?]] {
        var s = statements[sql]
        if s == nil {
            try check(sqlite3_prepare_v2(db, sql, -1, &s, nil))
            statements[sql] = s
        }
        defer {
            sqlite3_reset(s)
            sqlite3_clear_bindings(s)
        }
        for (i, arg) in args.enumerated() {
            let i = Int32(i + 1)
            switch arg {
            case let v as String: sqlite3_bind_text(s, i, v, -1, DB.transient)
            case let v as Double: sqlite3_bind_double(s, i, v)
            case let v as Int: sqlite3_bind_int64(s, i, Int64(v))
            default: sqlite3_bind_null(s, i)
            }
        }
        var out: [[Any?]] = []
        while true {
            let rc = sqlite3_step(s)
            guard rc == SQLITE_ROW else {
                try check(rc)
                return out
            }
            out.append((0..<sqlite3_column_count(s)).map { c -> Any? in
                switch sqlite3_column_type(s, c) {
                case SQLITE_TEXT: String(cString: sqlite3_column_text(s, c))
                case SQLITE_NULL: nil
                default: sqlite3_column_double(s, c)
                }
            })
        }
    }
}
