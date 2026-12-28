import Foundation
import SQLite3

public enum MemorySearchIndexError: Error, Sendable, Equatable {
    case sqlite(code: Int32, message: String)
    var isCorruption: Bool {
        guard case .sqlite(let code, _) = self else { return false }
        let primary = code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }
}

/// Optional observer hook so tests can assert zero SQLite operations in Private Space.
public protocol MemorySearchIndexSpy: Sendable {
    func recordIndexOperation(_ operation: String)
}

final class SQLiteHandleBox: @unchecked Sendable {
    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    var pointer: OpaquePointer?
    var statementCache: [String: OpaquePointer] = [:]

    @discardableResult
    func close() -> Bool {
        for statement in statementCache.values { sqlite3_finalize(statement) }
        statementCache.removeAll()
        guard let pointer else { return false }
        sqlite3_close_v2(pointer)
        self.pointer = nil
        return true
    }

    func exec(_ handle: OpaquePointer, _ sql: String, makeError: (Int32, String) -> any Error) throws {
        var errmsg: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, sql, nil, nil, &errmsg)
        guard code == SQLITE_OK else {
            let msg = errmsg.map { String(cString: $0) } ?? "exec error"
            sqlite3_free(errmsg)
            throw makeError(code, msg)
        }
    }

    func preparedStatement(
        _ handle: OpaquePointer, _ sql: String, makeError: (Int32, String) -> any Error
    ) throws -> OpaquePointer {
        if let cached = statementCache[sql] { return cached }
        var stmt: OpaquePointer?
        let code = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &stmt, nil)
        guard code == SQLITE_OK, let stmt else {
            throw makeError(code, String(cString: sqlite3_errmsg(handle)))
        }
        statementCache[sql] = stmt
        return stmt
    }

    func withStatement<T>(
        _ handle: OpaquePointer, _ sql: String, makeError: (Int32, String) -> any Error,
        bind: (OpaquePointer) -> Void, _ body: (OpaquePointer) throws -> T
    ) throws -> T {
        let stmt = try preparedStatement(handle, sql, makeError: makeError)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bind(stmt)
        return try body(stmt)
    }

    func write(
        _ handle: OpaquePointer, _ sql: String, makeError: (Int32, String) -> any Error,
        bind: (OpaquePointer) -> Void
    ) throws {
        try withStatement(handle, sql, makeError: makeError, bind: bind) { stmt in
            let code = sqlite3_step(stmt)
            guard code == SQLITE_DONE else {
                throw makeError(code, String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    func queryRows<T>(
        _ handle: OpaquePointer, _ sql: String, makeError: (Int32, String) -> any Error,
        bind: (OpaquePointer) -> Void, row: (OpaquePointer) -> T
    ) throws -> [T] {
        try withStatement(handle, sql, makeError: makeError, bind: bind) { stmt in
            var results: [T] = []
            while true {
                let code = sqlite3_step(stmt)
                if code == SQLITE_ROW {
                    results.append(row(stmt))
                } else if code == SQLITE_DONE {
                    return results
                } else {
                    throw makeError(code, String(cString: sqlite3_errmsg(handle)))
                }
            }
        }
    }

    static func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        _ = value.withCString { sqlite3_bind_text(stmt, index, $0, -1, transient) }
    }

    static func textColumn(_ stmt: OpaquePointer, _ col: Int32) -> String {
        sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? ""
    }

    deinit { close() }
}

/// Disposable SQLite FTS5 search index over verified accepted Markdown files.
/// Stored separately from `browser.sqlite` and never indexes `quarantine/` or `routines/`.
public actor MemorySearchIndex {
    // MARK: - Static Variables

    private static let stopwords: Set<String> = [
        "a", "about", "an", "and", "are", "as", "at", "be", "by", "can", "did", "do", "does", "for", "from", "had",
        "has", "have", "how", "i", "in", "is", "it", "me", "my", "of", "on", "or", "our", "should", "that", "the",
        "this", "to", "was", "we", "were", "what", "when", "where", "which", "who", "why", "will", "with", "you",
        "your",
    ]

    // MARK: - Variables

    public let databaseURL: URL
    let spy: (any MemorySearchIndexSpy)?
    let handleBox = SQLiteHandleBox()
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    /// Owner -> FTS5 table name, cleared by `close()` and transaction rollback.
    var ftsTableCache: [MemoryOwner: String] = [:]

    // MARK: - Initializers

    public init(databaseURL: URL, spy: (any MemorySearchIndexSpy)? = nil) {
        self.databaseURL = databaseURL.standardizedFileURL
        self.spy = spy
    }

    // MARK: - Actions - Search

    /// Searches accepted memories using FTS5 (`porter unicode61 remove_diacritics 2`) + `bm25`.
    /// Returns `[]` immediately with zero SQLite I/O when `isPrivateSpace == true`.
    public func search(query: String, limit: Int = 10, isPrivateSpace: Bool) throws -> [MemorySearchHit] {
        guard !isPrivateSpace else { return [] }
        let expressions = Self.matchExpressions(for: query)
        guard !expressions.isEmpty else { return [] }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("search:\(query)")
        let clampedLimit = Int32(max(1, min(limit, 100)))
        var hits: [MemorySearchHit] = []
        for expression in expressions where hits.isEmpty { hits = try match(handle, expression, limit: clampedLimit) }
        return hits
    }
    private func match(_ handle: OpaquePointer, _ expression: String, limit: Int32) throws -> [MemorySearchHit] {
        // The limit is a literal: SQLite re-prepares a statement on every run when its LIMIT is a bound parameter.
        let sql = """
            SELECT path, section, block_id, snippet(doc_fts, 3, '[', ']', '...', 16), bm25(doc_fts)
            FROM doc_fts WHERE doc_fts MATCH ? ORDER BY bm25(doc_fts) ASC LIMIT \(limit)
            """
        return try queryRows(
            handle, sql,
            bind: { bindText($0, 1, expression) },
            row: { stmt in
                MemorySearchHit(
                    relativePath: textColumn(stmt, 0), section: textColumn(stmt, 1), blockID: textColumn(stmt, 2),
                    snippet: textColumn(stmt, 3), rank: sqlite3_column_double(stmt, 4))
            })
    }

    // MARK: - SQLite Helpers

    func openIfNeeded() throws -> OpaquePointer {
        if let existing = handleBox.pointer { return existing }
        spy?.recordIndexOperation("open")
        let parent = databaseURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(
            databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw MemorySearchIndexError.sqlite(code: code, message: message)
        }
        do {
            // busy_timeout first so WAL waits out locks; plain fsync because the index is disposable.
            try exec(
                handle,
                """
                PRAGMA busy_timeout=5000;
                PRAGMA checkpoint_fullfsync=OFF;
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                BEGIN;
                CREATE VIRTUAL TABLE IF NOT EXISTS doc_fts USING fts5(
                    path, section, block_id, content, tokenize='porter unicode61 remove_diacritics 2');
                \(Self.noteSchema)
                """)
            try addContentKeys(handle)
            try addFactColumns(handle)
            try exec(handle, "COMMIT;")
        } catch {
            sqlite3_close_v2(handle)
            throw error
        }
        handleBox.pointer = handle
        return handle
    }

    func inImmediateTransaction(_ handle: OpaquePointer, _ body: () throws -> Void) throws {
        try exec(handle, "BEGIN IMMEDIATE;")
        do {
            try body()
            try exec(handle, "COMMIT;")
        } catch {
            try? exec(handle, "ROLLBACK;")
            ftsTableCache.removeAll()
            throw error
        }
    }
    func exec(_ handle: OpaquePointer, _ sql: String) throws {
        try handleBox.exec(handle, sql) { MemorySearchIndexError.sqlite(code: $0, message: $1) }
    }
    func preparedStatement(_ handle: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        try handleBox.preparedStatement(handle, sql) { MemorySearchIndexError.sqlite(code: $0, message: $1) }
    }
    func write(_ handle: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void) throws {
        try handleBox.write(
            handle, sql, makeError: { MemorySearchIndexError.sqlite(code: $0, message: $1) }, bind: bind)
    }
    func queryRows<T>(
        _ handle: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void, row: (OpaquePointer) -> T
    ) throws -> [T] {
        try handleBox.queryRows(
            handle, sql, makeError: { MemorySearchIndexError.sqlite(code: $0, message: $1) }, bind: bind, row: row)
    }
    func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        SQLiteHandleBox.bindText(stmt, index, value)
    }
    func textColumn(_ stmt: OpaquePointer, _ col: Int32) -> String { SQLiteHandleBox.textColumn(stmt, col) }

    private static func alphanumericWords(in text: String) -> [String] {
        text.split { $0.unicodeScalars.contains { !CharacterSet.alphanumerics.contains($0) } }.map(String.init)
    }

    /// Splits a token on camelCase / PascalCase boundaries while keeping digits attached.
    static func splitIdentifierSubwords(_ token: Substring) -> [String] {
        var parts: [String] = []
        var current = ""
        func flush() {
            guard !current.isEmpty else { return }
            parts.append(current.lowercased())
            current.removeAll(keepingCapacity: true)
        }
        let scalars = Array(token.unicodeScalars)
        for index in scalars.indices {
            let scalar = scalars[index]
            guard CharacterSet.alphanumerics.contains(scalar) else {
                flush()
                continue
            }
            if CharacterSet.uppercaseLetters.contains(scalar), !current.isEmpty {
                let prev = scalars[index - 1]
                let prevIsLowerOrDigit =
                    CharacterSet.lowercaseLetters.contains(prev) || CharacterSet.decimalDigits.contains(prev)
                let nextIsLower =
                    index + 1 < scalars.count && CharacterSet.lowercaseLetters.contains(scalars[index + 1])
                if prevIsLowerOrDigit || nextIsLower { flush() }
            }
            current.unicodeScalars.append(scalar)
        }
        flush()
        return parts
    }

    /// Splits a query into at most 32 unique lowercased whitespace-separated terms of alphanumeric words.
    static func queryTerms(from raw: String) -> [[String]] {
        var seen = Set<[String]>()
        var result: [[String]] = []
        for token in raw.lowercased().split(whereSeparator: \.isWhitespace) {
            let words = alphanumericWords(in: String(token))
            guard !words.isEmpty, seen.insert(words).inserted else { continue }
            result.append(words)
            if result.count == 32 { break }
        }
        return result
    }

    /// Ordered FTS5 match plans with precision tier metadata.
    static func matchPlans(
        for raw: String, columns: String = "{section content}"
    ) -> [(expression: String, isFallbackOR: Bool)] {
        let terms = queryTerms(from: raw)
        guard !terms.isEmpty else { return [] }
        let phrases = terms.map { "\"" + $0.joined(separator: " ") + "\"" }

        var identifierWords: [String] = []
        var sawIdentifierSplit = false
        if raw.unicodeScalars.contains(where: \.properties.isUppercase) {
            for token in raw.split(whereSeparator: \.isWhitespace).prefix(32) {
                let subwords = splitIdentifierSubwords(token)
                guard !subwords.isEmpty else { continue }
                if subwords != alphanumericWords(in: token.lowercased()) { sawIdentifierSplit = true }
                identifierWords.append(contentsOf: subwords)
            }
        }

        var seenWords = Set<String>()
        var allWords: [String] = []
        for group in terms {
            for word in group where allWords.count < 32 && seenWords.insert(word).inserted { allWords.append(word) }
        }
        if sawIdentifierSplit {
            for word in identifierWords where allWords.count < 32 && seenWords.insert(word).inserted {
                allWords.append(word)
            }
        }
        let keywords = allWords.filter { !stopwords.contains($0) }
        let meaningful = keywords.isEmpty ? allWords : keywords

        var candidates: [(body: String, isFallbackOR: Bool)] = [
            (phrases.joined(separator: " "), false),
            (phrases.map { $0 + "*" }.joined(separator: " "), false),
        ]
        if sawIdentifierSplit {
            let splitKeywords = identifierWords.filter { !stopwords.contains($0) }
            if !splitKeywords.isEmpty {
                candidates.append((splitKeywords.map { "\"\($0)\"*" }.joined(separator: " "), false))
            }
        }
        if !meaningful.isEmpty {
            if meaningful.count > 1 {
                candidates.append((meaningful.map { "\"\($0)\"" }.joined(separator: " "), false))
            }
            candidates.append((meaningful.map { "\"\($0)\"*" }.joined(separator: " "), false))
            candidates.append((meaningful.map { "\"\($0)\"" }.joined(separator: " OR "), true))
        }
        var unique = Set<String>()
        return candidates.compactMap { candidate in
            unique.insert(candidate.body).inserted ? ("\(columns) : (\(candidate.body))", candidate.isFallbackOR) : nil
        }
    }
    static func matchExpressions(for raw: String, columns: String = "{section content}") -> [String] {
        matchPlans(for: raw, columns: columns).map(\.expression)
    }
}
