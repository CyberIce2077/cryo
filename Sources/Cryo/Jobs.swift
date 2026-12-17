import Foundation

/// The transcription queue: one row per meeting that's queued, being transcribed or failed, in SQLite next to the raw
/// recordings (Application Support/Cryo/jobs.sqlite). It survives quits and crashes, and `cryo mcp` reads it to see what
/// the app is doing. Only the app takes jobs, one at a time. A job that succeeds is deleted: its .md is the record.
enum Jobs {
    struct Failure {
        let reason: String
        let at: Date
    }

    /// Runs a failed job gets at launch before it's left to the user (Try Again) or to its file being replaced.
    static let tries = 3

    static func url(_ pending: URL) -> URL { pending.deletingLastPathComponent().appendingPathComponent("jobs.sqlite") }
    private static let schema = """
        CREATE TABLE IF NOT EXISTS jobs(
            name TEXT PRIMARY KEY,
            source TEXT,                          -- a file to import; NULL for a recording, whose tracks are in pending
            state TEXT NOT NULL DEFAULT 'queued', -- queued, running or failed
            error TEXT,
            attempts INTEGER NOT NULL DEFAULT 0,
            queued REAL NOT NULL,
            finished REAL);
        """

    private static func open(_ pending: URL) throws -> DB { try DB(url(pending), schema: schema) }

    /// Reading never creates the file.
    private static func read(_ pending: URL, _ sql: String, _ args: Any?...) -> [[Any?]] {
        guard FileManager.default.fileExists(atPath: url(pending).path), let db = try? open(pending) else { return [] }
        return (try? db.rows(sql, args: args)) ?? []
    }

    /// Queued, unless it's queued or running already. A failed one is queued again with fresh tries when `again`
    /// (its file was replaced, or the user chose Try Again).
    static func add(_ name: String, source: URL? = nil, again: Bool = true, pending: URL = Meetings.pending) {
        _ = try? open(pending).rows("""
            INSERT INTO jobs(name, source, queued) VALUES (?1, ?2, ?3)
            ON CONFLICT(name) DO UPDATE SET state = 'queued', source = ?2, error = NULL, attempts = 0, queued = ?3, finished = NULL
            WHERE state = 'failed' AND ?4
            """, name, source?.path, Date().timeIntervalSince1970, again ? 1 : 0)
    }

    /// The oldest queued job, now running. Jobs whose files are gone (deleted while they waited) are dropped.
    static func take(pending: URL = Meetings.pending) -> (name: String, source: URL?)? {
        guard let db = try? open(pending) else { return nil }
        while let r = (try? db.rows("SELECT name, source FROM jobs WHERE state = 'queued' ORDER BY queued, rowid LIMIT 1"))?.first,
              let name = r[0] as? String {
            let source = (r[1] as? String).map { URL(fileURLWithPath: $0) }
            if FileManager.default.fileExists(atPath: (source ?? pending.appendingPathComponent(name)).path) {
                guard (try? db.rows("UPDATE jobs SET state = 'running', attempts = attempts + 1 WHERE name = ?", name)) != nil else { return nil }
                return (name, source)
            }
            guard (try? db.rows("DELETE FROM jobs WHERE name = ?", name)) != nil else { return nil }
        }
        return nil
    }

    /// A success leaves no trace; a failure keeps its reason for the lists and `cryo mcp`.
    static func finish(_ name: String, error: String?, pending: URL = Meetings.pending) {
        guard let error else { return remove(name, pending: pending) }
        _ = try? open(pending).rows("UPDATE jobs SET state = 'failed', error = ?, finished = ? WHERE name = ?",
                                    error, Date().timeIntervalSince1970, name)
    }

    /// Out of the queue, whatever its state (its meeting was deleted or replaced).
    static func remove(_ name: String, pending: URL = Meetings.pending) {
        _ = read(pending, "DELETE FROM jobs WHERE name = ?", name)
    }

    static func running(pending: URL = Meetings.pending) -> String? {
        read(pending, "SELECT name FROM jobs WHERE state = 'running' LIMIT 1").first?[0] as? String
    }

    static func queued(pending: URL = Meetings.pending) -> [String] {
        read(pending, "SELECT name FROM jobs WHERE state = 'queued' ORDER BY queued, rowid").compactMap { $0[0] as? String }
    }

    static func failures(pending: URL = Meetings.pending) -> [String: Failure] {
        var out: [String: Failure] = [:]
        for r in read(pending, "SELECT name, error, finished FROM jobs WHERE state = 'failed'") {
            guard let name = r[0] as? String else { continue }
            out[name] = Failure(reason: r[1] as? String ?? "Unknown error", at: Date(timeIntervalSince1970: r[2] as? Double ?? 0))
        }
        return out
    }

    /// At launch: a job cut off by a quit or crash runs again, and so does a failed one, each while it has tries left.
    /// One that keeps crashing Cryo stops there. The marker files of the old way (up to 0.1.17) go.
    static func recover(pending: URL = Meetings.pending) {
        let support = pending.deletingLastPathComponent()
        for old in ["Failed", "transcribing"] { try? FileManager.default.removeItem(at: support.appendingPathComponent(old)) }
        guard FileManager.default.fileExists(atPath: url(pending).path), let db = try? open(pending) else { return }
        _ = try? db.rows("""
            UPDATE jobs SET state = 'failed', error = 'Cryo quit while transcribing it.', finished = ?
            WHERE state = 'running' AND attempts >= ?
            """, Date().timeIntervalSince1970, tries)
        _ = try? db.rows("UPDATE jobs SET state = 'queued', error = NULL, finished = NULL WHERE state IN ('running', 'failed') AND attempts < ?", tries)
    }
}
