import Foundation
import SQLite3

// MARK: - Types

private struct DistillationSnapshot: Sendable {
    let bytes: Int64
    let matches: [String]
}

extension MemorySearchIndex {
    func indexedBytes() throws -> Int64 {
        try queryRows(
            openIfNeeded(), "SELECT sum(size) FROM files", bind: { _ in },
            row: { sqlite3_column_int64($0, 0) }
        ).first ?? 0
    }

    fileprivate func distillationSnapshot(
        owner: MemoryOwner, target: String?, semanticKey: String?, contentKey: String
    ) throws -> DistillationSnapshot {
        let handle = try openIfNeeded()
        let matches = try queryRows(
            handle,
            """
            SELECT file FROM blocks WHERE owner=? AND status IN ('current','pendingReview') AND
            (id=? OR id IN (SELECT block_id FROM routes WHERE owner=? AND
              ((kind='semantic' AND key=?) OR (kind='content' AND key=?)))) LIMIT 2
            """,
            bind: {
                bindText($0, 1, owner.rawValue)
                bindText($0, 2, target ?? "")
                bindText($0, 3, owner.rawValue)
                bindText($0, 4, semanticKey ?? "")
                bindText($0, 5, contentKey)
            }, row: { textColumn($0, 0) })
        return DistillationSnapshot(bytes: try indexedBytes(), matches: matches)
    }

    fileprivate func expiredAutomaticPaths(owners: [MemoryOwner], now: Date) throws -> [(String, String)] {
        let handle = try openIfNeeded()
        return try owners.flatMap { owner in
            try queryRows(
                handle,
                """
                SELECT b.file,b.revision FROM blocks b WHERE b.owner=? AND b.pin=0 AND b.approved=1
                AND b.status='current' AND json_extract(b.metadata_json,'$.firstSeenAt') IS NOT NULL
                AND \(Self.effectiveExpiry)<=? LIMIT 64
                """,
                bind: {
                    bindText($0, 1, owner.rawValue)
                    sqlite3_bind_double($0, 2, now.timeIntervalSince1970)
                }, row: { (textColumn($0, 0), textColumn($0, 1)) })
        }
    }
}

extension MemoryVault {
    static let automaticByteLimit: Int64 = 16 * 1024 * 1024

    // MARK: - Actions - Distillation

    /// Callers must bind sourceKind to the actual input channel and supply only the person's own words for chat.
    public func applyDistilledChanges(
        _ changes: [DistilledMemoryChange], verifiedAgainstUserText userText: String?,
        spaceID: UUID?, isPrivateSpace: Bool, isLockedSpace: Bool, preferences: MemoryLearningPreferences
    ) async throws -> MemoryDistillationReport {
        var report = MemoryDistillationReport()
        report.rejected = changes.count
        guard
            preferences.allowsDistillation(
                isRemote: false, remoteAuthorized: false,
                isPrivateSpace: isPrivateSpace, isLockedSpace: isLockedSpace)
        else { return report }
        var owners = Set<MemoryOwner>()
        for change in changes.prefix(6) {
            try Task.checkCancellation()
            guard let owner = change.verifiedOwner(userText: userText, spaceID: spaceID, preferences: preferences)
            else { continue }
            owners.insert(owner)
            guard let entry = try await apply(change, owner: owner) else { continue }
            report.rejected -= 1
            report.changes.append(entry)
            switch entry.kind {
            case .add: report.added += 1
            case .replace: report.replaced += 1
            case .confirm: report.confirmed += 1
            case .pendingReview: report.pendingReview += 1
            }
        }
        if !owners.isEmpty { try await pruneExpiredFacts(owners: Array(owners)) }
        return report
    }

    private func apply(_ change: DistilledMemoryChange, owner: MemoryOwner) async throws -> MemoryChangeEntry? {
        let now = nowProvider()
        let body = Self.cleanNoteText(change.text)
        let scope = owner.spaceID.map { MemoryBlockMetadata.Scope.space(id: $0) } ?? .global
        var metadata = MemoryBlockMetadata(
            id: UUID().uuidString.lowercased(), kind: change.category.kind, scope: scope,
            confidence: change.confidence, source: .observed, updatedAt: now, category: change.category,
            subject: change.subject, predicate: change.predicate, sourceKind: change.sourceKind,
            sourceChatID: change.sourceChatID, sourceQuote: change.quote, firstSeenAt: now, lastConfirmedAt: now)
        metadata.updateSemanticKey(owner: owner)
        let key = metadata.semanticKey
        let target = change.action.targetID
        let content = MemoryExtractor.key(body)
        // Actor calls can interleave while SQLite is running. Never use a match from before a write.
        let expectedRevision = revision
        let snapshot = try await indexValue {
            try await $0.distillationSnapshot(owner: owner, target: target, semanticKey: key, contentKey: content)
        }
        guard revision == expectedRevision, snapshot.matches.count <= 1 else { return nil }
        let prior = try snapshot.matches.first.flatMap(loadNoteFile)
        if let target, prior?.metadata.id != target { return nil }
        if let prior {
            let old = prior.metadata
            guard prior.path.owner == owner, old.category == change.category, old.scope == scope,
                target == old.id || (key != nil && key == old.semanticKey)
                    || MemoryExtractor.key(prior.body) == content,
                change.sourceKind != .activity || old.sourceKind == .activity,
                try MemoryWriteGate().canModifyAutomatically(
                    locked: old.locked, current: old.status == .current,
                    approved: isApproved(prior), muted: old.muted)
            else { return nil }
        } else if !snapshot.matches.isEmpty {
            return nil
        }

        let note: MemoryNoteFile
        var superseded: MemoryNoteFile?
        let kind: MemoryChangeEntry.Kind
        let review = change.needsReview
        if let prior, !review, !(prior.metadata.sourceKind == .activity && change.sourceKind == .chat),
            change.action == .confirm(targetID: prior.metadata.id) || MemoryExtractor.key(prior.body) == content
        {
            var confirmed = prior.metadata
            confirmed.lastConfirmedAt = now
            confirmed.updatedAt = now
            note = prior.revised(confirmed)
            kind = .confirm
        } else {
            guard let area = noteArea(scope: scope, kind: metadata.kind, owner: owner, date: now),
                let path = MemoryNotePath.make(owner: owner, area: area, fileStem: metadata.id)
            else { return nil }
            if let prior {
                let old = prior.metadata
                metadata.replacesID = old.id
                metadata.pinned = old.pinned
                if metadata.subject == nil && metadata.predicate == nil {
                    metadata.subject = old.subject
                    metadata.predicate = old.predicate
                    metadata.updateSemanticKey(owner: owner)
                }
            }
            if review {
                metadata.status = .pendingReview
                kind = .pendingReview
            } else if let prior {
                superseded = prior.superseded(by: metadata.id)
                kind = .replace
            } else {
                kind = .add
            }
            note = MemoryNoteFile(path: path, data: MemoryNoteFile.render(metadata: metadata, owner: owner, body: body))
        }
        let delta =
            note.data.count + (superseded?.data.count ?? 0) - (kind == .pendingReview ? 0 : prior?.data.count ?? 0)
        guard snapshot.bytes <= Self.automaticByteLimit - Int64(delta), note.invalidReason == nil else { return nil }
        let entry = MemoryChangeEntry(
            id: UUID(), kind: kind, noteID: note.metadata.id,
            replacedID: kind == .confirm ? nil : note.metadata.replacesID,
            category: change.category, owner: owner, sourceKind: note.metadata.sourceKind, createdAt: now,
            digest: Self.sha256Hex(note.data), replacedDigest: (superseded ?? prior).map { Self.sha256Hex($0.data) },
            previousUpdate: prior?.metadata.updatedAt, previousConfirmation: prior?.metadata.lastConfirmedAt)
        try storeChange(entry, note: note, prior: prior, superseded: superseded)
        try await indexNotePaths([note.path.relativePath, superseded?.path.relativePath].compactMap { $0 })
        return entry
    }

    /// A flagged correction cannot retire the current fact until review, or after a later edit or lock.
    func approveReplacement(_ pending: MemoryNoteFile, replacing id: String) async throws -> MemoryNoteRecord {
        let owner = pending.path.owner
        guard let path = try await indexValue({ try await $0.blockFile(id: id, owners: [owner]) }),
            let prior = try loadNoteFile(path), prior.metadata.id == id, !prior.metadata.locked,
            prior.metadata.status == .current, try isApproved(prior),
            let entry = try recentChanges(limit: 256).first(where: { $0.noteID == pending.metadata.id }),
            entry.kind == .pendingReview, entry.replacedID == id, entry.replacedDigest == Self.sha256Hex(prior.data),
            entry.digest == Self.sha256Hex(pending.data),
            try loadNoteFile(pending.path.relativePath)?.data == pending.data
        else { throw MemoryNoteError.undoConflict(id) }
        var metadata = pending.metadata
        metadata.status = .current
        let note = pending.revised(metadata)
        let old = prior.superseded(by: metadata.id)
        let change = MemoryChangeEntry(
            id: entry.id, kind: .replace, noteID: metadata.id, replacedID: id,
            category: metadata.category, owner: owner, sourceKind: metadata.sourceKind, createdAt: nowProvider(),
            digest: Self.sha256Hex(note.data), replacedDigest: Self.sha256Hex(old.data),
            previousUpdate: prior.metadata.updatedAt, previousConfirmation: prior.metadata.lastConfirmedAt)
        try storeChange(change, note: note, prior: prior, superseded: old, pending: pending)
        try await indexNotePaths([path, note.path.relativePath])
        return MemoryNoteRecord(file: note, approved: true)
    }

    /// No actor suspension between checking the old revision and publishing the related files.
    private func storeChange(
        _ entry: MemoryChangeEntry, note: MemoryNoteFile, prior: MemoryNoteFile?, superseded: MemoryNoteFile?,
        pending: MemoryNoteFile? = nil
    ) throws {
        let log = try recentChanges(limit: 256)
        let url = rootDirectory.appendingPathComponent(note.path.relativePath)
        if entry.kind == .add || entry.kind == .replace {
            try withLedger {
                try $0.approve(owner: entry.owner, id: entry.noteID, digest: note.approvalDigest, at: entry.createdAt)
            }
        }
        do {
            if let superseded {
                try io.writeData(
                    superseded.data, to: rootDirectory.appendingPathComponent(superseded.path.relativePath))
            }
            try io.writeData(note.data, to: url)
            try saveChanges([entry] + log.filter { $0.id != entry.id })
        } catch {
            if let prior, superseded != nil || entry.kind == .confirm {
                try? io.writeData(prior.data, to: rootDirectory.appendingPathComponent(prior.path.relativePath))
            }
            if entry.kind != .confirm {
                if let pending { try? io.writeData(pending.data, to: url) } else { try? io.removeItem(at: url) }
                try? withLedger { try $0.revoke(owner: entry.owner, id: entry.noteID, at: entry.createdAt) }
            }
            throw error
        }
    }

    /// Keep each maintenance pass bounded. Delivery enforces expiry even when the device never runs maintenance.
    private func pruneExpiredFacts(owners: [MemoryOwner]) async throws {
        let now = nowProvider()
        let paths = try await indexValue { try await $0.expiredAutomaticPaths(owners: owners, now: now) }
        var removed: [String] = []
        for (path, digest) in paths {
            guard let file = try loadNoteFile(path), Self.sha256Hex(file.data) == digest,
                file.metadata.firstSeenAt != nil, !file.metadata.locked,
                !file.metadata.pin, [.activity, .chat].contains(file.metadata.sourceKind), try isApproved(file)
            else { continue }
            try io.removeItem(at: rootDirectory.appendingPathComponent(path))
            try withLedger { try $0.revoke(owner: file.path.owner, id: file.metadata.id, at: now) }
            removed.append(path)
        }
        if !removed.isEmpty { try await indexNotePaths(removed) }
    }
}
