import Foundation
import CM170Core
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite)
import CSQLite
#endif

public struct SQLiteError: Error, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Recordings stored in a local SQLite database (WAL mode, every sample committed immediately).
///
/// Schema:
///   recordings(id TEXT PK, kind TEXT, start_ts REAL, end_ts REAL NULL)       end_ts NULL = in progress
///   samples(id INTEGER PK, recording_id TEXT, ts REAL, db_tenths INTEGER, weighting TEXT)
///   settings(key TEXT PK, value TEXT)
/// A unique partial index guarantees at most one in-progress recording at the database level.
public final class SQLiteRecordingStore: RecordingStore {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public static func defaultURL(fileName: String = "recordings.sqlite") throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("CM170 Meter", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName)
    }

    public init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close(db)
            throw SQLiteError(message: "Cannot open database: \(msg)")
        }
        sqlite3_busy_timeout(db, 5000)
        try exec("PRAGMA journal_mode = WAL")
        try exec("PRAGMA synchronous = FULL")
        try migrate()
    }

    deinit { sqlite3_close(db) }

    private func migrate() throws {
        try exec("""
            CREATE TABLE IF NOT EXISTS recordings(
                id TEXT PRIMARY KEY NOT NULL,
                kind TEXT NOT NULL CHECK(kind IN ('manual','scheduled')),
                start_ts REAL NOT NULL,
                end_ts REAL);
            CREATE TABLE IF NOT EXISTS samples(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                recording_id TEXT NOT NULL REFERENCES recordings(id) ON DELETE CASCADE,
                ts REAL NOT NULL,
                db_tenths INTEGER NOT NULL,
                weighting TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS samples_by_recording ON samples(recording_id, ts);
            CREATE UNIQUE INDEX IF NOT EXISTS one_active_recording ON recordings((1)) WHERE end_ts IS NULL;
            CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
            PRAGMA user_version = 1;
            """)
    }

    // MARK: RecordingStore

    public func createRecording(_ r: Recording) throws {
        try run("INSERT INTO recordings(id, kind, start_ts, end_ts) VALUES(?,?,?,?)") { s in
            s.bind(1, r.id.uuidString); s.bind(2, r.kind.rawValue)
            s.bind(3, r.start.timeIntervalSince1970)
            if let e = r.end { s.bind(4, e.timeIntervalSince1970) } else { s.bindNull(4) }
        }
    }

    public func finishRecording(id: UUID, end: Date) throws {
        try run("UPDATE recordings SET end_ts = ? WHERE id = ?") { s in
            s.bind(1, end.timeIntervalSince1970); s.bind(2, id.uuidString)
        }
    }

    public func addSample(_ sample: Sample, to id: UUID) throws {
        try run("INSERT INTO samples(recording_id, ts, db_tenths, weighting) VALUES(?,?,?,?)") { s in
            s.bind(1, id.uuidString); s.bind(2, sample.timestamp.timeIntervalSince1970)
            s.bind(3, sample.tenths); s.bind(4, sample.weighting.rawValue)
        }
    }

    private static let recordingColumns = """
        SELECT r.id, r.kind, r.start_ts, r.end_ts,
               (SELECT COUNT(*) FROM samples x WHERE x.recording_id = r.id) FROM recordings r
        """

    public func recordings() throws -> [Recording] {
        try query(Self.recordingColumns + " ORDER BY r.start_ts DESC", bind: { _ in }, row: Self.recording)
    }

    public func recording(id: UUID) throws -> Recording? {
        try query(Self.recordingColumns + " WHERE r.id = ?", bind: { $0.bind(1, id.uuidString) },
                  row: Self.recording).first
    }

    public func unfinishedRecordings() throws -> [Recording] {
        try query(Self.recordingColumns + " WHERE r.end_ts IS NULL ORDER BY r.start_ts", bind: { _ in },
                  row: Self.recording)
    }

    public func samples(for id: UUID) throws -> [Sample] {
        try query("SELECT ts, db_tenths, weighting FROM samples WHERE recording_id = ? ORDER BY ts, id",
                  bind: { $0.bind(1, id.uuidString) }) { s in
            Sample(timestamp: Date(timeIntervalSince1970: s.double(0)), tenths: s.int(1),
                   weighting: s.text(2) == "C" ? .c : .a)
        }
    }

    public func lastSampleDate(for id: UUID) throws -> Date? {
        try query("SELECT MAX(ts) FROM samples WHERE recording_id = ?", bind: { $0.bind(1, id.uuidString) }) { s in
            s.isNull(0) ? nil : Date(timeIntervalSince1970: s.double(0))
        }.first ?? nil
    }

    public func sampleCount(for id: UUID) throws -> Int {
        try query("SELECT COUNT(*) FROM samples WHERE recording_id = ?", bind: { $0.bind(1, id.uuidString) }) {
            $0.int(0)
        }.first ?? 0
    }

    public func setting(_ key: String) throws -> String? {
        try query("SELECT value FROM settings WHERE key = ?", bind: { $0.bind(1, key) }) { $0.text(0) }.first
    }

    public func setSetting(_ key: String, _ value: String?) throws {
        if let value = value {
            try run("INSERT INTO settings(key, value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value = excluded.value") { s in
                s.bind(1, key); s.bind(2, value)
            }
        } else {
            try run("DELETE FROM settings WHERE key = ?") { $0.bind(1, key) }
        }
    }

    private static func recording(_ s: Statement) -> Recording {
        Recording(id: UUID(uuidString: s.text(0)) ?? UUID(),
                  kind: RecordingKind(rawValue: s.text(1)) ?? .manual,
                  start: Date(timeIntervalSince1970: s.double(2)),
                  end: s.isNull(3) ? nil : Date(timeIntervalSince1970: s.double(3)),
                  sampleCount: s.int(4))
    }

    // MARK: SQLite plumbing

    final class Statement {
        let handle: OpaquePointer
        init(_ h: OpaquePointer) { handle = h }
        func bind(_ i: Int32, _ v: String) { sqlite3_bind_text(handle, i, v, -1, SQLITE_TRANSIENT) }
        func bind(_ i: Int32, _ v: Double) { sqlite3_bind_double(handle, i, v) }
        func bind(_ i: Int32, _ v: Int) { sqlite3_bind_int64(handle, i, Int64(v)) }
        func bindNull(_ i: Int32) { sqlite3_bind_null(handle, i) }
        func text(_ i: Int32) -> String { sqlite3_column_text(handle, i).map { String(cString: $0) } ?? "" }
        func double(_ i: Int32) -> Double { sqlite3_column_double(handle, i) }
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(handle, i)) }
        func isNull(_ i: Int32) -> Bool { sqlite3_column_type(handle, i) == SQLITE_NULL }
    }

    private func errorMessage() -> String { db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error" }

    private func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let msg = err.map { String(cString: $0) } ?? errorMessage()
            sqlite3_free(err)
            throw SQLiteError(message: msg)
        }
    }

    private func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw SQLiteError(message: errorMessage())
        }
        return Statement(s)
    }

    private func run(_ sql: String, bind: (Statement) -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare(sql)
        defer { sqlite3_finalize(s.handle) }
        bind(s)
        guard sqlite3_step(s.handle) == SQLITE_DONE else { throw SQLiteError(message: errorMessage()) }
    }

    private func query<T>(_ sql: String, bind: (Statement) -> Void, row: (Statement) -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare(sql)
        defer { sqlite3_finalize(s.handle) }
        bind(s)
        var out: [T] = []
        while true {
            let rc = sqlite3_step(s.handle)
            if rc == SQLITE_ROW { out.append(row(s)) }
            else if rc == SQLITE_DONE { break }
            else { throw SQLiteError(message: errorMessage()) }
        }
        return out
    }
}
