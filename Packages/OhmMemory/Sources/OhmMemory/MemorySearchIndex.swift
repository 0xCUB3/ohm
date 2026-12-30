import Foundation
import SQLite3

/// Optional observer hook so tests can assert zero SQLite operations in Private Space.
public protocol MemorySearchIndexSpy: Sendable {
    func recordIndexOperation(_ operation: String)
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
    let handle = SQLiteHandleBox()
    /// Owner -> FTS5 table name, cleared by `close()` and transaction rollback.
    var ftsTableCache: [MemoryOwner: String] = [:]

    // MARK: - Initializers

    public init(databaseURL: URL, spy: (any MemorySearchIndexSpy)? = nil) {
        self.databaseURL = databaseURL.standardizedFileURL
        self.spy = spy
    }

    // MARK: - Actions - SQLite

    func open() throws -> SQLiteHandleBox {
        if handle.isOpen { return handle }
        spy?.recordIndexOperation("open")
        let parent = databaseURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try handle.connect(
            to: databaseURL.path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        do {
            // busy_timeout first so WAL waits out locks; plain fsync because the index is disposable.
            try handle.exec(
                """
                PRAGMA busy_timeout=5000;
                PRAGMA checkpoint_fullfsync=OFF;
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                """)
            try handle.transaction(immediate: false) {
                try handle.exec(Self.noteSchema)
                try addContentKeys()
                try addFactColumns()
            }
        } catch {
            handle.close()
            throw error
        }
        return handle
    }

    func transaction(_ body: () throws -> Void) throws {
        do { try open().transaction(body) } catch {
            ftsTableCache.removeAll()
            throw error
        }
    }

    // MARK: - Actions - Queries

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
