import Foundation

// MARK: - Types

/// No quotes, note text, or transcripts in the log. Undo checks both exact revisions before touching either.
public struct MemoryChangeEntry: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case add, replace, confirm, pendingReview
    }

    public let id: UUID
    public let kind: Kind
    public let noteID: String
    public let replacedID: String?
    public let category: MemoryCategory
    public let owner: MemoryOwner
    public let sourceKind: MemorySourceKind
    public let createdAt: Date
    let digest: String
    let replacedDigest: String?
    let previousUpdate: Date?
    let previousConfirmation: Date?
}

extension MemoryVault {
    // MARK: - Actions - Change history

    private var changeLog: URL { rootDirectory.appendingPathComponent(".index/change-log.json") }

    public func recentChanges(limit: Int = 50) throws -> [MemoryChangeEntry] {
        guard limit > 0, io.fileExists(at: changeLog) else { return [] }
        let data = try io.readData(at: changeLog)
        guard data.count <= 256 * 1024 else { throw MemoryNoteError.invalidNote("oversized change log") }
        return Array(try JSONDecoder().decode([MemoryChangeEntry].self, from: data).prefix(min(limit, 256)))
    }

    func saveChanges(_ changes: [MemoryChangeEntry]) throws {
        var data = Data("[".utf8)
        let encoder = JSONEncoder()
        for entry in changes.prefix(256) {
            let encoded = try encoder.encode(entry)
            guard data.count + encoded.count + 2 <= 256 * 1024 else { break }
            if data.count > 1 { data.append(0x2c) }
            data.append(encoded)
        }
        data.append(0x5d)
        try io.writeData(data, to: changeLog)
    }

    public func undoChange(id: UUID) async throws {
        let log = try recentChanges(limit: 256)
        guard let entry = log.first(where: { $0.id == id }) else {
            throw MemoryNoteError.transactionNotFound(id.uuidString)
        }
        let paths = try await indexValue { index in
            var paths: [String] = []
            for id in [entry.noteID, entry.kind == .replace ? entry.replacedID : nil].compactMap({ $0 }) {
                guard let path = try await index.blockFile(id: id, owners: [entry.owner]) else {
                    throw MemoryNoteError.undoConflict(id)
                }
                paths.append(path)
            }
            return paths
        }
        guard let path = paths.first, let note = try loadNoteFile(path), note.metadata.id == entry.noteID,
            Self.sha256Hex(note.data) == entry.digest, try recentChanges(limit: 256) == log
        else { throw MemoryNoteError.undoConflict(entry.noteID) }
        var restored: MemoryNoteFile?
        if entry.kind == .replace, let replaced = entry.replacedID {
            guard let old = try loadNoteFile(paths[1]), old.metadata.id == replaced,
                old.metadata.supersededByID == note.metadata.id, Self.sha256Hex(old.data) == entry.replacedDigest
            else { throw MemoryNoteError.undoConflict(replaced) }
            var metadata = old.metadata
            metadata.status = .current
            metadata.supersededByID = nil
            restored = old.revised(metadata)
        }
        let url = rootDirectory.appendingPathComponent(path)
        if entry.kind == .confirm, let previous = entry.previousUpdate {
            var metadata = note.metadata
            metadata.updatedAt = previous
            metadata.lastConfirmedAt = entry.previousConfirmation
            try io.writeData(note.revised(metadata).data, to: url)
        } else {
            if let restored {
                try io.writeData(restored.data, to: rootDirectory.appendingPathComponent(restored.path.relativePath))
            }
            try io.removeItem(at: url)
            try withLedger { try $0.revoke(owner: entry.owner, id: entry.noteID, at: nowProvider()) }
        }
        try saveChanges(log.filter { $0.id != id })
        try await indexNotePaths(paths)
    }
}
