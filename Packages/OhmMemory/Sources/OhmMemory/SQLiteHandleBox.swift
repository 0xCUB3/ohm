import Foundation
import SQLite3

/// Why one of memory's databases could not be opened, read or written.
public enum MemoryDatabaseError: Error, Sendable, Equatable {
    case sqlite(code: Int32, message: String)
    case invalidPath(String)

    /// Whether the file itself is damaged, so an index made from other files can only start anew.
    var isCorruption: Bool {
        guard case .sqlite(let code, _) = self else { return false }
        return [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xFF)
    }
}

/// One SQLite connection with the statements it prepared. Its owner opens it, isolates it and decides when it closes.
final class SQLiteHandleBox: @unchecked Sendable {
    // MARK: - Types

    enum Value {
        case text(String?)
        case number(Int64)
        case real(Double?)
        case blob(Data)
    }

    /// The row a statement is on, valid until the statement moves on.
    struct Row {
        // MARK: - Variables

        let statement: OpaquePointer

        // MARK: - Actions - Reading

        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func number(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func flag(_ column: Int32) -> Bool { number(column) != 0 }
        func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func optionalReal(_ column: Int32) -> Double? { isNull(column) ? nil : real(column) }
        func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: real(column)) }
        func optionalDate(_ column: Int32) -> Date? { isNull(column) ? nil : date(column) }
        func optionalText(_ column: Int32) -> String? { isNull(column) ? nil : text(column) }

        /// The whole text, whatever bytes it holds.
        func text(_ column: Int32) -> String {
            guard let bytes = sqlite3_column_text(statement, column) else { return "" }
            return String(
                decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, column))),
                as: UTF8.self)
        }

        func blob(_ column: Int32) -> Data? {
            sqlite3_column_blob(statement, column).map {
                Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, column)))
            }
        }

        /// Whether the column holds `value`, compared in place so a skipped row allocates nothing.
        func holds(_ value: String, in column: Int32) -> Bool {
            guard let bytes = sqlite3_column_text(statement, column) else { return value.isEmpty }
            let count = Int(sqlite3_column_bytes(statement, column))
            return value.utf8.withContiguousStorageIfAvailable {
                $0.count == count && (count == 0 || memcmp(bytes, $0.baseAddress, count) == 0)
            } ?? (text(column) == value)
        }
    }

    // MARK: - Static Variables

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    // MARK: - Variables

    private var pointer: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    var isOpen: Bool { pointer != nil }
    var lastInsertedID: Int64 { pointer.map(sqlite3_last_insert_rowid) ?? 0 }
    /// How many rows the last statement itself changed, without what its triggers did.
    var changeCount: Int { Int(pointer.map(sqlite3_changes) ?? 0) }

    // MARK: - Initializers

    deinit { close() }

    // MARK: - Actions - Lifecycle

    func connect(to path: String, flags: Int32) throws {
        let code = sqlite3_open_v2(path, &pointer, flags, nil)
        guard code == SQLITE_OK else {
            let error = failure(code)
            close()
            throw error
        }
    }

    /// Finalizes every statement and closes the connection. Answers whether there was one.
    @discardableResult
    func close() -> Bool {
        for statement in statements.values { sqlite3_finalize(statement) }
        statements.removeAll()
        guard let pointer else { return false }
        sqlite3_close_v2(pointer)
        self.pointer = nil
        return true
    }

    // MARK: - Actions - Statements

    /// Runs statements that take no values and give no rows, one after another.
    func exec(_ sql: String) throws {
        let code = sqlite3_exec(pointer, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw failure(code) }
    }

    func execute(_ sql: String, _ values: [Value] = []) throws {
        try forEachRow(sql, values) { _ in }
    }

    func rows<T>(_ sql: String, _ values: [Value] = [], _ read: (Row) throws -> T) throws -> [T] {
        var results: [T] = []
        try forEachRow(sql, values) { results.append(try read($0)) }
        return results
    }

    /// The number a statement such as a count gives, or 0 for none.
    func scalar(_ sql: String, _ values: [Value] = []) throws -> Int64 {
        try rows(sql, values) { $0.number(0) }.first ?? 0
    }

    func forEachRow(_ sql: String, _ values: [Value] = [], _ body: (Row) throws -> Void) throws {
        let statement = try prepared(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (index, value) in values.enumerated() {
            let code = Self.bind(value, to: statement, at: Int32(index + 1))
            guard code == SQLITE_OK else { throw failure(code) }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try body(Row(statement: statement))
            case SQLITE_DONE: return
            case let code: throw failure(code)
            }
        }
    }

    func transaction<T>(immediate: Bool = true, _ body: () throws -> T) throws -> T {
        try exec(immediate ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v3(pointer, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil)
        guard code == SQLITE_OK, let statement else { throw failure(code) }
        statements[sql] = statement
        return statement
    }

    /// Text is bound by its length in bytes, so nothing after a NUL is lost.
    private static func bind(_ value: Value, to statement: OpaquePointer, at slot: Int32) -> Int32 {
        switch value {
        case .text(let text?):
            text.withCString {
                sqlite3_bind_text64(statement, slot, $0, UInt64(text.utf8.count), transient, UInt8(SQLITE_UTF8))
            }
        case .number(let number): sqlite3_bind_int64(statement, slot, number)
        case .real(let number?): sqlite3_bind_double(statement, slot, number)
        case .blob(let bytes):
            bytes.withUnsafeBytes {
                sqlite3_bind_blob64(statement, slot, $0.baseAddress, UInt64($0.count), transient)
            }
        case .text(nil), .real(nil): sqlite3_bind_null(statement, slot)
        }
    }

    private func failure(_ code: Int32) -> MemoryDatabaseError {
        .sqlite(code: code, message: String(cString: sqlite3_errmsg(pointer)))
    }
}

extension MemoryFileStamp {
    // MARK: - Variables

    var values: [SQLiteHandleBox.Value] {
        [device, inode, size, modifiedNanoseconds, changedNanoseconds].map(SQLiteHandleBox.Value.number)
    }

    // MARK: - Initializers

    /// Reads the five columns that `values` wrote, from `column` on.
    init(_ row: SQLiteHandleBox.Row, from column: Int32) {
        self.init(
            device: row.number(column), inode: row.number(column + 1), size: row.number(column + 2),
            modifiedNanoseconds: row.number(column + 3), changedNanoseconds: row.number(column + 4))
    }
}
