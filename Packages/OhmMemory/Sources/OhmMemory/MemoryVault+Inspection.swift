import Foundation

// MARK: - Types

/// One v2 note as a listing shows it, read from the index alone.
public struct MemoryNoteSummary: Sendable, Equatable, Identifiable {
    public let id: String
    public let owner: MemoryOwner
    public let relativePath: String
    public let kind: MemoryBlockMetadata.Kind
    public let title: String
    public let scopeLabel: String
    public let excerpt: String
    public let tokenCost: Int
    public let isPinned: Bool
    public let isMuted: Bool
    public let isApproved: Bool
    public let updatedAt: Date
    public let expiresAt: Date?
    public let hitCount: Int
    public internal(set) var lastUsedAt: Date?
    public internal(set) var status: MemoryFactStatus = .current

    /// True when the note's TTL has elapsed by `now`. Pinned notes never expire.
    public func isExpired(at now: Date) -> Bool {
        guard !isPinned, let expiresAt else { return false }
        return now >= expiresAt
    }

    /// True when the note is approved, unmuted, and unexpired at `now`.
    public func isDeliverableApproved(at now: Date) -> Bool {
        status == .current && isApproved && !isMuted && !isExpired(at: now)
    }
}

// MARK: - Inspection and recall

extension MemoryVault {
    /// Approved, unmuted, unexpired notes the context can see whose title or excerpt matches `query`, best BM25 first,
    /// fused with matching notes from the folders the person added. IDs are `memory:<block-id>`. Zero I/O in a
    /// Private Space.
    public func recall(query: String, context: MemoryAccessContext, limit: Int = 10) async throws -> [RecallHit] {
        let owners = context.visibleOwners
        guard !owners.isEmpty, limit > 0, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        let now = nowProvider()
        let candidates = try await freshRouteCandidates(owners: owners, query: query, now: now, limit: limit)
        let notes = candidates.sorted { ($0.lexicalRank, $0.id) < ($1.lexicalRank, $1.id) }.prefix(limit)
            .map(Self.recallHit)
        let external = await externalCandidates(context: context, query: query, limit: limit).map(Self.recallHit)
        let hits = external.isEmpty ? notes : RecallHit.fuse([notes, external], limit: limit)
        let delivered = Set(hits.map(\.id))
        try await searchIndex?.recordDelivery(
            ids: candidates.filter { delivered.contains("memory:\($0.id)") }.map(\.id), at: now)
        return hits
    }
    private static func recallHit(_ candidate: MemoryRouteCandidate) -> RecallHit {
        RecallHit(
            id: "memory:\(candidate.id)", source: .memoryBlock, title: candidate.title, snippet: candidate.excerpt,
            pathOrURL: candidate.file, spaceID: candidate.owner.spaceID, score: -candidate.lexicalRank,
            updatedAt: Date(timeIntervalSince1970: candidate.updatedAt))
    }

    // MARK: - External notes

    /// Read-only notes from the folders the person added that match `query`. Zero I/O in a Private Space.
    func externalCandidates(context: MemoryAccessContext, query: String, limit: Int) async -> [MemoryRouteCandidate] {
        guard let (index, folders) = externalNotes(for: context) else { return [] }
        return await index.candidates(in: folders, query: query, limit: limit)
    }
    /// Every note in those folders as a listing shows it, newest first.
    public func externalNoteSummaries(
        context: MemoryAccessContext, limit: Int = 200
    ) async -> [MemoryNoteSummary] {
        guard let (index, folders) = externalNotes(for: context) else { return [] }
        return await index.notes(in: folders, limit: limit).map {
            MemoryNoteSummary(
                id: $0.id, owner: $0.owner, relativePath: $0.file, kind: .note, title: $0.title,
                scopeLabel: $0.scopeLabel, excerpt: $0.excerpt, tokenCost: $0.tokenCost, isPinned: false,
                isMuted: false, isApproved: true, updatedAt: Date(timeIntervalSince1970: $0.updatedAt), expiresAt: nil,
                hitCount: 0)
        }
    }
    /// The whole secret-scrubbed text of the external note a listing or recall named `id`.
    public func readExternalNote(id: String, context: MemoryAccessContext) async -> (
        title: String, path: String, body: String
    )? {
        guard let (index, folders) = externalNotes(for: context) else { return nil }
        return await index.note(id: id, in: folders)
    }
    private var externalIndexDatabaseURL: URL? {
        searchIndex?.databaseURL.deletingLastPathComponent().appendingPathComponent("external-folders.sqlite")
    }
    private func externalNotes(for context: MemoryAccessContext) -> (index: ExternalMemoryIndex, folders: [String])? {
        guard context.visibleOwners.contains(.shared) else { return nil }
        let folders = externalFoldersProvider()
        guard !folders.isEmpty else {
            if let existing = externalIndex {
                externalIndex = nil
                Task(priority: .utility) {
                    await existing.reconcileActiveFolders([])
                }
            }
            return nil
        }
        let index =
            externalIndex
            ?? ExternalMemoryIndex(
                databaseURL: externalIndexDatabaseURL,
                pinSuite: keepsFolderPins ? ExternalMemoryPreferences.sharedSuiteName : nil,
                foldersProvider: externalFoldersProvider)
        externalIndex = index
        return (index, folders)
    }

    // MARK: - Listings

    /// Returns unique candidate paths whose on-disk stamp no longer matches the indexed revision.
    nonisolated func staleCandidatePaths(in candidates: [MemoryRouteCandidate]) -> [String] {
        let rootPath = rootDirectory.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var stale: [String] = []
        var seen = Set<String>()
        for candidate in candidates where !candidate.isCurrentOnDisk(rootPrefix: prefix) {
            if seen.insert(candidate.file).inserted {
                stale.append(candidate.file)
            }
        }
        return stale
    }

    /// Queries route candidates and reconciles any deleted or modified files on disk once before returning.
    private func freshRouteCandidates(
        owners: [MemoryOwner],
        query: String,
        now: Date,
        limit: Int
    ) async throws -> [MemoryRouteCandidate] {
        let candidates = try await indexValue {
            try await $0.routeCandidates(owners: owners, keys: [], query: query, now: now, lexicalLimit: limit)
        }
        let stale = staleCandidatePaths(in: candidates)
        guard !stale.isEmpty else { return candidates }
        do {
            try await indexNotePaths(stale)
        } catch {}
        let refreshed = try await indexValue {
            try await $0.routeCandidates(owners: owners, keys: [], query: query, now: now, lexicalLimit: limit)
        }
        let stillStale = Set(staleCandidatePaths(in: refreshed))
        return refreshed.filter { !stillStale.contains($0.file) }
    }

    /// Every visible note, pending and muted ones included, matching `query` (all when empty), optionally of one owner.
    /// Pinned then newest first without a query, best BM25 first with one. Zero I/O in a Private Space.
    public func noteSummaries(
        context: MemoryAccessContext, query: String? = nil, owner: MemoryOwner? = nil, limit: Int = 200
    ) async throws -> [MemoryNoteSummary] {
        let owners = context.visibleOwners.filter { owner == nil || $0 == owner }
        guard !owners.isEmpty, limit > 0 else { return [] }
        return try await indexValue { try await $0.noteSummaries(owners: owners, query: query, limit: limit) }
    }

    /// How many notes each visible owner has. Zero I/O in a Private Space.
    public func noteCounts(context: MemoryAccessContext) async throws -> [MemoryOwner: Int] {
        let owners = context.visibleOwners
        guard !owners.isEmpty, searchIndex != nil else { return [:] }
        return try await indexValue { try await $0.blockCounts(owners: owners) }
    }
}

// MARK: - Index reads

extension MemorySearchIndex {
    func noteSummaries(owners: [MemoryOwner], query: String?, limit: Int) throws -> [MemoryNoteSummary] {
        let handle = try open()
        let columns =
            "b.id, b.file, b.kind, b.title, b.scope_label, b.excerpt, b.token_cost, b.pin, b.muted, b.approved, b.updated_at, \(Self.effectiveExpiry), b.hit_count, b.last_used_at, b.status"
        let expressions = query.map { Self.matchExpressions(for: $0, columns: "{title excerpt}") } ?? []
        var found: [(summary: MemoryNoteSummary, rank: Double)] = []
        for owner in owners {
            let read = { (row: SQLiteHandleBox.Row) in (Self.summary(row, owner: owner), row.real(15)) }
            guard !expressions.isEmpty else {
                found += try handle.rows(
                    "SELECT \(columns), 0 FROM blocks b WHERE b.owner = ?1 ORDER BY b.pin DESC, b.updated_at DESC, b.id LIMIT ?2",
                    [.text(owner.rawValue), .number(Int64(limit))], read)
                continue
            }
            guard let fts = try knownFTSTable(for: owner) else { continue }
            for expression in expressions {
                let rows = try handle.rows(
                    """
                    SELECT \(columns), bm25(\(fts), 3.0, 1.0) FROM \(fts) JOIN blocks b ON b.rid = \(fts).rowid
                    WHERE \(fts) MATCH ?1 AND b.owner = ?2 ORDER BY bm25(\(fts), 3.0, 1.0) LIMIT ?3
                    """, [.text(expression), .text(owner.rawValue), .number(Int64(limit))], read)
                found += rows
                if !rows.isEmpty { break }
            }
        }
        let ordered =
            expressions.isEmpty
            ? found.sorted {
                ($0.summary.isPinned ? 0 : 1, -$0.summary.updatedAt.timeIntervalSince1970, $0.summary.id)
                    < ($1.summary.isPinned ? 0 : 1, -$1.summary.updatedAt.timeIntervalSince1970, $1.summary.id)
            }
            : found.sorted { ($0.rank, $0.summary.id) < ($1.rank, $1.summary.id) }
        return ordered.prefix(limit).map(\.summary)
    }

    func blockCounts(owners: [MemoryOwner]) throws -> [MemoryOwner: Int] {
        let handle = try open()
        var counts: [MemoryOwner: Int] = [:]
        for owner in owners {
            counts[owner] = Int(
                try handle.scalar("SELECT COUNT(*) FROM blocks WHERE owner = ?1", [.text(owner.rawValue)]))
        }
        return counts
    }

    private static func summary(_ row: SQLiteHandleBox.Row, owner: MemoryOwner) -> MemoryNoteSummary {
        MemoryNoteSummary(
            id: row.text(0), owner: owner, relativePath: row.text(1),
            kind: MemoryBlockMetadata.Kind(rawValue: row.text(2)) ?? .note, title: row.text(3),
            scopeLabel: row.text(4), excerpt: row.text(5), tokenCost: Int(row.number(6)), isPinned: row.flag(7),
            isMuted: row.flag(8), isApproved: row.flag(9), updatedAt: row.date(10), expiresAt: row.optionalDate(11),
            hitCount: Int(row.number(12)), lastUsedAt: row.optionalDate(13),
            status: MemoryFactStatus(rawValue: row.text(14)) ?? .archived)
    }
}
