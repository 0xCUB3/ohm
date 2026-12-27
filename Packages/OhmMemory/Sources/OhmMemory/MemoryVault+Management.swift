import Foundation

extension MemoryVault {
    // MARK: - Actions - Manage Memory

    /// Explicit user actions. A metadata-only edit never approves pending or externally modified content.
    @discardableResult
    public func editNote(
        id: String, newText: String, category: MemoryCategory? = nil, scope: MemoryOwner? = nil, locked: Bool? = nil
    ) async throws -> MemoryNoteRecord {
        let text = Self.cleanNoteText(newText)
        guard !text.isEmpty else { throw MemoryNoteError.refusedContent }
        return try await updateNote(id: id, text: text, owner: scope) {
            if let category { $0.category = category }
            if let locked { $0.locked = locked }
        }
    }

    @discardableResult
    public func setPinned(_ pinned: Bool, id: String) async throws -> MemoryNoteRecord {
        try await updateNote(id: id) { $0.pinned = pinned }
    }

    @discardableResult
    public func setLocked(_ locked: Bool, id: String) async throws -> MemoryNoteRecord {
        try await updateNote(id: id) { $0.locked = locked }
    }

    @discardableResult
    public func setMuted(_ muted: Bool, id: String) async throws -> MemoryNoteRecord {
        try await updateNote(id: id) { $0.muted = muted }
    }

    @discardableResult
    public func setScope(_ scope: MemoryOwner, id: String) async throws -> MemoryNoteRecord {
        try await updateNote(id: id, owner: scope) { _ in }
    }

    public func listManagedNotes(
        spaceID: UUID? = nil, category: MemoryCategory? = nil, sourceKind: MemorySourceKind? = nil,
        includeSuperseded: Bool = false, query: String? = nil
    ) async throws -> [MemoryNoteRecord] {
        let owners = MemoryAccessContext(spaceID: spaceID?.uuidString, isPrivateSpace: false).visibleOwners
        let rows = try await indexValue { try await $0.blockRows(owners: owners, approved: nil) }
        let search = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return try rows.compactMap { row -> MemoryNoteRecord? in
            guard let file = try loadNoteFile(row.file), file.invalidReason == nil,
                file.metadata.id == row.id, file.path.owner == row.owner,
                category == nil || file.metadata.category == category,
                sourceKind == nil || file.metadata.sourceKind == sourceKind,
                includeSuperseded || file.metadata.status != .superseded,
                search.isEmpty
                    || [file.body, file.metadata.subject, file.metadata.predicate]
                        .compactMap({ $0 }).contains(where: { $0.localizedCaseInsensitiveContains(search) })
            else { return nil }
            return MemoryNoteRecord(
                file: file, approved: try isApproved(file), hitCount: row.hitCount, lastUsedAt: row.lastUsedAt)
        }.sorted {
            ($0.metadata.pin ? 0 : 1, -$0.metadata.updatedAt.timeIntervalSince1970, $0.metadata.id)
                < ($1.metadata.pin ? 0 : 1, -$1.metadata.updatedAt.timeIntervalSince1970, $1.metadata.id)
        }
    }

    /// An explicit source purge is irreversible. A nil Space purges that source across the vault, including undo data.
    @discardableResult
    public func forgetNotes(fromSourceKind source: MemorySourceKind, spaceID: UUID? = nil) async throws -> Int {
        let owner = spaceID.map(MemoryOwner.space)
        let paths = try MemoryNotePath.roots.flatMap {
            try io.listFiles(under: rootDirectory.appendingPathComponent($0)).map(relativePath(for:))
        }
        var removed: [String] = []
        for path in paths {
            guard let location = MemoryNotePath(relativePath: path), owner == nil || location.owner == owner,
                let file = try loadNoteFile(path), file.metadata.sourceKind == source
            else { continue }
            try io.removeItem(at: rootDirectory.appendingPathComponent(path))
            removed.append(path)
            try withLedger { try $0.revoke(owner: location.owner, id: file.metadata.id, at: nowProvider()) }
        }
        for transaction in try journal.transactions() {
            if transaction.entries.contains(where: { entry in
                guard let path = MemoryNotePath(relativePath: entry.relativePath), owner == nil || path.owner == owner
                else { return false }
                return MemoryNoteFile(path: path, data: Data(entry.before.utf8)).metadata.sourceKind == source
            }) {
                try journal.remove(transaction.id)
            }
        }
        let changes = try recentChanges(limit: 256)
        let retained = changes.filter { $0.sourceKind != source || (owner != nil && $0.owner != owner) }
        if changes.count != retained.count { try saveChanges(retained) }
        if !removed.isEmpty { try await indexNotePaths(removed) }
        return removed.count
    }

    // MARK: - Actions - Revision

    private func updateNote(
        id: String, text: String? = nil, owner: MemoryOwner? = nil, change: (inout MemoryBlockMetadata) -> Void
    ) async throws -> MemoryNoteRecord {
        guard let path = try await indexValue({ try await $0.blockFile(id: id, owners: nil) }),
            let file = try loadNoteFile(path), file.metadata.id == id, file.invalidReason == nil
        else { throw MemoryNoteError.blockNotFound(id) }
        let approved = try isApproved(file)
        var metadata = file.metadata
        change(&metadata)
        let destination = owner ?? file.path.owner
        var target = file.path
        if destination != file.path.owner {
            guard destination == .shared || destination.spaceID.map(MemoryNotePath.isSafeSegment) == true
            else { throw MemoryNoteError.notVisible(destination.rawValue) }
            switch metadata.scope {
            case .global, .space: metadata.scope = destination.spaceID.map { .space(id: $0) } ?? .global
            default: break
            }
            guard
                let area = noteArea(
                    scope: metadata.scope, kind: metadata.kind, owner: destination, date: metadata.updatedAt),
                let moved = MemoryNotePath.make(owner: destination, area: area, fileStem: file.path.fileStem),
                moved.owner == destination, !io.fileExists(at: rootDirectory.appendingPathComponent(moved.relativePath))
            else { throw MemoryNoteError.invalidNote(id) }
            target = moved
        }
        if let text, text != file.body {
            metadata.updatedAt = nowProvider()
            metadata.sourceKind = .manual
            metadata.source = .user
            metadata.sourceQuote = nil
            metadata.sourceChatID = nil
            metadata.sourceRef = nil
        }
        metadata.updateSemanticKey(owner: destination)
        let revised = file.revised(metadata, at: target, body: text)
        guard revised.invalidReason == nil else { throw MemoryNoteError.invalidNote(id) }
        let url = rootDirectory.appendingPathComponent(target.relativePath)
        if approved && revised.approvalDigest != file.approvalDigest {
            try withLedger {
                try $0.approve(owner: destination, id: id, digest: revised.approvalDigest, at: nowProvider())
            }
        } else if !approved {
            try withLedger { try $0.revoke(owner: destination, id: id, at: nowProvider()) }
        }
        try io.writeData(revised.data, to: url)
        if target != file.path {
            do {
                try io.removeItem(at: rootDirectory.appendingPathComponent(path))
            } catch {
                try? io.removeItem(at: url)
                throw error
            }
            try withLedger { try $0.revoke(owner: file.path.owner, id: id, at: nowProvider()) }
        }
        try await indexNotePaths([path, target.relativePath])
        return MemoryNoteRecord(file: revised, approved: approved)
    }
}
