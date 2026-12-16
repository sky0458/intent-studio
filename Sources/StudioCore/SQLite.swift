import Foundation
import SQLite3

/// Confined to its store's caller. No sharing handles or statements across queues.
final class SQLite {
    private let handle: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ url: URL) throws {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let opened = database else {
            let message = String(cString: sqlite3_errmsg(database))
            sqlite3_close(database)
            throw StudioError.database(message)
        }
        handle = opened
        sqlite3_busy_timeout(opened, 2_000)
        try execute("PRAGMA foreign_keys = ON; PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL;")
    }

    deinit { sqlite3_close(handle) }

    private var error: StudioError { .database(String(cString: sqlite3_errmsg(handle))) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }

    func transaction<T>(readOnly: Bool = false, _ body: () throws -> T) throws -> T {
        try execute(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    func run(_ sql: String, _ bindings: [String?] = []) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw error }
        defer { sqlite3_finalize(statement) }
        guard Int(sqlite3_bind_parameter_count(statement)) == bindings.count else {
            throw StudioError.database("参数数量不正确")
        }
        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            if let value {
                guard !value.utf8.contains(0) else { throw StudioError.invalid("内容含有 NUL 字符。") }
                guard sqlite3_bind_text(statement, index, value, -1, Self.transient) == SQLITE_OK else { throw error }
            } else if sqlite3_bind_null(statement, index) != SQLITE_OK { throw error }
        }
        var rows = [[String]]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                rows.append((0 ..< sqlite3_column_count(statement)).map { index in
                    sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
                })
            default: throw error
            }
        }
    }

    func records<T: Decodable>(_ sql: String, _ bindings: [String?] = []) throws -> [T] {
        let decoder = JSONDecoder()
        return try run(sql, bindings).map { try decoder.decode(T.self, from: Data($0[0].utf8)) }
    }

    func record<T: Decodable>(_ sql: String, _ bindings: [String?] = []) throws -> T {
        let values: [T] = try records(sql, bindings)
        guard let value = values.first else { throw StudioError.missing }
        return value
    }

    func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
}
