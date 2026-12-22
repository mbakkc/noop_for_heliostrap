import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

public struct StoreError: Error, LocalizedError {
    let message: String
    public var errorDescription: String? { "The database reported: \(message)" }
}

/// The few SQLite calls this app needs. Not thread-safe: `Store` owns it.
final class SQLite {
    enum Value {
        case int(Int), real(Double), text(String), null

        init(_ value: Int?) { self = value.map { .int($0) } ?? .null }
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(statement, i)) }
        func real(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
        func text(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
        func optionalInt(_ i: Int32) -> Int? { sqlite3_column_type(statement, i) == SQLITE_NULL ? nil : int(i) }
    }

    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    init(path: String) throws {
        guard sqlite3_open(path, &handle) == SQLITE_OK else {
            let error = lastError
            sqlite3_close(handle)
            throw error
        }
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(handle)
    }

    private var lastError: StoreError { StoreError(message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no database") }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw lastError }
    }

    func run(_ sql: String, _ values: Value...) throws { try query(sql, values) { _ in } }

    func query(_ sql: String, _ values: [Value] = [], row: (Row) throws -> Void) throws {
        let statement = try prepared(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (i, value) in values.enumerated() {
            let at = Int32(i + 1)
            let result: Int32
            switch value {
            case .int(let v): result = sqlite3_bind_int64(statement, at, Int64(v))
            case .real(let v): result = sqlite3_bind_double(statement, at, v)
            case .null: result = sqlite3_bind_null(statement, at)
            case .text(let v):
                // SQLITE_TRANSIENT: SQLite copies the string before this returns.
                result = sqlite3_bind_text(statement, at, v, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard result == SQLITE_OK else { throw lastError }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(Row(statement: statement))
            case SQLITE_DONE: return
            default: throw lastError
            }
        }
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let statement = statements[sql] { return statement }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw lastError }
        statements[sql] = statement
        return statement
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
