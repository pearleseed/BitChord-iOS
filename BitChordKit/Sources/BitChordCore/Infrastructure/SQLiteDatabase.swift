import Foundation
import SQLite3
import os

/// A bound parameter value for a prepared SQLite statement.
public enum SQLiteValue: Sendable, Hashable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

/// Errors thrown by ``SQLiteDatabase`` and ``SQLiteSyncDatabase`` operations.
public enum SQLiteError: Error, LocalizedError, Sendable {
    case openFailed(path: String, message: String)
    case prepareFailed(sql: String, message: String)
    case stepFailed(sql: String, code: Int32, message: String)
    case execFailed(sql: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let path, let message):
            return "Failed to open SQLite database at \(path): \(message)"
        case .prepareFailed(let sql, let message):
            return "Failed to prepare SQLite statement '\(sql)': \(message)"
        case .stepFailed(let sql, let code, let message):
            return "SQLite step failed (\(code)) for '\(sql)': \(message)"
        case .execFailed(let sql, let message):
            return "SQLite exec failed for '\(sql)': \(message)"
        }
    }
}

/// Async actor wrapper around a SQLite3 database with WAL mode, foreign keys,
/// and `user_version` schema migrations.
public actor SQLiteDatabase {
    private let handle: SQLiteHandle
    public let url: URL

    /// Opens or creates the SQLite database at `url` and runs pending migrations.
    public init(
        url: URL,
        excludeFromBackup: Bool = false,
        migrations: [String] = []
    ) throws {
        self.url = url
        self.handle = try SQLiteHandle(url: url, excludeFromBackup: excludeFromBackup, migrations: migrations)
    }

    deinit {
        handle.close()
    }

    /// Executes a non-returning SQL statement with optional bound parameters.
    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        try handle.execute(sql, bindings: bindings)
    }

    /// Runs a query and maps each returned row via `transform`.
    public func query<Row: Sendable>(
        _ sql: String,
        bindings: [SQLiteValue] = [],
        _ transform: @Sendable (SQLiteRow) throws -> Row
    ) throws -> [Row] {
        try handle.query(sql, bindings: bindings, transform)
    }

    /// Executes `work` inside an `IMMEDIATE` transaction, rolling back on error.
    public func transaction<T: Sendable>(_ work: @Sendable (SQLiteConnection) throws -> T) throws -> T {
        try handle.transaction(work)
    }

    /// Flushes WAL frames into the main database file cleanly.
    public func checkpoint() {
        handle.checkpoint()
    }
}

/// Lock-serialized synchronous wrapper around a SQLite3 database sharing
/// the same WAL, backup exclusion, and migration engine as ``SQLiteDatabase``.
public final class SQLiteSyncDatabase: Sendable {
    private let state: OSAllocatedUnfairLock<SQLiteHandle>
    public let url: URL

    /// Opens or creates the SQLite database at `url` and runs pending migrations.
    public init(
        url: URL,
        excludeFromBackup: Bool = false,
        migrations: [String] = []
    ) throws {
        self.url = url
        let handle = try SQLiteHandle(url: url, excludeFromBackup: excludeFromBackup, migrations: migrations)
        self.state = OSAllocatedUnfairLock(initialState: handle)
    }

    deinit {
        state.withLock { $0.close() }
    }

    /// Executes a non-returning SQL statement with optional bound parameters.
    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        try state.withLock { try $0.execute(sql, bindings: bindings) }
    }

    /// Runs a query and maps each returned row via `transform`.
    public func query<Row>(
        _ sql: String,
        bindings: [SQLiteValue] = [],
        _ transform: (SQLiteRow) throws -> Row
    ) throws -> [Row] {
        try state.withLockUnchecked { try $0.query(sql, bindings: bindings, transform) }
    }

    /// Executes `work` inside an `IMMEDIATE` transaction, rolling back on error.
    public func transaction<T>(_ work: (SQLiteConnection) throws -> T) throws -> T {
        try state.withLockUnchecked { try $0.transaction(work) }
    }

    /// Flushes WAL frames into the main database file cleanly.
    public func checkpoint() {
        state.withLock { $0.checkpoint() }
    }
}

private final class SQLiteHandle: @unchecked Sendable {
    private var db: OpaquePointer?
    private let url: URL

    init(url: URL, excludeFromBackup: Bool, migrations: [String]) throws {
        self.url = url
        try Self.prepareParentDirectory(for: url, excludeFromBackup: excludeFromBackup)

        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(url.path, &opened, flags, nil)
        guard result == SQLITE_OK, let handle = opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(result)"
            if let opened { sqlite3_close(opened) }
            throw SQLiteError.openFailed(path: url.path, message: message)
        }
        self.db = handle

        sqlite3_busy_timeout(handle, 5_000)
        try Self.executeRaw(handle, sql: "PRAGMA journal_mode = WAL;")
        try Self.executeRaw(handle, sql: "PRAGMA synchronous = NORMAL;")
        try Self.executeRaw(handle, sql: "PRAGMA foreign_keys = ON;")

        if excludeFromBackup {
            Self.applyBackupExclusion(to: url)
        }

        if !migrations.isEmpty {
            try Self.applyMigrations(handle, migrations: migrations)
        }
    }

    func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    func execute(_ sql: String, bindings: [SQLiteValue]) throws {
        let handle = try requireHandle()
        try Self.executeStatement(handle, sql: sql, bindings: bindings)
    }

    func query<Row>(
        _ sql: String,
        bindings: [SQLiteValue],
        _ transform: (SQLiteRow) throws -> Row
    ) throws -> [Row] {
        let handle = try requireHandle()
        return try Self.queryStatement(handle, sql: sql, bindings: bindings, transform)
    }

    func transaction<T>(_ work: (SQLiteConnection) throws -> T) throws -> T {
        let handle = try requireHandle()
        try Self.executeRaw(handle, sql: "BEGIN IMMEDIATE TRANSACTION;")
        do {
            let result = try work(SQLiteConnection(db: handle))
            try Self.executeRaw(handle, sql: "COMMIT;")
            return result
        } catch {
            try? Self.executeRaw(handle, sql: "ROLLBACK;")
            throw error
        }
    }

    func checkpoint() {
        guard let db else { return }
        sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
    }

    private func requireHandle() throws -> OpaquePointer {
        guard let db else {
            throw SQLiteError.openFailed(path: url.path, message: "Database handle closed")
        }
        return db
    }

    private static func prepareParentDirectory(for url: URL, excludeFromBackup: Bool) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        if excludeFromBackup {
            applyBackupExclusion(to: dir)
        }
    }

    private static func applyBackupExclusion(to url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    private static func applyMigrations(_ db: OpaquePointer, migrations: [String]) throws {
        let currentVersion = try queryUserVersion(db)
        guard currentVersion < migrations.count else { return }
        for index in currentVersion..<migrations.count {
            try executeRaw(db, sql: "BEGIN IMMEDIATE TRANSACTION;")
            do {
                try executeRaw(db, sql: migrations[index])
                try executeRaw(db, sql: "PRAGMA user_version = \(index + 1);")
                try executeRaw(db, sql: "COMMIT;")
            } catch {
                try? executeRaw(db, sql: "ROLLBACK;")
                throw error
            }
        }
    }

    private static func queryUserVersion(_ db: OpaquePointer) throws -> Int {
        var stmt: OpaquePointer?
        let sql = "PRAGMA user_version;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let compiled = stmt else {
            throw SQLiteError.prepareFailed(sql: sql, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(compiled) }
        guard sqlite3_step(compiled) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(compiled, 0))
    }

    fileprivate static func executeRaw(_ db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if code != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errMsg { sqlite3_free(errMsg) }
            throw SQLiteError.execFailed(sql: sql, message: msg)
        }
    }

    fileprivate static func executeStatement(
        _ db: OpaquePointer,
        sql: String,
        bindings: [SQLiteValue]
    ) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let compiled = stmt else {
            throw SQLiteError.prepareFailed(sql: sql, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(compiled) }

        try bind(bindings, to: compiled, sql: sql, db: db)
        let step = sqlite3_step(compiled)
        if step != SQLITE_DONE && step != SQLITE_ROW {
            throw SQLiteError.stepFailed(
                sql: sql,
                code: step,
                message: String(cString: sqlite3_errmsg(db))
            )
        }
    }

    fileprivate static func queryStatement<Row>(
        _ db: OpaquePointer,
        sql: String,
        bindings: [SQLiteValue],
        _ transform: (SQLiteRow) throws -> Row
    ) throws -> [Row] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let compiled = stmt else {
            throw SQLiteError.prepareFailed(sql: sql, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(compiled) }

        try bind(bindings, to: compiled, sql: sql, db: db)
        var rows: [Row] = []
        while true {
            let step = sqlite3_step(compiled)
            if step == SQLITE_ROW {
                rows.append(try transform(SQLiteRow(statement: compiled)))
            } else if step == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.stepFailed(
                    sql: sql,
                    code: step,
                    message: String(cString: sqlite3_errmsg(db))
                )
            }
        }
        return rows
    }

    private static func bind(
        _ values: [SQLiteValue],
        to stmt: OpaquePointer,
        sql: String,
        db: OpaquePointer
    ) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let col = Int32(index + 1)
            let code: Int32
            switch value {
            case .null:
                code = sqlite3_bind_null(stmt, col)
            case .integer(let int):
                code = sqlite3_bind_int64(stmt, col, int)
            case .real(let double):
                code = sqlite3_bind_double(stmt, col, double)
            case .text(let string):
                code = sqlite3_bind_text(stmt, col, string, -1, transient)
            case .blob(let data):
                code = data.withUnsafeBytes { raw in
                    sqlite3_bind_blob(stmt, col, raw.baseAddress, Int32(data.count), transient)
                }
            }
            if code != SQLITE_OK {
                throw SQLiteError.prepareFailed(sql: sql, message: String(cString: sqlite3_errmsg(db)))
            }
        }
    }
}

/// Synchronous connection passed into ``SQLiteDatabase/transaction(_:)`` or
/// ``SQLiteSyncDatabase/transaction(_:)``.
public struct SQLiteConnection {
    fileprivate let db: OpaquePointer

    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        try SQLiteHandle.executeStatement(db, sql: sql, bindings: bindings)
    }

    public func query<Row>(
        _ sql: String,
        bindings: [SQLiteValue] = [],
        _ transform: (SQLiteRow) throws -> Row
    ) throws -> [Row] {
        try SQLiteHandle.queryStatement(db, sql: sql, bindings: bindings, transform)
    }
}

/// Read-only view over the current SQLite result row.
public struct SQLiteRow {
    fileprivate let statement: OpaquePointer

    public func isNull(_ column: Int32) -> Bool {
        sqlite3_column_type(statement, column) == SQLITE_NULL
    }

    public func int64(_ column: Int32) -> Int64 {
        sqlite3_column_int64(statement, column)
    }

    public func int(_ column: Int32) -> Int {
        Int(sqlite3_column_int64(statement, column))
    }

    public func double(_ column: Int32) -> Double {
        sqlite3_column_double(statement, column)
    }

    public func string(_ column: Int32) -> String? {
        guard let cString = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: cString)
    }

    public func data(_ column: Int32) -> Data {
        let byteCount = Int(sqlite3_column_bytes(statement, column))
        guard byteCount > 0, let bytes = sqlite3_column_blob(statement, column) else {
            return Data()
        }
        return Data(bytes: bytes, count: byteCount)
    }
}
