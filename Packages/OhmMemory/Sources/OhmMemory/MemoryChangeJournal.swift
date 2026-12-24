import Foundation

// MARK: - Types

public struct MemoryTransactionID: RawRepresentable, Sendable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}

/// One removal the vault can undo. `before` holds the note's scrubbed text; a path that holds another note by then is
/// never overwritten.
public struct MemoryJournalTransaction: Sendable, Codable, Equatable, Identifiable {
    public struct Entry: Sendable, Codable, Equatable {
        public let relativePath: String
        public let before: String
        public let beforeDigest: String
    }

    public let id: MemoryTransactionID
    public let label: String
    public let createdAt: Date
    public let entries: [Entry]
}

// MARK: - Journal

/// The bounded undo journal at `.journal/changes.jsonl`. Whole transactions rotate out oldest-first once the file
/// passes `maxBytes` or holds more than `maxTransactions`, so it can never grow into a multi-megabyte transcript log.
struct MemoryChangeJournal: Sendable {
    let file: MemoryJSONLFile
    let maxBytes: Int
    let maxTransactions: Int

    init(rootDirectory: URL, maxBytes: Int = 256 * 1024, maxTransactions: Int = 128) {
        file = MemoryJSONLFile(
            url: rootDirectory.appendingPathComponent(".journal/changes.jsonl"), rootDirectory: rootDirectory)
        self.maxBytes = maxBytes
        self.maxTransactions = maxTransactions
    }

    /// Largest single transaction accepted, so several always fit inside the cap.
    var maxTransactionBytes: Int { maxBytes / 4 }

    func fits(_ transaction: MemoryJournalTransaction) throws -> Bool {
        try Self.encode(transaction).count < maxTransactionBytes
    }

    private static func encode(_ transaction: MemoryJournalTransaction) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(transaction)
    }

    func transactions() throws -> [MemoryJournalTransaction] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try file.readLines().compactMap { try? decoder.decode(MemoryJournalTransaction.self, from: $0) }
    }

    func append(_ transaction: MemoryJournalTransaction) throws {
        let line = try Self.encode(transaction)
        guard line.count < maxTransactionBytes else {
            throw MemoryNoteError.invalidNote("change set too large for the undo journal")
        }
        try file.append(line)
        let lines = try file.readLines()
        guard file.byteCount > maxBytes || lines.count > maxTransactions else { return }
        var kept: [Data] = []
        var bytes = 0
        for line in lines.reversed() {
            guard kept.count < maxTransactions, bytes + line.count + 1 <= maxBytes else { break }
            kept.insert(line, at: 0)
            bytes += line.count + 1
        }
        try file.rewrite(kept)
    }

    func remove(_ id: MemoryTransactionID) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = try file.readLines()
        let kept = lines.filter { (try? decoder.decode(MemoryJournalTransaction.self, from: $0))?.id != id }
        if kept.count != lines.count { try file.rewrite(kept) }
    }
}
