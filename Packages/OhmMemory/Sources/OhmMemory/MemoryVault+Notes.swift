import Foundation

// MARK: - Types

/// A v2 note as read for one turn: metadata, owner, body, and whether its exact content is approved.
public struct MemoryNoteRecord: Sendable, Equatable, Identifiable {
    public var id: String { metadata.id }
    public let lastUsedAt: Date?
    public let metadata: MemoryBlockMetadata
    public let owner: MemoryOwner
    public let relativePath: String
    public let title: String
    public let body: String
    public let extraFields: [MemoryNoteField]
    public let approvalDigest: String
    public let isApproved: Bool
    init(file: MemoryNoteFile, approved: Bool, hitCount: Int? = nil, lastUsedAt: Date? = nil) {
        self.lastUsedAt = lastUsedAt
        var value = file.metadata
        if let hitCount { value.hitCount = hitCount }
        metadata = value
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
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    // MARK: - Publication

    /// Publishes user-entered text (scrubbed, refusal-stripped, approved). Returns `nil` in a Private Space.
    @discardableResult
    public func rememberNote(
        _ text: String, kind: MemoryBlockMetadata.Kind, scope: MemoryBlockMetadata.Scope,
        context: MemoryAccessContext, id: String? = nil, tags: [String] = [], ttlDays: Int? = nil,
        pin: Bool = false, source: MemoryBlockMetadata.Source = .user, sourceRef: String? = nil,
        extraFields: [MemoryNoteField] = []
    ) async throws -> MemoryNoteRecord? {
        try await writeNote(
            text, kind: kind, scope: scope, context: context, id: id, tags: tags, ttlDays: ttlDays,
            pin: pin, source: source, sourceRef: sourceRef, extraFields: extraFields, approve: true)
    }
    /// Stores agent-, web-, or import-derived text as an unapproved note until its exact digest is approved.
    @discardableResult
    public func proposeNote(
        _ text: String, kind: MemoryBlockMetadata.Kind, scope: MemoryBlockMetadata.Scope,
        context: MemoryAccessContext, id: String? = nil, tags: [String] = [], ttlDays: Int? = nil,
        source: MemoryBlockMetadata.Source = .observed, sourceRef: String? = nil, confidence: Double = 0.5,
        extraFields: [MemoryNoteField] = []
    ) async throws -> MemoryNoteRecord? {
        try await writeNote(
            text, kind: kind, scope: scope, context: context, id: id, tags: tags, ttlDays: ttlDays,
            pin: false, source: source, sourceRef: sourceRef, confidence: confidence,
            extraFields: extraFields, approve: false)
    }

    /// Both agent writes and background extraction use this gate. A match never changes
    /// an existing note's approval, provenance, or undo history.
    public func learnNote(
        _ text: String, kind: MemoryBlockMetadata.Kind, scope: MemoryBlockMetadata.Scope,
        context: MemoryAccessContext, sourceRef: String? = nil
    ) async throws -> (record: MemoryNoteRecord, inserted: Bool)? {
        guard let local = context.writeOwner, !DistilledMemoryChange.optedOut(text) else { return nil }
        if case .space(let id) = scope, id != context.spaceID { throw MemoryNoteError.notVisible(id) }
        let preferences = MemoryLearningPreferences.load()
        let category = MemoryCategory(kind: kind)
        guard preferences.learnFromChats, preferences.enabledCategories.contains(category),
            !DistilledMemoryChange.containsPrivateNumber(text)
        else { return nil }
        let share: Bool
        if case .space = scope, let uuid = context.spaceID.flatMap(UUID.init(uuidString:)) {
            share = preferences.defaultOwner(for: category, spaceID: uuid) == .shared
        } else {
            share = false
        }
        let owner: MemoryOwner = share ? .shared : local
        let destination = share ? MemoryAccessContext(isPrivateSpace: false) : context
        let destinationScope: MemoryBlockMetadata.Scope = share ? .global : scope
        let body = Self.cleanNoteText(text)
        guard !body.isEmpty else { throw MemoryNoteError.refusedContent }
        let key = MemoryExtractor.key(body)
        if let id = try await indexValue({ try await $0.matchingNote(key: key, owners: context.visibleOwners) }),
            let existing = try await readNote(blockID: id, context: context), MemoryExtractor.key(existing.body) == key
        {
            return (existing, false)
        }
        try Task.checkCancellation()
        let id = "learned-" + Self.sha256Hex(Data((owner.rawValue + "/" + key).utf8))
        let approve = MemoryWriteGate().approves(
            isRule: kind == .rule, flagged: DistilledMemoryChange.requiresReview(text))
        let record = try await writeNote(
            body, kind: kind, scope: destinationScope, context: destination, id: id, tags: [], ttlDays: nil, pin: false,
            source: .observed, sourceRef: sourceRef, confidence: approve ? 1 : 0.5, extraFields: [], approve: approve,
            learned: true)
        return record.map { ($0, true) }
    }

    // MARK: - Reading

    public func readNote(blockID: String, context: MemoryAccessContext) async throws -> MemoryNoteRecord? {
        guard !context.blocked, let file = try await locateNote(blockID: blockID, context: context) else {
            return nil
        }
        let usage = try await searchIndex?.usage(id: blockID, owner: file.path.owner)
        return MemoryNoteRecord(
            file: file, approved: try isApproved(file), hitCount: usage?.hits, lastUsedAt: usage?.lastUsedAt)
    }
    /// Reads a v2 note by path only when visible, unmuted, unexpired, valid, and approved.
    public func readApprovedNote(at relativePath: String, context: MemoryAccessContext) async throws -> MemoryNoteFile?
    {
        guard !context.blocked, let notePath = MemoryNotePath(relativePath: relativePath),
            context.visibleOwners.contains(notePath.owner), let file = try loadNoteFile(notePath.relativePath),
            try await isDeliverableApproved(file)
        else { return nil }
        return file
    }
    /// Reads a v2 note by block ID only when visible, unmuted, unexpired, valid, and approved.
    public func readApprovedNote(blockID: String, context: MemoryAccessContext) async throws -> MemoryNoteFile? {
        guard !context.blocked, let file = try await locateNote(blockID: blockID, context: context),
            try await isDeliverableApproved(file)
        else { return nil }
        return file
    }
    private func isDeliverableApproved(_ file: MemoryNoteFile) async throws -> Bool {
        let metadata = file.metadata
        guard file.invalidReason == nil, metadata.status == .current, !metadata.muted, try isApproved(file) else {
            return false
        }
        let used =
            metadata.agesWithUse
            ? try await searchIndex?.usage(id: metadata.id, owner: file.path.owner)?.lastUsedAt : nil
        let now = nowProvider()
        guard !metadata.isExpired(at: now, lastUsedAt: used) else { return false }
        try await searchIndex?.recordDelivery(ids: [metadata.id], at: now)
        return true
    }
    /// Whether forgetting `blockID` fits within the bounded undo journal (false for oversized notes).
    public func isForgetUndoable(blockID: String, context: MemoryAccessContext) async throws -> Bool {
        guard !context.blocked, let file = try await locateNote(blockID: blockID, context: context) else {
            return false
        }
        return try journal.fits(removal(of: file, label: "Forget"))
    }
    /// Visible notes whose current content is not approved: proposals, imported rules, and external edits.
    public func pendingApprovals(context: MemoryAccessContext) async throws -> [MemoryNoteRecord] {
        guard !context.blocked else { return [] }
        var records: [MemoryNoteRecord] = []
        for row in try await indexValue({ try await $0.blockRows(owners: context.visibleOwners, approved: false) }) {
            guard let file = try loadNoteFile(row.file), file.metadata.id == row.id, try !isApproved(file) else {
                continue
            }
            records.append(MemoryNoteRecord(file: file, approved: false))
        }
        return records
    }
    /// Recent undoable transactions, newest last, for the bounded undo window.
    public func recentTransactions(context: MemoryAccessContext) throws -> [MemoryJournalTransaction] {
        let owners = context.visibleOwners
        guard !owners.isEmpty else { return [] }
        return try journal.transactions().filter { transaction in
            transaction.entries.allSatisfy { entry in
                guard let path = MemoryNotePath(relativePath: entry.relativePath) else { return false }
                return owners.contains(path.owner)
            }
        }
    }

    // MARK: - Per-block actions

    /// Approves a note's exact current content. Throws `digestMismatch` if it changed since it was shown.
    @discardableResult
    public func approveNote(blockID: String, expectedDigest: String, context: MemoryAccessContext) async throws
        -> MemoryNoteRecord
    {
        var file = try await verifiedNote(
            blockID: blockID, expectedDigest: expectedDigest, context: context, reject: { $0.invalidReason })
        if file.metadata.status == .pendingReview {
            if let replaced = file.metadata.replacesID {
                return try await approveReplacement(file, replacing: replaced)
            }
            var metadata = file.metadata
            metadata.status = .current
            file = file.revised(metadata)
            try io.writeData(file.data, to: rootDirectory.appendingPathComponent(file.path.relativePath))
        }
        try withLedger {
            try $0.approve(owner: file.path.owner, id: file.metadata.id, digest: file.approvalDigest, at: nowProvider())
        }
        try await indexNotePaths([file.path.relativePath])
        return MemoryNoteRecord(file: file, approved: true)
    }
    /// Rejects a pending proposal matching `expectedDigest`. Refuses already-approved notes.
    @discardableResult
    public func rejectProposal(blockID: String, expectedDigest: String, context: MemoryAccessContext) async throws
        -> MemoryTransactionID?
    {
        let file = try await verifiedNote(
            blockID: blockID, expectedDigest: expectedDigest, context: context,
            reject: { try isApproved($0) ? "note is already approved" : nil })
        return try await remove(file, label: "Reject", allowUnjournaledOversize: true)
    }
    private func verifiedNote(
        blockID: String, expectedDigest: String, context: MemoryAccessContext,
        reject: (MemoryNoteFile) throws -> String?
    ) async throws -> MemoryNoteFile {
        guard !context.blocked else { throw MemoryNoteError.privateSpace }
        guard let file = try await locateNote(blockID: blockID, context: context) else {
            throw MemoryNoteError.blockNotFound(blockID)
        }
        if let reason = try reject(file) { throw MemoryNoteError.invalidNote(reason) }
        guard file.approvalDigest == expectedDigest else {
            throw MemoryNoteError.digestMismatch(expected: expectedDigest, actual: file.approvalDigest)
        }
        return file
    }
    /// Removes a note in one journaled transaction; returns `(false, nil)` in a Private Space or when missing.
    @discardableResult
    public func forgetNote(
        blockID: String, context: MemoryAccessContext, allowUnjournaledOversize: Bool = true
    ) async throws -> (forgotten: Bool, transactionID: MemoryTransactionID?) {
        guard !context.blocked, let file = try await locateNote(blockID: blockID, context: context) else {
            return (false, nil)
        }
        return (true, try await remove(file, label: "Forget", allowUnjournaledOversize: allowUnjournaledOversize))
    }
    /// Removes a note in one journaled transaction, throwing `blockNotFound` if missing (`nil` in Private Space).
    @discardableResult
    public func forget(blockID: String, context: MemoryAccessContext) async throws -> MemoryTransactionID? {
        guard !context.blocked else { return nil }
        let result = try await forgetNote(blockID: blockID, context: context)
        guard result.forgotten else { throw MemoryNoteError.blockNotFound(blockID) }
        return result.transactionID
    }
    /// Reverts a journaled transaction. Paths edited since are left alone and reported as `undoConflict`.
    @discardableResult
    public func undo(transactionID: MemoryTransactionID, context: MemoryAccessContext) async throws -> [String] {
        guard !context.blocked else { throw MemoryNoteError.privateSpace }
        guard let transaction = try journal.transactions().first(where: { $0.id == transactionID }) else {
            throw MemoryNoteError.transactionNotFound(transactionID.rawValue)
        }
        var restored: [String] = []
        for entry in transaction.entries {
            guard let path = MemoryNotePath(relativePath: entry.relativePath),
                context.visibleOwners.contains(path.owner)
            else { throw MemoryNoteError.notVisible(entry.relativePath) }
            let current = try loadNoteFile(entry.relativePath).map { Self.sha256Hex($0.data) }
            guard current == nil || current == entry.beforeDigest else {
                throw MemoryNoteError.undoConflict(entry.relativePath)
            }
            restored.append(MemoryNoteFile(path: path, data: Data(entry.before.utf8)).metadata.id)
        }
        for entry in transaction.entries {
            if !io.fileExists(at: rootDirectory.appendingPathComponent(entry.relativePath)) {
                try io.writeData(Data(entry.before.utf8), to: rootDirectory.appendingPathComponent(entry.relativePath))
            }
        }
        try journal.remove(transactionID)
        try await indexNotePaths(transaction.entries.map(\.relativePath))
        return restored
    }
    /// Drops the cached approval ledger and external notes; both reload lazily.
    public func relieveMemoryPressure() { (approvalLedger, externalIndex, briefingCache) = (nil, nil, nil) }

    // MARK: - Index reconciliation

    /// Brings the index up to date with v2 notes on disk, skipping files with matching stamps without reading.
    @discardableResult
    public func refreshIndex(context: MemoryAccessContext, batchSize: Int = 64) async throws -> MemoryIndexSyncReport {
        guard !context.blocked else { return MemoryIndexSyncReport() }
        let paths = try MemoryNotePath.roots.flatMap { root in
            try io.listFiles(under: rootDirectory.appendingPathComponent(root, isDirectory: true))
                .map(relativePath(for:)).filter {
                    MemoryNotePath(relativePath: $0) != nil || $0.hasSuffix("/pack.yaml")
                }
        }
        return try await reconcile(paths: paths, removeMissing: true, batchSize: batchSize)
    }
    /// Re-checks specific notes (for example ones the router skipped because their file changed).
    @discardableResult
    public func reconcile(relativePaths: [String], context: MemoryAccessContext) async throws -> MemoryIndexSyncReport {
        guard !context.blocked else { return MemoryIndexSyncReport() }
        return try await reconcile(paths: relativePaths, removeMissing: false, batchSize: 64)
    }

    private func reconcile(paths: [String], removeMissing: Bool, batchSize: Int) async throws -> MemoryIndexSyncReport {
        defer { invalidateBriefing() }
        var report = MemoryIndexSyncReport()
        let known = try await indexValue { try await $0.fileStamps(isPrivateSpace: false) }
        let limit = max(1, batchSize)
        var pending: [NoteIndexChange] = []
        pending.reserveCapacity(limit)

        // Remove missing paths before indexing new or changed files so renaming a note keeps its ID conflict-free.
        if removeMissing {
            let onDisk = Set(paths)
            for path in known.keys.sorted() where !onDisk.contains(path) {
                report.removed += 1
                pending.append(.remove(path: path))
            }
        }
        var missingPaths: [String] = []
        var packEntries: [(path: String, stamp: MemoryFileStamp)] = []
        var noteEntries: [(path: String, stamp: MemoryFileStamp)] = []
        for path in paths {
            guard let stamp = MemoryFileStamp.of(path: rootDirectory.appendingPathComponent(path).path) else {
                missingPaths.append(path)
                continue
            }
            if path.hasSuffix("pack.yaml") {
                packEntries.append((path, stamp))
            } else {
                noteEntries.append((path, stamp))
            }
        }
        for path in missingPaths.sorted() {
            try Task.checkCancellation()
            report.scanned += 1
            if known[path] != nil {
                report.removed += 1
                pending.append(.remove(path: path))
            }
        }
        for start in stride(from: 0, to: pending.count, by: limit) {
            let batch = Array(pending[start..<min(start + limit, pending.count)])
            report.conflicts += try await indexValue { try await $0.applyNoteChanges(batch, isPrivateSpace: false) }
        }
        pending.removeAll(keepingCapacity: true)
        var changedPacks = Set<String>()
        for (path, stamp) in packEntries + noteEntries {
            try Task.checkCancellation()
            report.scanned += 1
            let packDir = path.hasSuffix("/pack.yaml") ? String(path.dropLast("/pack.yaml".count)) : nil
            let notePack = MemoryNotePath(relativePath: path).flatMap { notePath -> String? in
                if case .pack = notePath.area { return notePath.relativePath.components(separatedBy: "/notes/").first }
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
            } else if let packDir {
                changedPacks.insert(packDir)
                pending.append(.upsert(path: path, stamp: stamp, digest: digest, note: nil))
            } else {
                let (change, indexed) = try indexChange(path: path, data: data, stamp: stamp)
                if let indexed {
                    report.reindexed += 1
                    if !indexed.approved { report.unapproved += 1 }
                } else {
                    report.invalid.append(path)
                }
                pending.append(change)
            }
            if pending.count >= limit {
                let batch = pending
                pending.removeAll(keepingCapacity: true)
                report.conflicts += try await indexValue { try await $0.applyNoteChanges(batch, isPrivateSpace: false) }
            }
        }
        if !pending.isEmpty {
            let batch = pending
            report.conflicts += try await indexValue { try await $0.applyNoteChanges(batch, isPrivateSpace: false) }
        }
        return report
    }

    // MARK: - Write gate

    // swiftlint:disable:next function_parameter_count
    func writeNote(
        _ text: String, kind: MemoryBlockMetadata.Kind, scope: MemoryBlockMetadata.Scope,
        context: MemoryAccessContext, id: String?, tags: [String], ttlDays: Int?, pin: Bool,
        source: MemoryBlockMetadata.Source, sourceRef: String?, confidence: Double = 1,
        extraFields: [MemoryNoteField], approve: Bool, learned: Bool = false
    ) async throws -> MemoryNoteRecord? {
        guard let owner = context.writeOwner else { return nil }
        guard searchIndex != nil else { throw MemoryNoteError.indexUnavailable }
        if case .space(let spaceID) = scope, spaceID != context.spaceID { throw MemoryNoteError.notVisible(spaceID) }
        let body = Self.cleanNoteText(text)
        guard !body.isEmpty else { throw MemoryNoteError.refusedContent }
        let blockID = id ?? Self.generateNoteID(for: body)
        guard MemoryNoteFile.isValidBlockID(blockID),
            let area = noteArea(scope: scope, kind: kind, owner: owner, date: nowProvider()),
            let path = MemoryNotePath.make(owner: owner, area: area, fileStem: blockID)
        else { throw MemoryNoteError.invalidNote("no valid vault path for \(blockID)") }
        let existingFile = try await indexValue { try await $0.blockFile(id: blockID, owners: nil) }
        if try (existingFile != nil && existingFile != path.relativePath) || loadNoteFile(path.relativePath) != nil {
            throw MemoryNoteError.invalidNote("a note with ID \(blockID) already exists")
        }
        let now = nowProvider()
        let metadata = MemoryBlockMetadata(
            id: blockID, kind: kind, scope: scope, confidence: confidence, source: source,
            sourceRef: sourceRef.map(Self.redactedSource), pin: pin, ttlDays: ttlDays, tags: tags,
            updatedAt: now, muted: false, status: approve ? .current : .pendingReview, firstSeenAt: learned ? now : nil)
        let data = MemoryNoteFile.render(metadata: metadata, owner: owner, body: body, extraFields: extraFields)
        if learned {
            let expectedRevision = revision
            let size = try await indexValue { try await $0.indexedBytes() }
            guard revision == expectedRevision, size <= Self.automaticByteLimit - Int64(data.count) else { return nil }
        }
        let file = MemoryNoteFile(path: path, data: data)
        if approve {
            // Ledger first: a crash before the file write leaves the old text unapproved, never the reverse.
            try withLedger { try $0.approve(owner: owner, id: blockID, digest: file.approvalDigest, at: now) }
        }
        try await writeIndexed(path, data)
        return MemoryNoteRecord(file: file, approved: try isApproved(file))
    }

    /// Secret scrubbing then refusal/meta-chatter stripping, applied to every v2 write.
    static func cleanNoteText(_ text: String) -> String {
        MemoryRiskScanner.stripRefusals(MemoryRiskScanner.scrubSecrets(text).scrubbed)
            .text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func generateNoteID(for body: String) -> String {
        let words = body.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(5).joined(separator: "-")
        let suffix = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(6)
        let stem =
            MemoryNotePath.slug(words).map { String($0.prefix(48)).replacingOccurrences(of: ".", with: "-") } ?? "note"
        let id = "\(stem)-\(suffix)"
        return MemoryNoteFile.isValidBlockID(id) ? id : "note-\(suffix)"
    }
    func noteArea(
        scope: MemoryBlockMetadata.Scope, kind: MemoryBlockMetadata.Kind, owner: MemoryOwner, date: Date
    ) -> MemoryNotePath.Area? {
        if kind == .rule { return .rules }
        if kind == .episode {
            let parts = Self.utcCalendar.dateComponents([.year, .month], from: date)
            return .episodic(month: String(format: "%04d-%02d", parts.year ?? 1970, parts.month ?? 1))
        }
        return switch scope {
        case .global: owner == .shared ? .global : .space
        case .space: owner == .shared ? nil : .space
        case .site(let origin, let host):
            (host ?? origin.flatMap { URL(string: $0)?.host }).flatMap(MemoryNotePath.slug).map { .site(domain: $0) }
        case .project(let slug, _): MemoryNotePath.slug(slug).map { .project(slug: $0) }
        case .routine(let id): MemoryNotePath.isSafeSegment(id) ? .routine(id: id) : nil
        case .pack(let id): MemoryNotePath.slug(id).map { .pack(id: $0) }
        }
    }

    // MARK: - Journaled writes

    var journal: MemoryChangeJournal { MemoryChangeJournal(rootDirectory: rootDirectory) }
    /// The journal entry that lets `undo` bring `file` back, with its secrets scrubbed.
    private func removal(of file: MemoryNoteFile, label: String) -> MemoryJournalTransaction {
        let before = MemoryRiskScanner.scrubSecrets(String(decoding: file.data, as: UTF8.self)).scrubbed
        return MemoryJournalTransaction(
            id: MemoryTransactionID(rawValue: UUID().uuidString.lowercased()), label: "\(label) \(file.title)",
            createdAt: nowProvider(),
            entries: [
                .init(
                    relativePath: file.path.relativePath, before: before,
                    beforeDigest: Self.sha256Hex(Data(before.utf8)))
            ])
    }
    /// Records `file` in the journal, then removes it and re-indexes.
    private func remove(
        _ file: MemoryNoteFile, label: String, allowUnjournaledOversize: Bool
    ) async throws -> MemoryTransactionID? {
        let transaction = removal(of: file, label: label)
        let isRecorded = try journal.fits(transaction) || !allowUnjournaledOversize
        if isRecorded { try journal.append(transaction) }
        try io.removeItem(at: rootDirectory.appendingPathComponent(file.path.relativePath))
        try await indexNotePaths([file.path.relativePath])
        return isRecorded ? transaction.id : nil
    }

    // MARK: - Helpers

    /// Finds a visible note by ID through the index and confirms the file still holds it; stale rows reconcile.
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
        return io.fileExists(at: url) ? MemoryNoteFile(path: path, data: try io.readData(at: url)) : nil
    }
    func isApproved(_ file: MemoryNoteFile) throws -> Bool { try withLedger { $0.isApproved(file) } }
    func withLedger<T>(_ body: (inout MemoryApprovalLedger) throws -> T) throws -> T {
        var ledger = approvalLedger ?? MemoryApprovalLedger(rootDirectory: rootDirectory)
        try ledger.refreshIfChanged()
        defer { approvalLedger = ledger }
        return try body(&ledger)
    }
    private func writeIndexed(_ path: MemoryNotePath, _ data: Data) async throws {
        try io.writeData(data, to: rootDirectory.appendingPathComponent(path.relativePath))
        try await indexNotePaths([path.relativePath])
    }
    /// Re-indexes specific paths from disk, removing missing rows before applying upserts.
    func indexNotePaths(_ paths: [String]) async throws {
        guard searchIndex != nil else { return }
        invalidateBriefing()
        var removals: [NoteIndexChange] = []
        var upserts: [NoteIndexChange] = []
        for path in Set(paths).sorted() {
            let url = rootDirectory.appendingPathComponent(path)
            guard let stamp = MemoryFileStamp.of(path: url.path) else {
                removals.append(.remove(path: path))
                continue
            }
            upserts.append(try indexChange(path: path, data: try io.readData(at: url), stamp: stamp).change)
        }
        let changes = removals + upserts
        try await indexValue { [changes] in try await $0.applyNoteChanges(changes, isPrivateSpace: false) }
        onNotesChanged()
    }
    private func indexChange(path: String, data: Data, stamp: MemoryFileStamp) throws -> (
        change: NoteIndexChange, note: IndexedNote?
    ) {
        let digest = Self.sha256Hex(data)
        guard let notePath = MemoryNotePath(relativePath: path) else {
            return (.upsert(path: path, stamp: stamp, digest: digest, note: nil), nil)
        }
        let file = MemoryNoteFile(
            path: notePath, data: data,
            fallbackDate: Date(timeIntervalSince1970: Double(stamp.modifiedNanoseconds) / 1e9))
        guard file.invalidReason == nil else {
            return (.upsert(path: path, stamp: stamp, digest: digest, note: nil), nil)
        }
        let note = try indexedNote(file)
        return (.upsert(path: path, stamp: stamp, digest: digest, note: note), note)
    }

    private func indexedNote(_ file: MemoryNoteFile) throws -> IndexedNote {
        let metadata = file.metadata
        var routes = [MemoryRouteKey(kind: "content", key: MemoryExtractor.key(file.body))]
        if let key = metadata.semanticKey { routes.append(.init(kind: "semantic", key: key)) }
        switch metadata.scope {
        case .site(let origin, let host):
            if let origin { routes.append(.init(kind: "origin", key: origin)) }
            if let host { routes.append(.init(kind: "host", key: host)) }
        case .project(let slug, let path):
            routes.append(.init(kind: "project", key: slug.lowercased()))
            if let path {
                routes.append(.init(kind: "projectPath", key: URL(fileURLWithPath: path).standardizedFileURL.path))
            }
        case .routine(let id): routes.append(.init(kind: "routine", key: id))
        case .pack(let id): routes += try packRoutes(file.path, packID: id)
        case .global, .space:
            if [.rule, .preference, .convention].contains(metadata.kind) {
                routes.append(.init(kind: "space", key: "*"))
            }
        }
        routes += file.aliasHosts.map { MemoryRouteKey(kind: "alias", key: $0) }
        if metadata.pin { routes.append(.init(kind: "pin", key: "*")) }
        let excerpt = file.excerpt()
        let encoder = MemoryJSONLFile.makeEncoder(withoutEscapingSlashes: false)
        return IndexedNote(
            id: metadata.id, owner: file.path.owner, kind: metadata.kind,
            scopeJSON: MemoryNoteFile.scopeJSON(metadata.scope), scopeLabel: metadata.scope.label,
            title: file.title, metadataJSON: String(decoding: try encoder.encode(metadata), as: UTF8.self),
            excerpt: excerpt, tokenCost: MemoryRouter.estimatedTokens(excerpt), pin: metadata.pin,
            muted: metadata.muted, approved: try isApproved(file), updatedAt: metadata.updatedAt,
            expiresAt: metadata.fixedExpiry, hitCount: metadata.hitCount, routes: routes,
            status: metadata.status, agesWithUse: metadata.agesWithUse)
    }

    /// Match keys declared by `packs/<id>/pack.yaml`. Packs never execute code, widen Space access, or approve.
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
        let specs: [(String, String, (String) -> String?)] = [
            ("origins", "origin", MemoryAccessContext.normalizedOrigin),
            ("hosts", "host", MemoryAccessContext.normalizedHost),
            ("projects", "project", { $0.lowercased() }),
            ("routines", "routine", { $0 }),
        ]
        return specs.flatMap { field, kind, normalize in
            MemoryNoteFile.list(fields[field]).compactMap(normalize).map { MemoryRouteKey(kind: kind, key: $0) }
        }
    }
    /// Runs an index operation; rebuilds a corrupt index from disk once before retrying.
    @discardableResult
    func indexValue<T: Sendable>(_ operation: @escaping @Sendable (MemorySearchIndex) async throws -> T) async throws
        -> T
    {
        do {
            return try await orderedIndexValue(operation)
        } catch let error as MemorySearchIndexError where error.isCorruption && !isRebuildingIndex {
            isRebuildingIndex = true
            defer { isRebuildingIndex = false }
            try await orderedIndexValue { await $0.discard() }
            try await refreshIndex(context: MemoryAccessContext(isPrivateSpace: false))
            return try await orderedIndexValue(operation)
        }
    }
    /// Serializes index operations in vault write order across actor suspensions.
    private func orderedIndexValue<T: Sendable>(
        _ operation: @escaping @Sendable (MemorySearchIndex) async throws -> T
    ) async throws -> T {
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
