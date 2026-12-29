import Foundation
import SQLite3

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
        return await index.candidates(in: folders, query: query, limit: limit, pins: usesSessionPins ? [:] : nil)
    }
    /// Those notes as a listing shows them: matches of `query` best first, or all of them, newest first.
    public func externalNoteSummaries(
        context: MemoryAccessContext, query: String? = nil, limit: Int = 200
    ) async -> [MemoryNoteSummary] {
        guard let (index, folders) = externalNotes(for: context) else { return [] }
        let found =
            if let query {
                await index.candidates(in: folders, query: query, limit: limit, pins: usesSessionPins ? [:] : nil)
            } else {
                await index.notes(in: folders, limit: limit)
            }
        return found.map {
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
    private func externalNotes(for context: MemoryAccessContext) -> (index: ExternalMemoryIndex, folders: [String])? {
        guard context.visibleOwners.contains(.shared) else { return nil }
        let folders = externalFoldersProvider()
        guard !folders.isEmpty else {
            externalIndex = nil
            return nil
        }
        let index = externalIndex ?? ExternalMemoryIndex()
        externalIndex = index
        return (index, folders)
    }

    // MARK: - Listings

    /// Searches approved v2 notes first, then fills any remaining slots up to `limit` with legacy v1 hits.
    /// Zero I/O in a Private Space.
    public func searchWithLegacyFallback(
        query: String, context: MemoryAccessContext, limit: Int = 10
    ) async throws -> [MemorySearchHit] {
        guard !context.blocked, limit > 0 else { return [] }
        let notes = (try? await recall(query: query, context: context, limit: limit)) ?? []
        var hits = notes.map {
            MemorySearchHit(
                relativePath: $0.pathOrURL, section: $0.title,
                blockID: String($0.id.dropFirst("memory:".count)), snippet: $0.snippet, rank: -$0.score)
        }
        if hits.count < limit && context.visibleOwners.contains(.shared) {
            hits += try await search(query: query, limit: limit - hits.count, isPrivateSpace: false)
        }
        return Array(hits.prefix(limit))
    }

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
        let handle = try openIfNeeded()
        let columns =
            "b.id, b.file, b.kind, b.title, b.scope_label, b.excerpt, b.token_cost, b.pin, b.muted, b.approved, b.updated_at, \(Self.effectiveExpiry), b.hit_count, b.last_used_at, b.status"
        let expressions = query.map { Self.matchExpressions(for: $0, columns: "{title excerpt}") } ?? []
        var found: [(summary: MemoryNoteSummary, rank: Double)] = []
        for owner in owners {
            let row = { (stmt: OpaquePointer) in (self.summary(stmt, owner: owner), sqlite3_column_double(stmt, 15)) }
            guard !expressions.isEmpty else {
                found += try queryRows(
                    handle,
                    "SELECT \(columns), 0 FROM blocks b WHERE b.owner = ?1 ORDER BY b.pin DESC, b.updated_at DESC, b.id LIMIT ?2",
                    bind: {
                        self.bindText($0, 1, owner.rawValue)
                        sqlite3_bind_int($0, 2, Int32(limit))
                    }, row: row)
                continue
            }
            guard let fts = try knownFTSTable(handle, for: owner) else { continue }
            for expression in expressions {
                let rows = try queryRows(
                    handle,
                    """
                    SELECT \(columns), bm25(\(fts), 3.0, 1.0) FROM \(fts) JOIN blocks b ON b.rid = \(fts).rowid
                    WHERE \(fts) MATCH ?1 AND b.owner = ?2 ORDER BY bm25(\(fts), 3.0, 1.0) LIMIT ?3
                    """,
                    bind: {
                        self.bindText($0, 1, expression)
                        self.bindText($0, 2, owner.rawValue)
                        sqlite3_bind_int($0, 3, Int32(limit))
                    }, row: row)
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
        let handle = try openIfNeeded()
        var counts: [MemoryOwner: Int] = [:]
        for owner in owners {
            counts[owner] = try queryRows(
                handle, "SELECT COUNT(*) FROM blocks WHERE owner = ?1",
                bind: { self.bindText($0, 1, owner.rawValue) }, row: { Int(sqlite3_column_int64($0, 0)) }
            ).first
        }
        return counts
    }

    private func summary(_ stmt: OpaquePointer, owner: MemoryOwner) -> MemoryNoteSummary {
        let expiresAt: Date? =
            sqlite3_column_type(stmt, 11) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11))
        return MemoryNoteSummary(
            id: textColumn(stmt, 0),
            owner: owner,
            relativePath: textColumn(stmt, 1),
            kind: MemoryBlockMetadata.Kind(rawValue: textColumn(stmt, 2)) ?? .note,
            title: textColumn(stmt, 3),
            scopeLabel: textColumn(stmt, 4),
            excerpt: textColumn(stmt, 5),
            tokenCost: Int(sqlite3_column_int64(stmt, 6)),
            isPinned: sqlite3_column_int(stmt, 7) != 0,
            isMuted: sqlite3_column_int(stmt, 8) != 0,
            isApproved: sqlite3_column_int(stmt, 9) != 0,
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10)),
            expiresAt: expiresAt,
            hitCount: Int(sqlite3_column_int64(stmt, 12)),
            lastUsedAt: sqlite3_column_type(stmt, 13) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13)),
            status: MemoryFactStatus(rawValue: textColumn(stmt, 14)) ?? .archived
        )
    }
}
