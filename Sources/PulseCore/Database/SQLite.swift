import Foundation
import SQLite3

/// Errors surfaced by the SQLite wrapper. Messages include SQLite's own error text.
public enum SQLiteError: Error, CustomStringConvertible {
    case open(String)
    case prepare(String, sql: String)
    case step(String, sql: String)
    case bind(String)

    public var description: String {
        switch self {
        case .open(let m): return "SQLite open failed: \(m)"
        case .prepare(let m, let sql): return "SQLite prepare failed: \(m) — \(sql.prefix(160))"
        case .step(let m, let sql): return "SQLite step failed: \(m) — \(sql.prefix(160))"
        case .bind(let m): return "SQLite bind failed: \(m)"
        }
    }
}

private let SQLITE_TRANSIENT_PTR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A single result row. Column access by name.
public struct Row {
    public let values: [String: Any]

    public func string(_ key: String) -> String? { values[key] as? String }
    public func int(_ key: String) -> Int? {
        if let v = values[key] as? Int64 { return Int(v) }
        if let v = values[key] as? Double { return Int(v) }
        return nil
    }
    public func int64(_ key: String) -> Int64? { values[key] as? Int64 }
    public func double(_ key: String) -> Double? {
        if let v = values[key] as? Double { return v }
        if let v = values[key] as? Int64 { return Double(v) }
        return nil
    }
    public func bool(_ key: String) -> Bool { (int(key) ?? 0) != 0 }
    public func date(_ key: String) -> Date? { double(key).map { Date(timeIntervalSince1970: $0) } }
    public func data(_ key: String) -> Data? { values[key] as? Data }
    public func stringArray(_ key: String) -> [String] { JSON.decodeArray(string(key)) }
}

/// Thin, thread-safe wrapper around the SQLite C API.
public final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String

    public init(path: String) throws {
        self.path = path
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SQLiteError.open(msg)
        }
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;")
    }

    deinit { sqlite3_close_v2(handle) }

    private var errorMessage: String { String(cString: sqlite3_errmsg(handle)) }

    /// Executes one or more statements without parameters.
    public func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? errorMessage
            sqlite3_free(err)
            throw SQLiteError.step(msg, sql: sql)
        }
    }

    private func prepare(_ sql: String, _ params: [Any?]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteError.prepare(errorMessage, sql: sql)
        }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch p {
            case nil: rc = sqlite3_bind_null(stmt, idx)
            case let v as Int: rc = sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: rc = sqlite3_bind_int64(stmt, idx, v)
            case let v as Int32: rc = sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Bool: rc = sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
            case let v as Double: rc = sqlite3_bind_double(stmt, idx, v)
            case let v as Date: rc = sqlite3_bind_double(stmt, idx, v.timeIntervalSince1970)
            case let v as String: rc = sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT_PTR)
            case let v as Data:
                rc = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), SQLITE_TRANSIENT_PTR) }
            case let v as [String]: rc = sqlite3_bind_text(stmt, idx, JSON.encode(v), -1, SQLITE_TRANSIENT_PTR)
            default:
                rc = sqlite3_bind_text(stmt, idx, String(describing: p!), -1, SQLITE_TRANSIENT_PTR)
            }
            if rc != SQLITE_OK {
                sqlite3_finalize(stmt)
                throw SQLiteError.bind(errorMessage)
            }
        }
        return stmt
    }

    /// Runs a statement that returns no rows.
    @discardableResult
    public func run(_ sql: String, _ params: [Any?] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteError.step(errorMessage, sql: sql)
        }
        return Int(sqlite3_changes(handle))
    }

    /// Runs a query and returns all rows.
    public func query(_ sql: String, _ params: [Any?] = []) throws -> [Row] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var rows: [Row] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw SQLiteError.step(errorMessage, sql: sql) }
            var dict: [String: Any] = [:]
            let count = sqlite3_column_count(stmt)
            for c in 0..<count {
                let name = String(cString: sqlite3_column_name(stmt, c))
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: dict[name] = sqlite3_column_int64(stmt, c)
                case SQLITE_FLOAT: dict[name] = sqlite3_column_double(stmt, c)
                case SQLITE_TEXT: dict[name] = String(cString: sqlite3_column_text(stmt, c))
                case SQLITE_BLOB:
                    if let p = sqlite3_column_blob(stmt, c) {
                        dict[name] = Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, c)))
                    }
                default: break
                }
            }
            rows.append(Row(values: dict))
        }
        return rows
    }

    public func scalarInt(_ sql: String, _ params: [Any?] = []) throws -> Int {
        guard let row = try query(sql, params).first, let first = row.values.values.first else { return 0 }
        if let v = first as? Int64 { return Int(v) }
        if let v = first as? Double { return Int(v) }
        return 0
    }

    public var lastInsertRowID: Int64 {
        lock.lock(); defer { lock.unlock() }
        return sqlite3_last_insert_rowid(handle)
    }

    /// Runs `body` inside a transaction; rolls back if it throws.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public var userVersion: Int {
        get { (try? scalarInt("PRAGMA user_version")) ?? 0 }
        set { try? execute("PRAGMA user_version = \(newValue)") }
    }
}
