import Foundation

// MARK: - Types

/// An inspectable consolidation change set. Nothing changes until `MemoryConsolidator.apply(_:context:)`.
public struct MemoryConsolidationPlan: Sendable, Codable, Equatable {
    public enum Action: String, Sendable, Codable {
        case removeDuplicate
        case archiveExpired
        case archiveStaleEpisode
    }

    public struct Change: Sendable, Codable, Equatable, Identifiable {
        public var id: String { blockID }
        public let action: Action
        public let blockID: String
        public let relativePath: String
        /// SHA-256 of the file when planned; a later manual edit makes apply skip this change.
        public let baseDigest: String
        public let beforeText: String
        /// `nil` when the note leaves retrieval (archived or removed).
        public let afterText: String?
        public let keptBlockID: String?
        public let reason: String
    }

    /// Two close notes that aren't word-for-word copies, such as one negating the other. Both stay until a person
    /// resolves them.
    public struct Contradiction: Sendable, Codable, Equatable {
        public let blockIDs: [String]
        public let subject: String
        public let excerpts: [String]
    }

    public let id: UUID
    public let createdAt: Date
    public let changes: [Change]
    public let contradictions: [Contradiction]

    public var isEmpty: Bool { changes.isEmpty && contradictions.isEmpty }
}

public struct MemoryConsolidationResult: Sendable, Equatable {
    public let transactionIDs: [MemoryTransactionID]
    public let appliedBlockIDs: [String]
    /// Changes skipped because the file changed since planning or the change can't fit the undo journal.
    public let skippedBlockIDs: [String]
}

// MARK: - Consolidator

/// "Calm Dream": on-demand consolidation with no daemon, timer, or model call. It plans duplicate removal, expired
/// and stale-episode archiving, and contradiction flags; applies them as reversible journal transactions sized to
/// the journal cap; and undoes any of them in one call. Pinned notes never decay or get deduplicated away.
public struct MemoryConsolidator: Sendable {
    public struct Options: Sendable {
        public var staleEpisodeDays: Int
        /// Word overlap at which two notes that aren't word-for-word copies go to review instead of archiving.
        public var reviewOverlap: Double
        public var contradictionOverlap: Double
        public var batchSize: Int

        public init(
            staleEpisodeDays: Int = 90, reviewOverlap: Double = 0.7, contradictionOverlap: Double = 0.5,
            batchSize: Int = 32
        ) {
            self.staleEpisodeDays = staleEpisodeDays
            self.reviewOverlap = reviewOverlap
            self.contradictionOverlap = contradictionOverlap
            self.batchSize = batchSize
        }
    }

    private static let negations: Set<String> = [
        "never", "not", "no", "don't", "dont", "doesn't", "isn't", "can't", "cannot", "avoid", "stop", "without",
        "disable",
    ]

    public let vault: MemoryVault
    public let options: Options
    private let nowProvider: @Sendable () -> Date

    public init(
        vault: MemoryVault, options: Options = Options(), nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.vault = vault
        self.options = options
        self.nowProvider = nowProvider
    }

    // MARK: - Planning

    /// Plans changes over the notes visible to `context`, checking for cancellation every `batchSize` notes.
    public func plan(context: MemoryAccessContext) async throws -> MemoryConsolidationPlan {
        let now = nowProvider()
        guard !context.isPrivateSpace else {
            return MemoryConsolidationPlan(id: UUID(), createdAt: now, changes: [], contradictions: [])
        }
        let files = try await vault.visibleNoteFiles(owners: context.visibleOwners)
        var changes: [MemoryConsolidationPlan.Change] = []
        var leaving = Set<String>()
        for (offset, file) in files.enumerated() {
            if offset % max(1, options.batchSize) == 0 { try Task.checkCancellation() }
            let metadata = file.metadata
            if metadata.isExpired(at: now) {
                changes.append(
                    change(.archiveExpired, file, kept: nil, reason: "Its \(metadata.ttlDays ?? 0)-day TTL has passed.")
                )
                leaving.insert(metadata.id)
            } else if metadata.kind == .episode, !metadata.pin,
                now.timeIntervalSince(metadata.updatedAt) > Double(options.staleEpisodeDays) * 86_400
            {
                changes.append(
                    change(
                        .archiveStaleEpisode, file, kept: nil,
                        reason: "Episode older than \(options.staleEpisodeDays) days."))
                leaving.insert(metadata.id)
            }
        }

        var contradictions: [MemoryConsolidationPlan.Contradiction] = []
        let groups = Dictionary(grouping: files.filter { !leaving.contains($0.metadata.id) }) {
            "\($0.path.owner)|\(MemoryNoteFile.scopeJSON($0.metadata.scope))|\($0.metadata.kind.rawValue)"
        }
        for key in groups.keys.sorted() {
            try Task.checkCancellation()
            // Keep pinned, then newest, then lowest ID; cap the quadratic pass per group.
            let items = groups[key, default: []].sorted { a, b in
                if a.metadata.pin != b.metadata.pin { return a.metadata.pin }
                if a.metadata.updatedAt != b.metadata.updatedAt { return a.metadata.updatedAt > b.metadata.updatedAt }
                return a.metadata.id < b.metadata.id
            }.prefix(500)
            let words = items.map { Self.words($0.body) }
            // Only byte-identical note bodies archive on their own. Any difference
            // in word order, signs, punctuation, or whitespace (such as two
            // filenames differing by a space) goes to review instead.
            var keptBy: [Int: Int] = [:]
            var conflicts: [(Int, Int)] = []
            for i in items.indices where keptBy[i] == nil {
                for j in items.indices where j > i && keptBy[j] == nil {
                    if items[i].rawBodyData == items[j].rawBodyData {
                        guard !items[j].metadata.pin else { continue }
                        let reason = "Archives \"\(items[j].title)\" as a copy of \"\(items[i].title)\", which stays."
                        changes.append(change(.removeDuplicate, items[j], kept: items[i].metadata.id, reason: reason))
                        keptBy[j] = i
                        continue
                    }
                    let opposed = Self.disagree(words[i], words[j])
                    let overlap = opposed ? options.contradictionOverlap : options.reviewOverlap
                    if Self.jaccard(words[i], words[j]) >= overlap { conflicts.append((i, j)) }
                }
            }
            // A conflict with an archived copy is a conflict with the copy that stays.
            var flagged = Set<[Int]>()
            for (a, b) in conflicts {
                let pair = [keptBy[a] ?? a, keptBy[b] ?? b].sorted()
                guard pair[0] != pair[1], flagged.insert(pair).inserted else { continue }
                let (first, second) = (items[pair[0]], items[pair[1]])
                contradictions.append(
                    .init(
                        blockIDs: [first.metadata.id, second.metadata.id],
                        subject: "Conflicting notes: \"\(first.title)\" vs \"\(second.title)\"",
                        excerpts: [first.excerpt(maxCharacters: 200), second.excerpt(maxCharacters: 200)]))
            }
        }
        return MemoryConsolidationPlan(id: UUID(), createdAt: now, changes: changes, contradictions: contradictions)
    }

    // MARK: - Apply and undo

    /// Applies a plan in reversible batches that each fit the undo journal. Changes whose file moved on since
    /// planning are skipped, preserving manual edits.
    public func apply(_ plan: MemoryConsolidationPlan, context: MemoryAccessContext) async throws
        -> MemoryConsolidationResult
    {
        guard !context.isPrivateSpace else {
            return MemoryConsolidationResult(transactionIDs: [], appliedBlockIDs: [], skippedBlockIDs: [])
        }
        let limit = await vault.journal.maxTransactionBytes
        var skipped: [String] = []
        var batches: [[MemoryConsolidationPlan.Change]] = []
        var size = 0
        for change in plan.changes {
            guard try await vault.currentDigest(change.relativePath) == change.baseDigest else {
                skipped.append(change.blockID)
                continue
            }
            let estimate = Self.journalCost(change)
            guard estimate < limit else {
                skipped.append(change.blockID)
                continue
            }
            if batches.isEmpty || size + estimate > limit {
                batches.append([])
                size = 0
            }
            batches[batches.count - 1].append(change)
            size += estimate
        }
        var transactions: [MemoryTransactionID] = []
        var applied: [String] = []
        for batch in batches {
            try Task.checkCancellation()
            if let id = try await commit(batch) {
                transactions.append(id)
                applied += batch.map(\.blockID)
                continue
            }
            // A failed batch (a file changed mid-apply, or its encoding ran over) retries change by change.
            for change in batch {
                if batch.count > 1, let id = try await commit([change]) {
                    transactions.append(id)
                    applied.append(change.blockID)
                } else {
                    skipped.append(change.blockID)
                }
            }
        }
        return MemoryConsolidationResult(
            transactionIDs: transactions, appliedBlockIDs: applied, skippedBlockIDs: skipped)
    }

    /// Reverts one applied batch (or any journaled vault change).
    public func undo(transactionID: MemoryTransactionID, context: MemoryAccessContext) async throws {
        try await vault.undo(transactionID: transactionID, context: context)
    }

    // MARK: - Helpers

    private func commit(_ group: [MemoryConsolidationPlan.Change]) async throws -> MemoryTransactionID? {
        let writes = group.map {
            MemoryPlannedWrite(relativePath: $0.relativePath, baseDigest: $0.baseDigest, newData: nil, archive: true)
        }
        let label = group.count == 1 ? "Calm Dream: \(group[0].reason)" : "Calm Dream: \(group.count) changes"
        do {
            return try await vault.applyJournaled(label: label, writes: writes)
        } catch MemoryNoteError.digestMismatch, MemoryNoteError.invalidNote {
            return nil
        }
    }

    private func change(_ action: MemoryConsolidationPlan.Action, _ file: MemoryNoteFile, kept: String?, reason: String)
        -> MemoryConsolidationPlan.Change
    {
        .init(
            action: action, blockID: file.metadata.id, relativePath: file.path.relativePath,
            baseDigest: MemoryVault.sha256Hex(file.data),
            beforeText: file.body, afterText: nil, keptBlockID: kept, reason: reason)
    }

    /// Upper bound on a change's journal bytes: JSON escaping can grow text, and frontmatter rides along.
    private static func journalCost(_ change: MemoryConsolidationPlan.Change) -> Int {
        change.beforeText.utf8.count * 13 / 10 + 1_024
    }

    static func words(_ text: String) -> Set<String> {
        Set(
            text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init).filter {
                $0.count > 1 || Self.negations.contains($0)
            })
    }

    /// Whether exactly one of two notes negates, as "Always use pnpm" and "Never use pnpm" do.
    static func disagree(_ a: Set<String>, _ b: Set<String>) -> Bool {
        a.isDisjoint(with: negations) != b.isDisjoint(with: negations)
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        let union = a.union(b).count
        return union == 0 ? 1 : Double(a.intersection(b).count) / Double(union)
    }
}
