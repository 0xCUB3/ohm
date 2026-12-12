import Foundation

// MARK: - Types

public struct MemoryTransactionID: RawRepresentable, Sendable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}

/// One reversible vault change set. `before` holds the scrubbed prior text so undo can restore it; a path whose
/// current bytes match neither digest was edited since and is never overwritten.
public struct MemoryJournalTransaction: Sendable, Codable, Equatable, Identifiable {
    public struct Entry: Sendable, Codable, Equatable {
        public let relativePath: String
        public let before: String?
        public let beforeDigest: String?
        public let afterDigest: String?
        public let archivePath: String?
    }

    public let id: MemoryTransactionID
    public let label: String
    public let createdAt: Date
    public let entries: [Entry]
}

/// A planned file change for a journaled transaction: expected current digest (`nil` = must not exist),
/// replacement bytes (`nil` = leaves the vault), and whether removed text is kept under `archive/`.
struct MemoryPlannedWrite: Sendable {
    let relativePath: String
    let baseDigest: String?
    let newData: Data?
    let archive: Bool
}

// MARK: - Journal

/// The bounded undo journal at `.journal/changes.jsonl`. Whole transactions rotate out oldest-first once the file
/// passes `maxBytes` or holds more than `maxTransactions`, so it can never grow into a multi-megabyte transcript log.
struct MemoryChangeJournal: Sendable {
    static let defaultMaxBytes = 256 * 1024
    static let defaultMaxTransactions = 128

    let file: MemoryJSONLFile
    let maxBytes: Int
    let maxTransactions: Int

    init(rootDirectory: URL, maxBytes: Int, maxTransactions: Int) {
        file = MemoryJSONLFile(
            url: rootDirectory.appendingPathComponent(".journal/changes.jsonl"), rootDirectory: rootDirectory)
        self.maxBytes = maxBytes
        self.maxTransactions = maxTransactions
    }

    /// Largest single transaction accepted, so several always fit inside the cap.
    var maxTransactionBytes: Int { maxBytes / 4 }

    static func encode(_ transaction: MemoryJournalTransaction) throws -> Data {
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
