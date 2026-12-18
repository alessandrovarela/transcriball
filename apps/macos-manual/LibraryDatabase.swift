import Foundation
import SQLite3

// SQLite adapter; schema and JSON payloads contain no platform-specific types.
// Every session checkpoint commits state + transcript together. WAVs stay outside SQL.
final class LibraryDatabase: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ url: URL) throws {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let error = failure(); if let db { sqlite3_close(db) }; db = nil; throw error
        }
        do {
            sqlite3_busy_timeout(db, 3000)
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=FULL")
            let version = try rows("PRAGMA user_version").first?.first ?? "0"
            guard ["0", "1", "2", "3"].contains(version) else { throw ProbeError.message("A biblioteca foi criada por uma versão mais recente.") }
            try transaction {
                try execute("CREATE TABLE IF NOT EXISTS sessions (id TEXT PRIMARY KEY, created_at TEXT NOT NULL, title TEXT NOT NULL, state TEXT NOT NULL, state_json TEXT NOT NULL, transcript_json TEXT NOT NULL, transcript_text TEXT NOT NULL)")
                try execute("CREATE INDEX IF NOT EXISTS sessions_created ON sessions(created_at DESC)")
                try execute("CREATE TABLE IF NOT EXISTS migrations (origin TEXT PRIMARY KEY, session_id TEXT NOT NULL, source_hash TEXT NOT NULL)")
                try execute("CREATE TABLE IF NOT EXISTS preferences (id INTEGER PRIMARY KEY CHECK(id=1), json TEXT NOT NULL)")
                try execute("CREATE TABLE IF NOT EXISTS exports (session_id TEXT PRIMARY KEY REFERENCES sessions(id), destination TEXT NOT NULL, status TEXT NOT NULL, error TEXT)")
                try execute("CREATE TABLE IF NOT EXISTS cleanup (session_id TEXT NOT NULL REFERENCES sessions(id),kind TEXT NOT NULL,manifest TEXT NOT NULL,status TEXT NOT NULL,error TEXT,PRIMARY KEY(session_id,kind))")
                if !(try rows("PRAGMA table_info(exports)")).contains(where: { $0[1] == "folder_name" }) {
                    try execute("ALTER TABLE exports ADD COLUMN folder_name TEXT")
                }
                try execute("PRAGMA user_version=3")
            }
            try execute("PRAGMA foreign_keys=ON")
        } catch { sqlite3_close(db); db = nil; throw error }
    }
    deinit { if let db { sqlite3_close(db) } }
    private func failure() -> Error {
        ProbeError.message("SQLite: " + (db.map { String(cString: sqlite3_errmsg($0)) } ?? "não foi possível abrir a biblioteca"))
    }
    func rows(_ sql: String, _ values: [String] = []) throws -> [[String]] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        for (i, value) in values.enumerated() {
            let result = value.withCString { sqlite3_bind_text(statement, Int32(i+1), $0, -1, transient) }
            guard result == SQLITE_OK else { throw failure() }
        }
        var result: [[String]] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { throw failure() }
            result.append((0..<sqlite3_column_count(statement)).map { i in
                sqlite3_column_text(statement, i).map { String(cString: $0) } ?? ""
            })
        }
    }
    func execute(_ sql: String, _ values: [String] = []) throws { _ = try rows(sql, values) }
    func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do { try body(); try execute("COMMIT") }
        catch { try? execute("ROLLBACK"); throw error }
    }
    static func encode(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }
    static func decode(_ text: String) throws -> [String: Any] {
        guard let result = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw ProbeError.message("Registro inválido na biblioteca.")
        }
        return result
    }
    func save(id: String, state: [String: Any], transcript: [String: Any], text: String) throws {
        try execute("INSERT INTO sessions VALUES (?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET created_at=excluded.created_at,title=excluded.title,state=excluded.state,state_json=excluded.state_json,transcript_json=excluded.transcript_json,transcript_text=excluded.transcript_text",
                    [id, state["createdAt"] as? String ?? "", state["title"] as? String ?? "", state["state"] as? String ?? "interrupted",
                     try Self.encode(state), try Self.encode(transcript), text])
    }
    func session(_ id: String) throws -> (state: [String: Any], transcript: [String: Any], text: String)? {
        guard let row = try rows("SELECT state_json,transcript_json,transcript_text FROM sessions WHERE id=?", [id]).first else { return nil }
        return (try Self.decode(row[0]), try Self.decode(row[1]), row[2])
    }
    func summaries(root: URL) throws -> [SessionSummary] {
        try rows("SELECT id,state_json FROM sessions ORDER BY created_at DESC").map {
            SessionSummary(directory: root.appendingPathComponent($0[0]), data: try Self.decode($0[1]))
        }
    }
}
