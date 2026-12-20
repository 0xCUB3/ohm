import Foundation

// MARK: - Types

/// Precondition on the destination file's raw SHA-256 digest before `writeNote` writes it.
enum ExpectedFileDigest: Sendable {
    case any
    case absent
    case matching(String)
}

/// A v2 note as read for one turn: metadata, owner, body, and whether its exact content is approved.
public struct MemoryNoteRecord: Sendable, Equatable {
    public let metadata: MemoryBlockMetadata
    public let owner: MemoryOwner
    public let relativePath: String
    public let title: String
    public let body: String
    public let extraFields: [MemoryNoteField]
    public let approvalDigest: String
    public let isApproved: Bool

    init(file: MemoryNoteFile, approved: Bool) {
        metadata = file.metadata
        owner = file.path.owner
        relativePath = file.path.relativePath
        title = file.title
        body = file.body
        extraFields = file.extraFields
        approvalDigest = file.approvalDigest
        isApproved = approved
    }
}

public struct MemoryIndexSyncReport: Sendable, Equatable {
    public var scanned = 0
    public var unchanged = 0
    public var rehashed = 0
    public var reindexed = 0
    public var removed = 0
    public var unapproved = 0
    public var invalid: [String] = []
    public var conflicts: [String] = []

    public init() {}
}

// MARK: - v2 notes

extension MemoryVault {
    // MARK: - Publication

    /// Publishes text the person entered or selected through a native action. The exact content is approved, so the
    /// router may deliver it. Secrets are scrubbed and refusal boilerplate dropped first; refusal-only text throws
    /// `refusedContent`. Returns `nil` with zero I/O in a Private Space.
    @discardableResult
    public func rememberNote(
        _ text: String,
        kind: MemoryBlockMetadata.Kind,
        scope: MemoryBlockMetadata.Scope,
        context: MemoryAccessContext,
        id: String? = nil,
        tags: [String] = [],
        ttlDays: Int? = nil,
        pin: Bool = false,
        source: MemoryBlockMetadata.Source = .user,
        sourceRef: String? = nil,
        extraFields: [MemoryNoteField] = []
    ) async throws -> MemoryNoteRecord? {
        try await writeNote(
            text, kind: kind, scope: scope, context: context, id: id, tags: tags, ttlDays: ttlDays, pin: pin,
            source: source, sourceRef: sourceRef, extraFields: extraFields, approve: true, replaceExisting: false
        )
    }

    /// Stores agent-, web-, or import-derived text as an unapproved note. It is never delivered until
    /// `approveNote(blockID:expectedDigest:context:)` approves its exact digest.
    @discardableResult
    public func proposeNote(
        _ text: String,
        kind: MemoryBlockMetadata.Kind,
        scope: MemoryBlockMetadata.Scope,
        context: MemoryAccessContext,
        id: String? = nil,
        tags: [String] = [],
        ttlDays: Int? = nil,
        source: MemoryBlockMetadata.Source = .observed,
        sourceRef: String? = nil,
        confidence: Double = 0.5,
        extraFields: [MemoryNoteField] = []
    ) async throws -> MemoryNoteRecord? {
        try await writeNote(
            text, kind: kind, scope: scope, context: context, id: id, tags: tags, ttlDays: ttlDays, pin: false,
            source: source, sourceRef: sourceRef, confidence: confidence, extraFields: extraFields,
            approve: false, replaceExisting: false
        )
    }

    // MARK: - Reading

    public func readNote(blockID: String, context: MemoryAccessContext) async throws -> MemoryNoteRecord? {
        guard !context.isPrivateSpace, let file = try await locateNote(blockID: blockID, context: context) else {
            return nil
        }
        return MemoryNoteRecord(file: file, approved: try isApproved(file))
    }

    /// Reads a v2 note directly by vault-relative path only when it satisfies every approval, visibility, and
    /// deliverability gate. Succeeds even when the file was renamed while keeping its frontmatter ID.
    public func readApprovedNote(at relativePath: String, context: MemoryAccessContext) async throws -> MemoryNoteFile?
    {
        guard !context.isPrivateSpace,
            let notePath = MemoryNotePath(relativePath: relativePath),
            context.visibleOwners.contains(notePath.owner),
            let file = try loadNoteFile(notePath.relativePath),
            try isDeliverableApproved(file)
        else {
            return nil
        }
        return file
    }

    /// Reads a v2 note by block ID only when it satisfies every approval, visibility, and deliverability gate.
    public func readApprovedNote(blockID: String, context: MemoryAccessContext) async throws -> MemoryNoteFile? {
        guard !context.isPrivateSpace,
            let file = try await locateNote(blockID: blockID, context: context),
            try isDeliverableApproved(file)
        else {
            return nil
        }
        return file
    }

    private func isDeliverableApproved(_ file: MemoryNoteFile) throws -> Bool {
        guard file.invalidReason == nil,
            !file.metadata.muted,
            !file.metadata.isExpired(at: nowProvider())
        else {
            return false
        }
        return try isApproved(file)
    }

    /// Whether forgetting `blockID` fits within the bounded undo journal (false for oversized notes).
    public func isForgetUndoable(blockID: String, context: MemoryAccessContext) async throws -> Bool {
        guard !context.isPrivateSpace,
            let file = try await locateNote(blockID: blockID, context: context)
        else {
            return false
        }
        let id = MemoryTransactionID(rawValue: UUID().uuidString.lowercased())
        let before = MemoryRiskScanner.scrubSecrets(String(decoding: file.data, as: UTF8.self)).scrubbed
        let entry = MemoryJournalTransaction.Entry(
            relativePath: file.path.relativePath,
            before: before,
            beforeDigest: Self.sha256Hex(Data(before.utf8)),
            afterDigest: nil,
            archivePath: nil
        )
        let tx = MemoryJournalTransaction(
            id: id, label: "Forget \(file.title)", createdAt: nowProvider(), entries: [entry])
        return ((try? MemoryChangeJournal.encode(tx).count) ?? Int.max) < journal.maxTransactionBytes
    }

    /// Visible notes whose current content is not approved: proposals, imported rules, and external edits.
    public func pendingApprovals(context: MemoryAccessContext) async throws -> [MemoryNoteRecord] {
        guard !context.isPrivateSpace else { return [] }
        let owners = context.visibleOwners
        let rows = try await indexValue { try await $0.blockRows(owners: owners, approved: false) }
        var records: [MemoryNoteRecord] = []
        for row in rows {
            guard let file = try loadNoteFile(row.file), file.metadata.id == row.id else { continue }
            records.append(MemoryNoteRecord(file: file, approved: try isApproved(file)))
        }
        return records.filter { !$0.isApproved }
    }

    /// Recent undoable transactions, newest last, for the bounded undo window.
    public func recentTransactions(context: MemoryAccessContext) throws -> [MemoryJournalTransaction] {
        guard !context.isPrivateSpace else { return [] }
        return try journal.transactions()
    }

    // MARK: - Per-block actions

    /// Approves a note's exact current content. Throws `digestMismatch` if it changed since it was shown.
    @discardableResult
    public func approveNote(blockID: String, expectedDigest: String, context: MemoryAccessContext) async throws
        -> MemoryNoteRecord
    {
        guard !context.isPrivateSpace else { throw MemoryNoteError.privateSpace }
        guard let file = try await locateNote(blockID: blockID, context: context) else {
            throw MemoryNoteError.blockNotFound(blockID)
        }
        if let reason = file.invalidReason { throw MemoryNoteError.invalidNote(reason) }
        guard file.approvalDigest == expectedDigest else {
            throw MemoryNoteError.digestMismatch(expected: expectedDigest, actual: file.approvalDigest)
        }
        try withLedger {
            try $0.approve(owner: file.path.owner, id: file.metadata.id, digest: file.approvalDigest, at: nowProvider())
        }
        try await indexNotePaths([file.path.relativePath])
        return MemoryNoteRecord(file: file, approved: true)
    }

    /// Rejects a pending proposal whose exact current digest matches `expectedDigest`. Refuses already-approved notes
    /// so rejection can never delete approved memory. Oversized proposals are removed directly and return `nil`.
    @discardableResult
    public func rejectProposal(blockID: String, expectedDigest: String, context: MemoryAccessContext) async throws
        -> MemoryTransactionID?
    {
        guard !context.isPrivateSpace else { throw MemoryNoteError.privateSpace }
        guard let file = try await locateNote(blockID: blockID, context: context) else {
            throw MemoryNoteError.blockNotFound(blockID)
        }
        guard try !isApproved(file) else {
            throw MemoryNoteError.invalidNote("note is already approved")
        }
        guard file.approvalDigest == expectedDigest else {
            throw MemoryNoteError.digestMismatch(expected: expectedDigest, actual: file.approvalDigest)
        }
        return try await applyJournaled(
            label: "Reject \(file.title)",
            writes: [
                MemoryPlannedWrite(
                    relativePath: file.path.relativePath, baseDigest: Self.sha256Hex(file.data), newData: nil,
                    archive: false)
            ],
            allowUnjournaledOversize: true)
    }

    /// Replaces a note's body through a native edit, approving the new content. Unknown fields and frontmatter
    /// bytes are kept; edits within the undo journal size limit stay recoverable through `undo(transactionID:context:)`,
    /// while oversized edits apply directly without a journal entry and return `nil`.
    @discardableResult
    public func editNote(blockID: String, newBody: String, context: MemoryAccessContext) async throws
        -> MemoryTransactionID?
    {
        guard !context.isPrivateSpace else { throw MemoryNoteError.privateSpace }
        guard let file = try await locateNote(blockID: blockID, context: context) else {
            throw MemoryNoteError.blockNotFound(blockID)
        }
        let cleaned = Self.cleanNoteText(newBody)
        guard !cleaned.isEmpty else { throw MemoryNoteError.refusedContent }
        let updated = MemoryNoteFile(path: file.path, data: file.replacingBody(cleaned))
        let stamped = MemoryNoteFile(
            path: file.path,
            data: updated.settingField("updated_at", rawValue: MemoryNoteFile.formatDate(nowProvider())))
        try withLedger {
            try $0.approve(
                owner: stamped.path.owner, id: stamped.metadata.id, digest: stamped.approvalDigest, at: nowProvider())
        }
        return try await applyJournaled(
            label: "Edit \(file.title)",
            writes: [
                MemoryPlannedWrite(
                    relativePath: file.path.relativePath, baseDigest: Self.sha256Hex(file.data), newData: stamped.data,
                    archive: false)
            ],
            allowUnjournaledOversize: true)
    }

    /// Pins or unpins a note. Pinned notes route on every turn in their owner and never expire. Approval is unchanged.
    public func pin(blockID: String, pinned: Bool = true, context: MemoryAccessContext) async throws {
        try await setField(blockID: blockID, field: .scalar("pin", String(pinned)), context: context)
    }

    /// Mutes or unmutes a note. Muted notes stay in the vault but are never delivered.
    public func setMuted(blockID: String, muted: Bool, context: MemoryAccessContext) async throws {
        try await setField(blockID: blockID, field: .scalar("muted", String(muted)), context: context)
    }

    /// Removes a note from the vault and the index in one journaled transaction; `undo` restores it until the
    /// transaction rotates out of the bounded journal. Oversized notes are removed directly without a journal entry.
    /// Returns `(forgotten: false, transactionID: nil)` in a Private Space or when the note does not exist.
    @discardableResult
    public func forgetNote(
        blockID: String, context: MemoryAccessContext, allowUnjournaledOversize: Bool = true
    ) async throws -> (forgotten: Bool, transactionID: MemoryTransactionID?) {
        guard !context.isPrivateSpace else { return (false, nil) }
        guard let file = try await locateNote(blockID: blockID, context: context) else {
            return (false, nil)
        }
        let transactionID = try await applyJournaled(
            label: "Forget \(file.title)",
            writes: [
                MemoryPlannedWrite(
                    relativePath: file.path.relativePath, baseDigest: Self.sha256Hex(file.data), newData: nil,
                    archive: false)
            ],
            allowUnjournaledOversize: allowUnjournaledOversize)
        return (true, transactionID)
    }

    /// Removes a note from the vault and the index in one journaled transaction; `undo` restores it until the
    /// transaction rotates out of the bounded journal. Oversized notes are removed directly and return `nil`.
    /// Returns `nil` with zero I/O in a Private Space.
    @discardableResult
    public func forget(blockID: String, context: MemoryAccessContext) async throws -> MemoryTransactionID? {
        guard !context.isPrivateSpace else { return nil }
        let result = try await forgetNote(blockID: blockID, context: context)
        guard result.forgotten else {
            throw MemoryNoteError.blockNotFound(blockID)
        }
        return result.transactionID
    }

    /// Reverts a journaled transaction. Paths edited since are left alone and reported as `undoConflict`.
    public func undo(transactionID: MemoryTransactionID, context: MemoryAccessContext) async throws {
        guard !context.isPrivateSpace else { throw MemoryNoteError.privateSpace }
        guard let transaction = try journal.transactions().first(where: { $0.id == transactionID }) else {
            throw MemoryNoteError.transactionNotFound(transactionID.rawValue)
        }
        for entry in transaction.entries {
            let current = try currentDigest(entry.relativePath)
            guard current == entry.afterDigest || current == entry.beforeDigest else {
                throw MemoryNoteError.undoConflict(entry.relativePath)
            }
        }
        for entry in transaction.entries.reversed() {
            guard try currentDigest(entry.relativePath) != entry.beforeDigest else { continue }
            let url = rootDirectory.appendingPathComponent(entry.relativePath)
            if let before = entry.before {
                try io.writeData(Data(before.utf8), to: url)
            } else {
                try io.removeItem(at: url)
            }
            if let archivePath = entry.archivePath {
                try io.removeItem(at: rootDirectory.appendingPathComponent(archivePath))
            }
        }
        try journal.remove(transactionID)
        try await indexNotePaths(transaction.entries.map(\.relativePath))
    }

    /// Moves a legacy `^block-id` card into a v2 note with the same ID, approved as a native action, and removes the
    /// card from its v1 file without touching other bytes. Legacy cards have no Space, so the caller picks one.
    @discardableResult
    public func adoptLegacyBlock(
        blockID: String,
        relativePath: String,
        kind: MemoryBlockMetadata.Kind,
        scope: MemoryBlockMetadata.Scope,
        context: MemoryAccessContext
    ) async throws -> MemoryNoteRecord? {
        guard !context.isPrivateSpace else { return nil }
        guard let text = try readFile(relativePath: relativePath, isPrivateSpace: false),
            let block = MemoryBlockParser.parse(Data(text.utf8)).first(where: { $0.id == blockID })
        else {
            throw MemoryNoteError.blockNotFound(blockID)
        }
        let body = block.content.drop { "-*+ ".contains($0) }
        let record = try await rememberNote(
            String(body), kind: kind, scope: scope, context: context, id: blockID, sourceRef: "v1:\(relativePath)")
        _ = try await forgetBlock(blockID: blockID, in: relativePath, isPrivateSpace: false)
        return record
    }

    /// Writes coalesced hit counts into `hit_count` during idle. Counts only break ranking ties; losing them is safe.
    public func checkpointHitCounts(_ hits: [String: Int], context: MemoryAccessContext) async throws {
        guard !context.isPrivateSpace else { return }
        for (blockID, count) in hits.sorted(by: { $0.key < $1.key }) where count > 0 {
            guard let file = try await locateNote(blockID: blockID, context: context) else { continue }
            try await writeIndexed(
                file.path, file.settingField("hit_count", rawValue: String(file.metadata.hitCount + count)))
        }
    }

    /// Drops the cached approval ledger; it reloads lazily on the next v2 call. The index write chain is kept so an
    /// in-flight write still lands in order.
    public func relieveMemoryPressure() {
        approvalLedger = nil
    }

    // MARK: - Index reconciliation

    /// Brings the index up to date with v2 notes on disk. Files whose `(dev, ino, size, mtime_ns, ctime_ns)` match
    /// the index are skipped without reading; changed ones are hashed and only re-indexed when their bytes changed.
    /// Runs on explicit refresh or activation only, in transactions of `batchSize` files.
    @discardableResult
    public func refreshIndex(context: MemoryAccessContext, batchSize: Int = 64) async throws -> MemoryIndexSyncReport {
        guard !context.isPrivateSpace else { return MemoryIndexSyncReport() }
        var paths: [String] = []
        for root in MemoryNotePath.roots {
            let rootURL = rootDirectory.appendingPathComponent(root, isDirectory: true)
            paths += try io.listFiles(under: rootURL).map(relativePath(for:)).filter {
                MemoryNotePath(relativePath: $0) != nil || $0.hasSuffix("/pack.yaml")
            }
        }
        return try await reconcile(paths: paths, removeMissing: true, batchSize: batchSize)
    }

    /// Re-checks specific notes (for example ones the router skipped because their file changed).
    @discardableResult
    public func reconcile(relativePaths: [String], context: MemoryAccessContext) async throws -> MemoryIndexSyncReport {
        guard !context.isPrivateSpace else { return MemoryIndexSyncReport() }
        return try await reconcile(paths: relativePaths, removeMissing: false, batchSize: 64)
    }

    private func reconcile(paths: [String], removeMissing: Bool, batchSize: Int) async throws -> MemoryIndexSyncReport {
        var report = MemoryIndexSyncReport()
        let known = try await indexValue { try await $0.fileStamps(isPrivateSpace: false) }
        let onDisk = Set(paths)
        var changedPacks = Set<String>()
        var pending: [NoteIndexChange] = []
        let flush = { [self] (changes: [NoteIndexChange]) async throws -> [String] in
            try await indexValue { try await $0.applyNoteChanges(changes, isPrivateSpace: false) }
        }
        // Remove missing paths before indexing new or changed files so renaming a note keeps its ID conflict-free.
        if removeMissing {
            for path in known.keys.sorted() where !onDisk.contains(path) {
                pending.append(.remove(path: path))
                report.removed += 1
                if pending.count >= max(1, batchSize) {
                    report.conflicts += try await flush(pending)
                    pending.removeAll()
                }
            }
        }
        var missingPaths: [String] = []
        var existingEntries: [(path: String, stamp: MemoryFileStamp)] = []
        for path in paths {
            if let stamp = MemoryFileStamp.of(path: rootDirectory.appendingPathComponent(path).path) {
                existingEntries.append((path, stamp))
            } else {
                missingPaths.append(path)
            }
        }
        // Handle missing targeted paths before existing ones so targeted rename reconciles stay conflict-free.
        for path in missingPaths.sorted() {
            try Task.checkCancellation()
            report.scanned += 1
            if known[path] != nil {
                pending.append(.remove(path: path))
                report.removed += 1
                if pending.count >= max(1, batchSize) {
                    report.conflicts += try await flush(pending)
                    pending.removeAll()
                }
            }
        }
        let ordered = existingEntries.sorted {
            $0.path.hasSuffix("pack.yaml") && !$1.path.hasSuffix("pack.yaml")
        }
        for (path, stamp) in ordered {
            try Task.checkCancellation()
            report.scanned += 1
            let packDirectory = path.hasSuffix("/pack.yaml") ? String(path.dropLast("/pack.yaml".count)) : nil
            let notePack = MemoryNotePath(relativePath: path).flatMap { path -> String? in
                if case .pack = path.area { return path.relativePath.components(separatedBy: "/notes/").first }
                return nil
            }
            let previous = known[path]
            let forced = notePack.map(changedPacks.contains) ?? false
            if previous?.stamp == stamp, !forced {
                report.unchanged += 1
                continue
            }
            let data = try io.readData(at: rootDirectory.appendingPathComponent(path))
            let digest = Self.sha256Hex(data)
            report.rehashed += 1
            if previous?.digest == digest, !forced {
                pending.append(.restamp(path: path, stamp: stamp))
            } else if let packDirectory {
                changedPacks.insert(packDirectory)
                pending.append(.upsert(path: path, stamp: stamp, digest: digest, note: nil))
            } else {
                let change = try indexChange(path: path, data: data, stamp: stamp)
                if case .upsert(_, _, _, let note) = change {
                    if let note {
                        report.reindexed += 1
                        if !note.approved { report.unapproved += 1 }
                    } else {
                        report.invalid.append(path)
                    }
                }
                pending.append(change)
            }
            if pending.count >= max(1, batchSize) {
                report.conflicts += try await flush(pending)
                pending.removeAll()
            }
        }
        report.conflicts += try await flush(pending)
        return report
    }

    // MARK: - Write gate

    // swiftlint:disable:next function_parameter_count
    func writeNote(
        _ text: String,
        kind: MemoryBlockMetadata.Kind,
        scope: MemoryBlockMetadata.Scope,
        context: MemoryAccessContext,
        id: String?,
        tags: [String],
        ttlDays: Int?,
        pin: Bool,
        source: MemoryBlockMetadata.Source,
        sourceRef: String?,
        confidence: Double = 1,
        extraFields: [MemoryNoteField],
        approve: Bool,
        replaceExisting: Bool,
        updatedAt: Date? = nil,
        expectedDigest: ExpectedFileDigest = .any
    ) async throws -> MemoryNoteRecord? {
        guard let owner = context.writeOwner else { return nil }
        guard searchIndex != nil else { throw MemoryNoteError.indexUnavailable }
        if case .space(let spaceID) = scope, spaceID != context.spaceID { throw MemoryNoteError.notVisible(spaceID) }
        let body = Self.cleanNoteText(text)
        guard !body.isEmpty else { throw MemoryNoteError.refusedContent }
        let blockID = id ?? Self.generateNoteID(for: body)
        guard MemoryBlockParser.isValidBlockID(blockID),
            let area = noteArea(scope: scope, kind: kind, owner: owner, date: updatedAt ?? nowProvider()),
            let path = MemoryNotePath.make(owner: owner, area: area, fileStem: blockID)
        else {
            throw MemoryNoteError.invalidNote("no valid vault path for \(blockID)")
        }
        let existingFile = try await indexValue { try await $0.blockFile(id: blockID, owners: nil) }
        let existing = try loadNoteFile(path.relativePath)
        switch expectedDigest {
        case .any:
            break
        case .absent:
            if let existing {
                throw MemoryNoteError.digestMismatch(expected: "absent", actual: Self.sha256Hex(existing.data))
            }
        case .matching(let expected):
            let currentDigest = existing.map { Self.sha256Hex($0.data) }
            guard currentDigest == expected else {
                throw MemoryNoteError.digestMismatch(expected: expected, actual: currentDigest ?? "absent")
            }
        }
        if (existingFile != nil && existingFile != path.relativePath) || (existing != nil && !replaceExisting) {
            throw MemoryNoteError.invalidNote("a note with ID \(blockID) already exists")
        }
        let metadata = MemoryBlockMetadata(
            id: blockID, kind: kind, scope: scope, confidence: confidence, source: source, sourceRef: sourceRef,
            pin: pin,
            ttlDays: ttlDays, tags: tags, updatedAt: updatedAt ?? nowProvider(),
            hitCount: existing?.metadata.hitCount ?? 0,
            muted: existing?.metadata.muted ?? false
        )
        let data: Data
        if let existing {
            let fields: [MemoryNoteField] =
                [
                    .init(key: "kind", rawValue: kind.rawValue),
                    .init(key: "scope", rawValue: MemoryNoteFile.scopeYAML(scope, owner: owner)),
                    .init(key: "source", rawValue: source.rawValue),
                    .scalar("updated_at", MemoryNoteFile.formatDate(metadata.updatedAt)),
                ] + (sourceRef.map { [.scalar("source_ref", $0)] } ?? []) + extraFields
            data = MemoryNoteFile(path: path, data: existing.settingFields(fields)).replacingBody(body)
        } else {
            data = MemoryNoteFile.render(metadata: metadata, owner: owner, body: body, extraFields: extraFields)
        }
        let file = MemoryNoteFile(path: path, data: data)
        if approve {
            // Ledger first: a crash before the file write leaves the old text unapproved, never the reverse.
            try withLedger { try $0.approve(owner: owner, id: blockID, digest: file.approvalDigest, at: nowProvider()) }
        }
        try await writeIndexed(path, data)
        return MemoryNoteRecord(file: file, approved: try isApproved(file))
    }

    /// Secret scrubbing then refusal/meta-chatter stripping, applied to every v2 write.
    static func cleanNoteText(_ text: String) -> String {
        let scrubbed = MemoryRiskScanner.scrubSecrets(text).scrubbed
        return MemoryRiskScanner.stripRefusals(scrubbed).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func generateNoteID(for body: String) -> String {
        let words = body.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(5).joined(separator: "-")
        let suffix = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(6)
        let stem =
            MemoryNotePath.slug(words).map { String($0.prefix(48)).replacingOccurrences(of: ".", with: "-") } ?? "note"
        let id = "\(stem)-\(suffix)"
        return MemoryBlockParser.isValidBlockID(id) ? id : "note-\(suffix)"
    }

    private func noteArea(
        scope: MemoryBlockMetadata.Scope, kind: MemoryBlockMetadata.Kind, owner: MemoryOwner, date: Date
    ) -> MemoryNotePath.Area? {
        if kind == .rule { return .rules }
        if kind == .episode {
            let components = Calendar(identifier: .gregorian).dateComponents(
                in: TimeZone(secondsFromGMT: 0)!, from: date)
            return .episodic(month: String(format: "%04d-%02d", components.year ?? 1970, components.month ?? 1))
        }
        switch scope {
        case .global: return owner == .shared ? .global : .space
        case .space: return owner == .shared ? nil : .space
        case .site(let origin, let host):
            let domain = host ?? origin.flatMap { URL(string: $0)?.host }
            return domain.flatMap(MemoryNotePath.slug).map { .site(domain: $0) }
        case .project(let slug, _): return MemoryNotePath.slug(slug).map { .project(slug: $0) }
        case .routine(let id): return MemoryNotePath.isSafeSegment(id) ? .routine(id: id) : nil
        case .pack(let id): return MemoryNotePath.slug(id).map { .pack(id: $0) }
        }
    }

    // MARK: - Journaled writes

    var journal: MemoryChangeJournal {
        MemoryChangeJournal(
            rootDirectory: rootDirectory, maxBytes: journalMaxBytes, maxTransactions: journalMaxTransactions)
    }

    /// Verifies every base digest, records the transaction, then applies the writes and re-indexes. A crash after the
    /// journal append leaves some paths at their before digest; undo treats those as already reverted. When
    /// `allowUnjournaledOversize` is `true` and the encoded transaction reaches `journal.maxTransactionBytes`, the
    /// writes still apply without a journal entry and `nil` is returned.
    func applyJournaled(
        label: String,
        writes: [MemoryPlannedWrite],
        allowUnjournaledOversize: Bool = false
    ) async throws -> MemoryTransactionID? {
        let id = MemoryTransactionID(rawValue: UUID().uuidString.lowercased())
        var entries: [MemoryJournalTransaction.Entry] = []
        for write in writes {
            guard MemoryNotePath(relativePath: write.relativePath) != nil else {
                throw MemoryVaultError.invalidRelativePath(write.relativePath)
            }
            let url = rootDirectory.appendingPathComponent(write.relativePath)
            let current = io.fileExists(at: url) ? try io.readData(at: url) : nil
            let currentDigest = current.map(Self.sha256Hex)
            guard currentDigest == write.baseDigest else {
                throw MemoryNoteError.digestMismatch(
                    expected: write.baseDigest ?? "absent", actual: currentDigest ?? "absent")
            }
            let before = current.map { MemoryRiskScanner.scrubSecrets(String(decoding: $0, as: UTF8.self)).scrubbed }
            let archivePath =
                write.archive && write.newData == nil && current != nil
                ? "archive/\(id.rawValue.prefix(8))/\(write.relativePath)" : nil
            entries.append(
                .init(
                    relativePath: write.relativePath,
                    before: before,
                    beforeDigest: before.map { Self.sha256Hex(Data($0.utf8)) },
                    afterDigest: write.newData.map(Self.sha256Hex),
                    archivePath: archivePath
                ))
        }
        let transaction = MemoryJournalTransaction(id: id, label: label, createdAt: nowProvider(), entries: entries)
        let encodedSize = (try? MemoryChangeJournal.encode(transaction).count) ?? Int.max
        let recordedTransactionID: MemoryTransactionID?
        if encodedSize < journal.maxTransactionBytes || !allowUnjournaledOversize {
            try journal.append(transaction)
            recordedTransactionID = id
        } else {
            recordedTransactionID = nil
        }
        for (write, entry) in zip(writes, entries) {
            let url = rootDirectory.appendingPathComponent(write.relativePath)
            if let newData = write.newData {
                try io.writeData(newData, to: url)
            } else {
                if let archivePath = entry.archivePath, let before = entry.before {
                    try io.writeData(Data(before.utf8), to: rootDirectory.appendingPathComponent(archivePath))
                }
                try io.removeItem(at: url)
            }
        }
        try await indexNotePaths(writes.map(\.relativePath))
        return recordedTransactionID
    }

    func currentDigest(_ relativePath: String) throws -> String? {
        let url = rootDirectory.appendingPathComponent(relativePath)
        return io.fileExists(at: url) ? Self.sha256Hex(try io.readData(at: url)) : nil
    }

    // MARK: - Helpers

    /// Finds a visible note by ID through the index and confirms the file still holds it; a stale row is reconciled.
    func locateNote(blockID: String, context: MemoryAccessContext) async throws -> MemoryNoteFile? {
        let owners = context.visibleOwners
        guard let path = try await indexValue({ try await $0.blockFile(id: blockID, owners: owners) }) else {
            return nil
        }
        guard let file = try loadNoteFile(path), file.metadata.id == blockID, owners.contains(file.path.owner) else {
            try await indexNotePaths([path])
            return nil
        }
        return file
    }

    func loadNoteFile(_ relativePath: String) throws -> MemoryNoteFile? {
        guard let path = MemoryNotePath(relativePath: relativePath) else { return nil }
        let url = rootDirectory.appendingPathComponent(relativePath)
        guard io.fileExists(at: url) else { return nil }
        return MemoryNoteFile(path: path, data: try io.readData(at: url))
    }

    /// Every valid v2 note under `owners`, read from disk (consolidation and import previews only).
    func visibleNoteFiles(owners: [MemoryOwner]) throws -> [MemoryNoteFile] {
        var files: [MemoryNoteFile] = []
        for owner in owners {
            let roots = owner.spaceID.map { ["spaces/\($0)"] } ?? MemoryNotePath.roots.filter { $0 != "spaces" }
            for root in roots {
                for url in try io.listFiles(under: rootDirectory.appendingPathComponent(root, isDirectory: true)) {
                    guard let file = try loadNoteFile(relativePath(for: url)), file.path.owner == owner,
                        file.invalidReason == nil
                    else { continue }
                    files.append(file)
                }
            }
        }
        return files.sorted { $0.path.relativePath < $1.path.relativePath }
    }

    func isApproved(_ file: MemoryNoteFile) throws -> Bool {
        try withLedger { $0.isApproved(file) }
    }

    func withLedger<T>(_ body: (inout MemoryApprovalLedger) throws -> T) throws -> T {
        var ledger = approvalLedger ?? MemoryApprovalLedger(rootDirectory: rootDirectory)
        try ledger.refreshIfChanged()
        defer { approvalLedger = ledger }
        return try body(&ledger)
    }

    private func setField(blockID: String, field: MemoryNoteField, context: MemoryAccessContext) async throws {
        guard !context.isPrivateSpace else { return }
        guard let file = try await locateNote(blockID: blockID, context: context) else {
            throw MemoryNoteError.blockNotFound(blockID)
        }
        try await writeIndexed(file.path, file.settingField(field.key, rawValue: field.rawValue))
    }

    private func writeIndexed(_ path: MemoryNotePath, _ data: Data) async throws {
        try io.writeData(data, to: rootDirectory.appendingPathComponent(path.relativePath))
        try await indexNotePaths([path.relativePath])
    }

    /// Re-indexes specific paths from disk, removing rows for files that no longer exist before applying upserts.
    func indexNotePaths(_ paths: [String]) async throws {
        guard searchIndex != nil else { return }
        var removals: [NoteIndexChange] = []
        var upserts: [NoteIndexChange] = []
        for path in Set(paths).sorted() {
            let url = rootDirectory.appendingPathComponent(path)
            guard let stamp = MemoryFileStamp.of(path: url.path) else {
                removals.append(.remove(path: path))
                continue
            }
            upserts.append(try indexChange(path: path, data: try io.readData(at: url), stamp: stamp))
        }
        let changes = removals + upserts
        try await indexValue { [changes] in try await $0.applyNoteChanges(changes, isPrivateSpace: false) }
    }

    private func indexChange(path: String, data: Data, stamp: MemoryFileStamp) throws -> NoteIndexChange {
        let digest = Self.sha256Hex(data)
        guard let notePath = MemoryNotePath(relativePath: path) else {
            return .upsert(path: path, stamp: stamp, digest: digest, note: nil)
        }
        let file = MemoryNoteFile(
            path: notePath, data: data,
            fallbackDate: Date(timeIntervalSince1970: Double(stamp.modifiedNanoseconds) / 1e9))
        guard file.invalidReason == nil else { return .upsert(path: path, stamp: stamp, digest: digest, note: nil) }
        return .upsert(path: path, stamp: stamp, digest: digest, note: try indexedNote(file))
    }

    private func indexedNote(_ file: MemoryNoteFile) throws -> IndexedNote {
        let metadata = file.metadata
        var routes: [MemoryRouteKey] = []
        switch metadata.scope {
        case .site(let origin, let host):
            if let origin { routes.append(.init(kind: "origin", key: origin)) }
            if let host { routes.append(.init(kind: "host", key: host)) }
        case .project(let slug, let path):
            routes.append(.init(kind: "project", key: slug.lowercased()))
            if let path {
                routes.append(.init(kind: "projectPath", key: URL(fileURLWithPath: path).standardizedFileURL.path))
            }
        case .routine(let id):
            routes.append(.init(kind: "routine", key: id))
        case .pack(let id):
            routes += try packRoutes(file.path, packID: id)
        case .global, .space:
            if [.rule, .preference, .convention].contains(metadata.kind) {
                routes.append(.init(kind: "space", key: "*"))
            }
        }
        routes += file.aliasHosts.map { MemoryRouteKey(kind: "alias", key: $0) }
        if metadata.pin { routes.append(.init(kind: "pin", key: "*")) }
        let excerpt = file.excerpt()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return IndexedNote(
            id: metadata.id,
            owner: file.path.owner,
            kind: metadata.kind,
            scopeJSON: MemoryNoteFile.scopeJSON(metadata.scope),
            scopeLabel: metadata.scope.label,
            title: file.title,
            metadataJSON: String(decoding: try encoder.encode(metadata), as: UTF8.self),
            excerpt: excerpt,
            tokenCost: MemoryRouter.estimatedTokens(excerpt),
            pin: metadata.pin,
            muted: metadata.muted,
            approved: try isApproved(file),
            updatedAt: metadata.updatedAt,
            expiresAt: metadata.pin
                ? nil : metadata.ttlDays.map { metadata.updatedAt.addingTimeInterval(Double($0) * 86_400) },
            hitCount: metadata.hitCount,
            routes: routes
        )
    }

    /// Match keys declared by `packs/<id>/pack.yaml`. Packs can only add exact routes; they never execute code,
    /// widen Space access, or grant approval. `enabled: false` turns a pack's routes off.
    private func packRoutes(_ path: MemoryNotePath, packID: String) throws -> [MemoryRouteKey] {
        let prefix = path.owner.spaceID.map { "spaces/\($0)/" } ?? ""
        let url = rootDirectory.appendingPathComponent("\(prefix)packs/\(packID)/pack.yaml")
        guard io.fileExists(at: url) else { return [] }
        var fields: [String: String] = [:]
        var lastKey: String?
        for line in String(decoding: try io.readData(at: url), as: UTF8.self).split(separator: "\n") {
            if line.first == " " || line.hasPrefix("- "), let key = lastKey {
                fields[key, default: ""] += "\n" + line
            } else if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                fields[key] = String(line[line.index(after: colon)...])
                lastKey = key
            }
        }
        guard fields["enabled"].map({ MemoryNoteFile.bool($0) }) ?? true else { return [] }
        return MemoryNoteFile.list(fields["origins"]).compactMap(MemoryAccessContext.normalizedOrigin).map {
            .init(kind: "origin", key: $0)
        }
            + MemoryNoteFile.list(fields["hosts"]).compactMap(MemoryAccessContext.normalizedHost).map {
                .init(kind: "host", key: $0)
            }
            + MemoryNoteFile.list(fields["projects"]).map { .init(kind: "project", key: $0.lowercased()) }
            + MemoryNoteFile.list(fields["routines"]).map { .init(kind: "routine", key: $0) }
    }

    /// Runs an index operation in vault write order (see `serializedIndex`) and returns its value.
    @discardableResult
    func indexValue<T: Sendable>(_ operation: @escaping @Sendable (MemorySearchIndex) async throws -> T) async throws
        -> T
    {
        guard let searchIndex else { throw MemoryNoteError.indexUnavailable }
        let previous = indexTail
        let task = Task {
            _ = await previous?.result
            return try await operation(searchIndex)
        }
        indexTail = Task { _ = try await task.value }
        return try await task.value
    }
}
