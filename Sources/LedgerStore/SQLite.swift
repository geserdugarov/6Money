import CSQLite
import Foundation

public struct SQLiteError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let message: String

    public var description: String { "SQLite error \(code): \(message)" }
}

extension SQLiteError: LocalizedError {
    public var errorDescription: String? { "The ledger file could not be updated. (\(description))" }
}

enum SQLiteValue {
    case text(String)
    case integer(Int)
    case null

    static func optional(_ value: String?) -> SQLiteValue {
        value.map(SQLiteValue.text) ?? .null
    }

    static func optional(_ value: Int?) -> SQLiteValue {
        value.map(SQLiteValue.integer) ?? .null
    }

    static func flag(_ value: Bool) -> SQLiteValue {
        .integer(value ? 1 : 0)
    }
}

struct SQLiteRow {
    fileprivate let statement: OpaquePointer

    /// The column's text at its full stored length. Reading it as a C string would stop at
    /// the first NUL, and valid UTF-8 from an imported file can hold one.
    func text(_ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
    }

    func string(_ column: Int32) -> String {
        text(column) ?? ""
    }

    func int(_ column: Int32) -> Int {
        Int(sqlite3_column_int64(statement, column))
    }

    func optionalInt(_ column: Int32) -> Int? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : int(column)
    }

    func bool(_ column: Int32) -> Bool {
        int(column) != 0
    }
}

/// A thin wrapper over one SQLite connection with cached statements.
final class SQLiteDatabase {
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(path, &handle, flags, nil)
        guard code == SQLITE_OK else {
            let failure = error(code)
            sqlite3_close_v2(handle)
            handle = nil
            throw failure
        }
        // Another connection to the same file may hold a lock for a moment. Wait for it
        // instead of failing the read or the write.
        sqlite3_busy_timeout(handle, 5_000)
        try execute("PRAGMA foreign_keys = ON")
    }

    deinit {
        for statement in statements.values {
            sqlite3_finalize(statement)
        }
        sqlite3_close_v2(handle)
    }

    /// Runs one or more statements that take no bindings and return no rows.
    func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw error(code) }
    }

    func run(_ sql: String, _ values: [SQLiteValue] = []) throws {
        let statement = try prepared(sql)
        defer { reset(statement) }
        try bind(values, to: statement)
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else { throw error(code) }
    }

    func query<T>(
        _ sql: String, _ values: [SQLiteValue] = [], map: (SQLiteRow) throws -> T
    ) throws -> [T] {
        let statement = try prepared(sql)
        defer { reset(statement) }
        try bind(values, to: statement)
        var rows: [T] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW {
                rows.append(try map(SQLiteRow(statement: statement)))
            } else if code == SQLITE_DONE {
                return rows
            } else {
                throw error(code)
            }
        }
    }

    func scalarInt(_ sql: String, _ values: [SQLiteValue] = []) throws -> Int {
        try query(sql, values) { $0.int(0) }.first ?? 0
    }

    /// Commits `body` as one unit, or rolls every statement back when it throws.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try within("BEGIN IMMEDIATE", body)
    }

    /// Runs the queries in `body` against one committed state of the file. Without this,
    /// another connection could commit between two of them.
    func readTransaction<T>(_ body: () throws -> T) throws -> T {
        try within("BEGIN DEFERRED", body)
    }

    private func within<T>(_ begin: String, _ body: () throws -> T) throws -> T {
        try execute(begin)
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw error(code) }
        statements[sql] = statement
        return statement
    }

    private func reset(_ statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    private func bind(_ values: [SQLiteValue], to statement: OpaquePointer) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .text(let text):
                // The byte count is passed, since a length of -1 would cut the text at a NUL.
                code = text.withCString {
                    sqlite3_bind_text(statement, index, $0, Int32(text.utf8.count), transient)
                }
            case .integer(let integer): code = sqlite3_bind_int64(statement, index, Int64(integer))
            case .null: code = sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else { throw error(code) }
        }
    }

    private func error(_ code: Int32) -> SQLiteError {
        let message = handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "unknown"
        return SQLiteError(code: code, message: message)
    }
}
