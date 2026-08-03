import Foundation
import SQLite3

enum DatabaseError: LocalizedError {
    case openFailed(path: String, message: String)
    case statementFailed(sql: String, message: String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let path, let message):
            return "Couldn't open the database (\(path)): \(message)"
        case .statementFailed(let sql, let message):
            return "SQL failed: \(message)\n\(sql)"
        }
    }
}

/// A value to bind to SQLite.
enum SQLValue {
    case null
    case text(String)
    case integer(Int64)
    case real(Double)

    init(_ value: String?) { self = value.map { .text($0) } ?? .null }
    init(_ value: Int?) { self = value.map { .integer(Int64($0)) } ?? .null }
    init(_ value: Int64?) { self = value.map { .integer($0) } ?? .null }
    init(_ value: Double?) { self = value.map { .real($0) } ?? .null }
    init(_ value: Bool) { self = .integer(value ? 1 : 0) }
    init(date: Date?) { self = date.map { .real($0.timeIntervalSince1970) } ?? .null }
}

/// Column access for one result row.
struct SQLRow {
    fileprivate let statement: OpaquePointer

    private func isNull(_ index: Int32) -> Bool {
        sqlite3_column_type(statement, index) == SQLITE_NULL
    }

    func text(_ index: Int32) -> String? {
        guard !isNull(index), let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: pointer)
    }

    func requiredText(_ index: Int32) -> String { text(index) ?? "" }

    func int(_ index: Int32) -> Int? {
        isNull(index) ? nil : Int(sqlite3_column_int64(statement, index))
    }

    func requiredInt(_ index: Int32) -> Int { int(index) ?? 0 }

    func int64(_ index: Int32) -> Int64? {
        isNull(index) ? nil : sqlite3_column_int64(statement, index)
    }

    func double(_ index: Int32) -> Double? {
        isNull(index) ? nil : sqlite3_column_double(statement, index)
    }

    func bool(_ index: Int32) -> Bool { (int(index) ?? 0) != 0 }

    func date(_ index: Int32) -> Date? {
        double(index).map { Date(timeIntervalSince1970: $0) }
    }
}

/// A thin wrapper over Foundation/SQLite3. No third-party dependency.
///
/// The connection is opened in serialized mode (`SQLITE_OPEN_FULLMUTEX`) and additionally
/// guarded with a recursive lock on the Swift side: the scan runs in the background while the
/// first-launch read can happen on the main thread.
final class Database {
    private var handle: OpaquePointer?
    /// Recursive, so `run` can be called from inside `transaction`.
    private let lock = NSRecursiveLock()

    /// The constant that makes `sqlite3_bind_text` take a copy; it is not bridged to Swift,
    /// so it is built by hand.
    private static let transientDestructor = unsafeBitCast(
        -1, to: sqlite3_destructor_type.self
    )

    init(url: URL) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard status == SQLITE_OK, let opened = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "status \(status)"
            if handle != nil { sqlite3_close_v2(handle) }
            throw DatabaseError.openFailed(path: url.path, message: message)
        }
        self.handle = opened
    }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    /// Statements that return nothing and take no parameters (schema setup, PRAGMA).
    func executeScript(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }

        var errorPointer: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &errorPointer) != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(errorPointer)
            throw DatabaseError.statementFailed(sql: sql, message: message)
        }
    }

    @discardableResult
    func run(_ sql: String, _ values: [SQLValue] = []) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return 0 }

        let statement = try prepare(sql, values, handle: handle)
        defer { sqlite3_finalize(statement) }

        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE || status == SQLITE_ROW else {
            throw DatabaseError.statementFailed(sql: sql, message: lastErrorMessage(handle))
        }
        return Int(sqlite3_changes(handle))
    }

    func query(_ sql: String, _ values: [SQLValue] = [], row body: (SQLRow) throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }

        let statement = try prepare(sql, values, handle: handle)
        defer { sqlite3_finalize(statement) }

        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW {
                try body(SQLRow(statement: statement))
            } else if status == SQLITE_DONE {
                return
            } else {
                throw DatabaseError.statementFailed(sql: sql, message: lastErrorMessage(handle))
            }
        }
    }

    /// Runs the body inside a single transaction, rolling back if it throws.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }

        try executeScript("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try executeScript("COMMIT")
            return result
        } catch {
            try? executeScript("ROLLBACK")
            throw error
        }
    }

    // MARK: - Helpers

    private func prepare(
        _ sql: String,
        _ values: [SQLValue],
        handle: OpaquePointer
    ) throws -> OpaquePointer {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK,
              let statement = prepared
        else {
            let message = lastErrorMessage(handle)
            sqlite3_finalize(prepared)
            throw DatabaseError.statementFailed(sql: sql, message: message)
        }

        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .null:
                sqlite3_bind_null(statement, index)
            case .text(let string):
                sqlite3_bind_text(statement, index, string, -1, Self.transientDestructor)
            case .integer(let number):
                sqlite3_bind_int64(statement, index, number)
            case .real(let number):
                sqlite3_bind_double(statement, index, number)
            }
        }
        return statement
    }

    private func lastErrorMessage(_ handle: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(handle))
    }
}
