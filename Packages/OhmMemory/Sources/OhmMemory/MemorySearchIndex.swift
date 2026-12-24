import Foundation
import SQLite3

public enum MemorySearchIndexError: Error, Sendable, Equatable {
    case sqlite(code: Int32, message: String)

    /// Whether SQLite can't make sense of the file.
    var isCorruption: Bool {
        guard case .sqlite(let code, _) = self else { return false }
        return [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xFF)
    }
}

/// Optional observer hook so tests can assert zero SQLite operations in Private Space.
public protocol MemorySearchIndexSpy: Sendable {
    func recordIndexOperation(_ operation: String)
}

final class SQLiteHandleBox: @unchecked Sendable {
    var pointer: OpaquePointer?
    /// Prepared hot-path statements owned alongside `pointer` so `deinit` finalizes them before closing.
    var statementCache: [String: OpaquePointer] = [:]

    @discardableResult
    func close() -> Bool {
        for statement in statementCache.values {
            sqlite3_finalize(statement)
        }
        statementCache.removeAll()
        guard let pointer else { return false }
        sqlite3_close_v2(pointer)
        self.pointer = nil
        return true
    }

    deinit {
        close()
    }
}

/// Disposable SQLite FTS5 search index over verified accepted Markdown files.
/// Stored separately from `browser.sqlite` and never indexes `quarantine/` or `routines/`.
public actor MemorySearchIndex {
    // MARK: - Static Variables

    /// Filler words dropped from the any-word fallback so questions rank by their meaningful words.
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

    /// Searches accepted memories using SQLite FTS5 (`porter unicode61 remove_diacritics 2`) + `bm25`.
    /// Tries, in order, until one returns hits: every whitespace-separated term as an exact phrase (so `gpt-5.5`
    /// or `project-7` match as written), the same phrases as prefixes (search-as-you-type, `NSGlass` finds
    /// `NSGlassEffectView`), then any non-stopword word so natural-language questions still find notes.
    /// Only the host section and note text are searched, never file paths or block IDs.
    /// Returns `[]` immediately with zero SQLite I/O when `isPrivateSpace == true`.
    public func search(
        query: String,
        limit: Int = 10,
        isPrivateSpace: Bool
    ) throws -> [MemorySearchHit] {
        guard !isPrivateSpace else { return [] }
        let expressions = Self.matchExpressions(for: query)
        guard !expressions.isEmpty else { return [] }

        let handle = try openIfNeeded()
        spy?.recordIndexOperation("search:\(query)")

        let clampedLimit = Int32(max(1, min(limit, 100)))
        var hits: [MemorySearchHit] = []
        for expression in expressions where hits.isEmpty {
            hits = try match(handle, expression, limit: clampedLimit)
        }
        return hits
    }

    private func match(_ handle: OpaquePointer, _ expression: String, limit: Int32) throws -> [MemorySearchHit] {
        // The limit is a literal: SQLite re-prepares a statement on every run when its LIMIT is a bound parameter.
        let sql = """
            SELECT path, section, block_id, snippet(doc_fts, 3, '[', ']', '...', 16), bm25(doc_fts)
            FROM doc_fts
            WHERE doc_fts MATCH ?
            ORDER BY bm25(doc_fts) ASC
            LIMIT \(limit)
            """
        return try queryRows(
            handle, sql,
            bind: { stmt in
                bindText(stmt, 1, expression)
            },
            row: { stmt in
                MemorySearchHit(
                    relativePath: textColumn(stmt, 0),
                    section: textColumn(stmt, 1),
                    blockID: textColumn(stmt, 2),
                    snippet: textColumn(stmt, 3),
                    rank: sqlite3_column_double(stmt, 4)
                )
            }
        )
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
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw MemorySearchIndexError.sqlite(code: code, message: message)
        }
        // busy_timeout first so switching to WAL waits out another connection's lock instead of failing fast.
        // The index is disposable (rebuilt from the vault, and from scratch when corrupt), so checkpoints use plain
        // fsync instead of F_FULLFSYNC, which cost about 1 ms on every fresh open and every closing checkpoint.
        // The schema is one deferred transaction: one commit, and no write lock when every table already exists.
        do {
            try exec(
                handle,
                """
                PRAGMA busy_timeout=5000;
                PRAGMA checkpoint_fullfsync=OFF;
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                BEGIN;
                CREATE VIRTUAL TABLE IF NOT EXISTS doc_fts USING fts5(
                    path,
                    section,
                    block_id,
                    content,
                    tokenize='porter unicode61 remove_diacritics 2'
                );
                \(Self.noteSchema)
                COMMIT;
                """)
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
        var errmsg: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, sql, nil, nil, &errmsg)
        if code != SQLITE_OK {
            let msg = errmsg.map { String(cString: $0) } ?? "exec error"
            sqlite3_free(errmsg)
            throw MemorySearchIndexError.sqlite(code: code, message: msg)
        }
    }

    /// The cached prepared statement for `sql`, prepared on first use. `handleBox.close()` finalizes every cached
    /// statement; callers reset it after use so no read or write lock outlives the call.
    func preparedStatement(_ handle: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        if let cached = handleBox.statementCache[sql] { return cached }
        var stmt: OpaquePointer?
        let code = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &stmt, nil)
        guard code == SQLITE_OK, let stmt else {
            throw MemorySearchIndexError.sqlite(code: code, message: String(cString: sqlite3_errmsg(handle)))
        }
        handleBox.statementCache[sql] = stmt
        return stmt
    }

    func write(
        _ handle: OpaquePointer,
        _ sql: String,
        bind: (OpaquePointer) -> Void
    ) throws {
        let stmt = try preparedStatement(handle, sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bind(stmt)
        let stepCode = sqlite3_step(stmt)
        guard stepCode == SQLITE_DONE else {
            throw MemorySearchIndexError.sqlite(code: stepCode, message: String(cString: sqlite3_errmsg(handle)))
        }
    }

    func queryRows<T>(
        _ handle: OpaquePointer,
        _ sql: String,
        bind: (OpaquePointer) -> Void,
        row: (OpaquePointer) -> T
    ) throws -> [T] {
        let stmt = try preparedStatement(handle, sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bind(stmt)
        var results: [T] = []
        while true {
            let stepCode = sqlite3_step(stmt)
            if stepCode == SQLITE_ROW {
                results.append(row(stmt))
            } else if stepCode == SQLITE_DONE {
                break
            } else {
                throw MemorySearchIndexError.sqlite(code: stepCode, message: String(cString: sqlite3_errmsg(handle)))
            }
        }
        return results
    }

    func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        _ = value.withCString { cstr in
            sqlite3_bind_text(stmt, index, cstr, -1, transient)
        }
    }

    func textColumn(_ stmt: OpaquePointer, _ col: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: ptr)
    }

    /// Splits a single token on camelCase / PascalCase boundaries (e.g. `MemoryRouter` -> `["memory", "router"]`,
    /// `NSGlassEffectView` -> `["ns", "glass", "effect", "view"]`) while keeping digits attached cleanly.
    static func splitIdentifierSubwords(_ token: Substring) -> [String] {
        var parts: [String] = []
        var current = ""
        let scalars = Array(token.unicodeScalars)
        for index in scalars.indices {
            let scalar = scalars[index]
            guard CharacterSet.alphanumerics.contains(scalar) else {
                if !current.isEmpty {
                    parts.append(current.lowercased())
                    current.removeAll(keepingCapacity: true)
                }
                continue
            }
            let isUpper = CharacterSet.uppercaseLetters.contains(scalar)
            if isUpper, !current.isEmpty {
                let prev = scalars[index - 1]
                let prevIsLowerOrDigit =
                    CharacterSet.lowercaseLetters.contains(prev) || CharacterSet.decimalDigits.contains(prev)
                let nextIsLower =
                    index + 1 < scalars.count && CharacterSet.lowercaseLetters.contains(scalars[index + 1])
                if prevIsLowerOrDigit || nextIsLower {
                    parts.append(current.lowercased())
                    current.removeAll(keepingCapacity: true)
                }
            }
            current.unicodeScalars.append(scalar)
        }
        if !current.isEmpty {
            parts.append(current.lowercased())
        }
        return parts
    }

    /// Splits a query into at most 32 unique lowercased whitespace-separated terms, each broken into its
    /// alphanumeric words, so pasted paragraphs stay fast and punctuation never reaches FTS5.
    static func queryTerms(from raw: String) -> [[String]] {
        var seen = Set<[String]>()
        var result: [[String]] = []
        for token in raw.lowercased().split(whereSeparator: \.isWhitespace) {
            let words = token.split { $0.unicodeScalars.contains { !CharacterSet.alphanumerics.contains($0) } }
                .map(String.init)
            guard !words.isEmpty, seen.insert(words).inserted else { continue }
            result.append(words)
            if result.count == 32 { break }
        }
        return result
    }

    /// Ordered FTS5 match plans with precision tier metadata: exact phrases, prefix phrases, camelCase/identifier
    /// splits, keyword-AND exact/prefix, then exact OR fallback before prefix OR fallback.
    static func matchPlans(
        for raw: String,
        columns: String = "{section content}"
    ) -> [(expression: String, isFallbackOR: Bool)] {
        let terms = queryTerms(from: raw)
        guard !terms.isEmpty else { return [] }

        let phrases = terms.map { "\"" + $0.joined(separator: " ") + "\"" }

        // Fast-path: only scan for camelCase / PascalCase splits when the raw query contains uppercase letters.
        var identifierWords: [String] = []
        var sawIdentifierSplit = false
        if raw.unicodeScalars.contains(where: { $0.properties.isUppercase }) {
            var tokenCount = 0
            for token in raw.split(whereSeparator: \.isWhitespace) {
                let subwords = splitIdentifierSubwords(token)
                guard !subwords.isEmpty else { continue }
                let plain = token.lowercased().split {
                    $0.unicodeScalars.contains { !CharacterSet.alphanumerics.contains($0) }
                }.map(String.init)
                if subwords != plain { sawIdentifierSplit = true }
                identifierWords.append(contentsOf: subwords)
                tokenCount += 1
                if tokenCount == 32 { break }
            }
        }

        var seenWords = Set<String>()
        let allWords = (terms.flatMap { $0 } + (sawIdentifierSplit ? identifierWords : []))
            .filter { seenWords.insert($0).inserted }
            .prefix(32)
        let keywords = allWords.filter { !stopwords.contains($0) }
        let meaningful = keywords.isEmpty ? Array(allWords) : Array(keywords)

        var rawCandidates: [(body: String, isFallbackOR: Bool)] = [
            (phrases.joined(separator: " "), false),
            (phrases.map { $0 + "*" }.joined(separator: " "), false),
        ]
        if sawIdentifierSplit {
            let splitKeywords = identifierWords.filter { !stopwords.contains($0) }
            if !splitKeywords.isEmpty {
                rawCandidates.append((splitKeywords.map { "\"\($0)\"*" }.joined(separator: " "), false))
            }
        }
        if !meaningful.isEmpty {
            if meaningful.count > 1 {
                rawCandidates.append((meaningful.map { "\"\($0)\"" }.joined(separator: " "), false))
            }
            rawCandidates.append((meaningful.map { "\"\($0)\"*" }.joined(separator: " "), false))
            // Exact any-word OR runs last so exact words outrank unrelated prefix hits and matches backwards compat.
            rawCandidates.append((meaningful.map { "\"\($0)\"" }.joined(separator: " OR "), true))
        }

        var unique = Set<String>()
        return rawCandidates.compactMap { candidate in
            guard unique.insert(candidate.body).inserted else { return nil }
            return ("\(columns) : (\(candidate.body))", candidate.isFallbackOR)
        }
    }

    /// Ordered FTS5 match expressions (exact phrases, prefix phrases, identifier splits, keyword prefixes, any word),
    /// skipping repeats. Terms are rebuilt from alphanumeric words only, so operators (`OR`, `NEAR`), quotes,
    /// hyphens, dots, or colons never throw FTS5 syntax errors.
    static func matchExpressions(for raw: String, columns: String = "{section content}") -> [String] {
        matchPlans(for: raw, columns: columns).map(\.expression)
    }
}
