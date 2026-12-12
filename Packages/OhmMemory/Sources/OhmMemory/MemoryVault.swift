import CryptoKit
import Darwin
import Foundation
import OhmCore

public enum MemoryCategory: Sendable, Equatable, Hashable, Codable {
    case general
    case user
    case site
    case person(slug: String)
    case project(slug: String)
    case org(slug: String)
    case episodic(month: String?)
}

public struct MemoryWriteUndo: Sendable, Equatable, Codable {
    public let blockID: String
    public let relativePath: String

    public init(blockID: String, relativePath: String) {
        self.blockID = blockID
        self.relativePath = relativePath
    }
}

public struct QuarantineProposal: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let taskID: String
    public let sourceURL: URL
    public let host: String?
    public let category: MemoryCategory
    public let content: String
    public let contentSHA256: String
    public let createdAt: Date
    public let expiresAt: Date
    public let riskReport: MemoryRiskReport
    public let relativePath: String

    public var isExpired: Bool { Date() >= expiresAt }

    public func isExpired(at date: Date) -> Bool {
        date >= expiresAt
    }
}

public struct ManifestFileEntry: Sendable, Equatable, Codable {
    public let sha256: String
    public let byteCount: Int
    public let updatedAt: Date

    public init(sha256: String, byteCount: Int, updatedAt: Date) {
        self.sha256 = sha256
        self.byteCount = byteCount
        self.updatedAt = updatedAt
    }
}

public struct MemoryManifest: Sendable, Equatable, Codable {
    public var version: Int
    public var files: [String: ManifestFileEntry]

    public init(version: Int = 1, files: [String: ManifestFileEntry] = [:]) {
        self.version = version
        self.files = files
    }
}

public struct MemorySearchHit: Sendable, Equatable, Codable {
    public let relativePath: String
    public let section: String
    public let blockID: String
    public let snippet: String
    public let rank: Double

    public init(relativePath: String, section: String, blockID: String, snippet: String, rank: Double) {
        self.relativePath = relativePath
        self.section = section
        self.blockID = blockID
        self.snippet = snippet
        self.rank = rank
    }
}

public enum MemoryVaultError: Error, Sendable, Equatable {
    case missingHostForSiteCategory
    case invalidSlug(String)
    case invalidRelativePath(String)
    case proposalNotFound(taskID: String, proposalID: String)
    case proposalExpired(taskID: String, proposalID: String)
    case hashMismatch(expected: String, actual: String)
    case corruptProposalFile(String)
}

/// Abstracted I/O backend so tests can inject a storage spy verifying zero I/O in Private Space.
public protocol MemoryVaultIO: Sendable {
    func fileExists(at url: URL) -> Bool
    func createDirectory(at url: URL) throws
    func readData(at url: URL) throws -> Data
    func writeData(_ data: Data, to url: URL) throws
    func removeItem(at url: URL) throws
    func listFiles(under root: URL) throws -> [URL]
}

public struct DiskMemoryVaultIO: MemoryVaultIO {
    public let rootDirectory: URL?

    public init(rootDirectory: URL? = nil) {
        self.rootDirectory = rootDirectory?.standardizedFileURL
    }

    public func fileExists(at url: URL) -> Bool {
        guard (try? validateNoSymlinks(at: url)) != nil else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func createDirectory(at url: URL) throws {
        try validateNoSymlinks(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func readData(at url: URL) throws -> Data {
        try validateNoSymlinks(at: url)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ELOOP || errno == ENOENT {
                throw MemoryVaultError.invalidRelativePath(url.path)
            }
            throw CocoaError(.fileReadUnknown)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return try handle.readToEnd() ?? Data()
    }

    public func writeData(_ data: Data, to url: URL) throws {
        try validateNoSymlinks(at: url)
        let parent = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var st = stat()
        if lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            throw MemoryVaultError.invalidRelativePath(url.path)
        }
        try data.write(to: url, options: [.atomic])
    }

    public func removeItem(at url: URL) throws {
        try validateNoSymlinks(at: url)
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw MemoryVaultError.invalidRelativePath(url.path)
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    public func listFiles(under root: URL) throws -> [URL] {
        try validateNoSymlinks(at: root)
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            var st = stat()
            if lstat(fileURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                enumerator.skipDescendants()
                continue
            }
            if values?.isRegularFile == true {
                results.append(fileURL)
            }
        }
        return results
    }

    private func validateNoSymlinks(at url: URL) throws {
        if url.path.contains("\0") {
            throw MemoryVaultError.invalidRelativePath(url.path)
        }
        if let rootDirectory {
            try MemoryVault.assertNoSymlinks(under: rootDirectory, to: url)
        } else {
            var st = stat()
            if lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                throw MemoryVaultError.invalidRelativePath(url.path)
            }
        }
    }
}

/// Sovereign Markdown Memory Vault with `^block-id` lossless editing, site-scoped sections,
/// 14-day quarantined web proposals, SHA-256 content manifest, and a Private Space zero-I/O wall.
public actor MemoryVault {
    public let rootDirectory: URL
    let io: any MemoryVaultIO
    let searchIndex: MemorySearchIndex?
    let nowProvider: @Sendable () -> Date
    private var quarantineGates: [String: MemoryQuarantineGate] = [:]
    var indexTail: Task<Void, any Error>?
    /// Approval ledger, loaded on first v2 use and dropped by `relieveMemoryPressure()`.
    var approvalLedger: MemoryApprovalLedger?
    private(set) var journalMaxBytes = MemoryChangeJournal.defaultMaxBytes
    private(set) var journalMaxTransactions = MemoryChangeJournal.defaultMaxTransactions

    public static let quarantineRetentionSeconds: TimeInterval = 14 * 24 * 60 * 60

    public static var defaultRootDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Ohm", isDirectory: true)
            .appendingPathComponent("memory", isDirectory: true)
    }

    public init(
        rootDirectory: URL = MemoryVault.defaultRootDirectory,
        io: any MemoryVaultIO = DiskMemoryVaultIO(),
        searchIndex: MemorySearchIndex? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        let stdRoot = rootDirectory.standardizedFileURL
        self.rootDirectory = stdRoot
        if let diskIO = io as? DiskMemoryVaultIO, diskIO.rootDirectory == nil {
            self.io = DiskMemoryVaultIO(rootDirectory: stdRoot)
        } else {
            self.io = io
        }
        self.searchIndex = searchIndex
        self.nowProvider = nowProvider
    }

    /// Caps the undo journal (default 256 KiB and 128 transactions); older transactions rotate out whole.
    public func setJournalLimits(maxBytes: Int, maxTransactions: Int) {
        journalMaxBytes = max(4 * 1024, maxBytes)
        journalMaxTransactions = max(1, maxTransactions)
    }

    // MARK: - Direct User Teaching

    /// Writes a user-supplied fact straight to accepted Markdown memory, scrubbing secrets first.
    /// Returns `nil` immediately with zero I/O when `isPrivateSpace == true`.
    @discardableResult
    public func rememberDirect(
        text: String,
        category: MemoryCategory = .general,
        host: String? = nil,
        isPrivateSpace: Bool
    ) async throws -> MemoryWriteUndo? {
        var gate = MemoryQuarantineGate()
        gate.propose(isPrivate: isPrivateSpace, webDerived: false, riskChip: false)
        gate.indexIfPublished()
        guard !isPrivateSpace, gate.publishedReadable else { return nil }

        return try await writeVerifiedCard(
            text: text,
            category: category,
            host: host,
            shouldIndex: gate.indexedInFTS
        )
    }

    /// Patches a single `^block-id` card in place while preserving frontmatter and all unrelated bytes.
    public func editBlock(
        blockID: String,
        in relativePath: String,
        newText: String,
        isPrivateSpace: Bool
    ) async throws -> Bool {
        guard !isPrivateSpace else { return false }
        let safePath = try validateMainRelativePath(relativePath)
        let fileURL = rootDirectory.appendingPathComponent(safePath)
        try Self.assertNoSymlinks(under: rootDirectory, to: fileURL)
        guard io.fileExists(at: fileURL) else { return false }

        let (scrubbed, _) = MemoryRiskScanner.scrubSecrets(newText)
        let data = try io.readData(at: fileURL)
        let patched = try MemoryBlockParser.patchBlock(in: data, id: blockID, newContent: normalizeCardText(scrubbed))
        try io.writeData(patched, to: fileURL)
        try updateManifest(for: safePath, data: patched)
        try await reindex(safePath, patched)
        return true
    }

    /// Removes a single `^block-id` card without touching surrounding frontmatter or whitespace.
    public func forgetBlock(
        blockID: String,
        in relativePath: String,
        isPrivateSpace: Bool
    ) async throws -> Bool {
        guard !isPrivateSpace else { return false }
        let safePath = try validateMainRelativePath(relativePath)
        let fileURL = rootDirectory.appendingPathComponent(safePath)
        try Self.assertNoSymlinks(under: rootDirectory, to: fileURL)
        guard io.fileExists(at: fileURL) else { return false }

        let data = try io.readData(at: fileURL)
        let updated = try MemoryBlockParser.removeBlock(in: data, id: blockID)
        try io.writeData(updated, to: fileURL)
        try updateManifest(for: safePath, data: updated)
        try await reindex(safePath, updated)
        return true
    }

    public func undo(_ undoHandle: MemoryWriteUndo, isPrivateSpace: Bool) async throws -> Bool {
        try await forgetBlock(blockID: undoHandle.blockID, in: undoHandle.relativePath, isPrivateSpace: isPrivateSpace)
    }

    // MARK: - Quarantine Workflow

    /// Writes web-derived memory ONLY to `quarantine/<task-id>/<proposal-id>.md`.
    /// Never indexed or searchable until explicitly accepted by exact SHA-256 content hash.
    public func proposeFromWeb(
        text: String,
        sourceURL: URL,
        taskID: String,
        host: String? = nil,
        category: MemoryCategory = .site,
        isPrivateSpace: Bool
    ) throws -> QuarantineProposal? {
        var gate = MemoryQuarantineGate()
        if isPrivateSpace {
            gate.propose(isPrivate: true, webDerived: true, riskChip: false)
            return nil
        }

        let safeTaskID = sanitizeComponent(taskID)
        guard !safeTaskID.isEmpty else {
            throw MemoryVaultError.invalidRelativePath(taskID)
        }
        let sourceURL = Self.redactedSourceURL(sourceURL)
        let proposalID = UUID().uuidString.lowercased()
        let rawReport = MemoryRiskScanner.scan(text)
        gate.propose(isPrivate: false, webDerived: true, riskChip: !rawReport.chips.isEmpty)
        let report = MemoryRiskReport(
            chips: rawReport.chips,
            scrubbedText: rawReport.scrubbedText,
            bulkKeepAllowed: gate.bulkKeepAllowed,
            reasons: rawReport.reasons,
            scrubbedSecretKinds: rawReport.scrubbedSecretKinds
        )
        let normalizedContent = normalizeCardText(report.scrubbedText)
        let createdAt = nowProvider()
        let expiresAt = createdAt.addingTimeInterval(Self.quarantineRetentionSeconds)
        let effectiveHost = normalizeHost(host ?? sourceURL.host)
        let contentHash = try Self.proposalApprovalDigest(
            id: proposalID,
            taskID: safeTaskID,
            sourceURL: sourceURL,
            host: effectiveHost,
            category: category,
            expiresAt: expiresAt,
            content: normalizedContent
        )
        let relativePath = "quarantine/\(safeTaskID)/\(proposalID).md"

        let proposal = QuarantineProposal(
            id: proposalID,
            taskID: safeTaskID,
            sourceURL: sourceURL,
            host: effectiveHost,
            category: category,
            content: normalizedContent,
            contentSHA256: contentHash,
            createdAt: createdAt,
            expiresAt: expiresAt,
            riskReport: report,
            relativePath: relativePath
        )

        let targetURL = rootDirectory.appendingPathComponent(relativePath)
        try Self.assertNoSymlinks(under: rootDirectory, to: targetURL)
        quarantineGates[gateKey(taskID: safeTaskID, proposalID: proposalID)] = gate
        let fileData = try encodeProposalMarkdown(proposal, gate: gate)
        try io.writeData(fileData, to: targetURL)
        return proposal
    }

    public func quarantineGateState(taskID: String, proposalID: String) -> MemoryQuarantineGate? {
        let key = gateKey(taskID: sanitizeComponent(taskID), proposalID: sanitizeComponent(proposalID))
        return quarantineGates[key]
    }

    public func listQuarantineProposals(
        taskID: String? = nil,
        includeExpired: Bool = false,
        isPrivateSpace: Bool
    ) throws -> [QuarantineProposal] {
        guard !isPrivateSpace else { return [] }
        let quarantineRoot: URL
        if let taskID {
            let safeTask = sanitizeComponent(taskID)
            guard !safeTask.isEmpty else { return [] }
            quarantineRoot = rootDirectory
                .appendingPathComponent("quarantine", isDirectory: true)
                .appendingPathComponent(safeTask, isDirectory: true)
        } else {
            quarantineRoot = rootDirectory.appendingPathComponent("quarantine", isDirectory: true)
        }
        try Self.assertNoSymlinks(under: rootDirectory, to: quarantineRoot)
        let files = try io.listFiles(under: quarantineRoot)
        let now = nowProvider()
        var proposals: [QuarantineProposal] = []
        for url in files where url.pathExtension == "md" {
            try Self.assertNoSymlinks(under: rootDirectory, to: url)
            let data = try io.readData(at: url)
            if let proposal = try? decodeProposalMarkdown(data, relativePath: relativePath(for: url)) {
                if includeExpired || !proposal.isExpired(at: now) {
                    proposals.append(proposal)
                }
            }
        }
        return proposals.sorted { $0.createdAt < $1.createdAt }
    }

    /// Accepts a quarantined proposal ONLY if it is unexpired and matches `expectedSHA256` exactly.
    /// Removes the proposal file and derives a deterministic block ID before FTS indexing so
    /// concurrent acceptance or retries can never publish duplicate cards.
    public func acceptQuarantineProposal(
        taskID: String,
        proposalID: String,
        expectedSHA256: String,
        isPrivateSpace: Bool
    ) async throws -> MemoryWriteUndo? {
        guard !isPrivateSpace else { return nil }
        let safeTask = sanitizeComponent(taskID)
        let safeProposal = sanitizeComponent(proposalID)
        guard !safeTask.isEmpty, !safeProposal.isEmpty else {
            throw MemoryVaultError.proposalNotFound(taskID: safeTask, proposalID: safeProposal)
        }
        let rel = "quarantine/\(safeTask)/\(safeProposal).md"
        let url = rootDirectory.appendingPathComponent(rel)
        try Self.assertNoSymlinks(under: rootDirectory, to: url)
        guard io.fileExists(at: url) else {
            throw MemoryVaultError.proposalNotFound(taskID: safeTask, proposalID: safeProposal)
        }
        let data = try io.readData(at: url)
        let proposal = try decodeProposalMarkdown(data, relativePath: rel)
        let now = nowProvider()
        if proposal.isExpired(at: now) {
            throw MemoryVaultError.proposalExpired(taskID: safeTask, proposalID: safeProposal)
        }
        let actualHash = try Self.proposalApprovalDigest(
            id: proposal.id,
            taskID: proposal.taskID,
            sourceURL: proposal.sourceURL,
            host: proposal.host,
            category: proposal.category,
            expiresAt: proposal.expiresAt,
            content: proposal.content
        )
        guard actualHash == proposal.contentSHA256, actualHash == expectedSHA256 else {
            throw MemoryVaultError.hashMismatch(expected: expectedSHA256, actual: actualHash)
        }

        let key = gateKey(taskID: safeTask, proposalID: safeProposal)
        var gate = quarantineGates[key] ?? reconstructedGate(for: proposal, isPrivateSpace: false)
        gate.acceptExactHash()
        gate.indexIfPublished()
        quarantineGates[key] = gate

        guard gate.publishedReadable else {
            return nil
        }

        let cleanProposalID = proposal.id.lowercased().replacingOccurrences(of: "-", with: "")
        let deterministicBlockID = "mem-prop-\(cleanProposalID.prefix(12))"
        let (undo, updatedData) = try writeVerifiedCardSync(
            text: proposal.content,
            category: proposal.category,
            host: proposal.host,
            fixedBlockID: deterministicBlockID
        )
        try io.removeItem(at: url)

        if gate.indexedInFTS {
            try await reindex(undo.relativePath, updatedData)
        }
        return undo
    }

    public func rejectQuarantineProposal(
        taskID: String,
        proposalID: String,
        isPrivateSpace: Bool
    ) throws {
        guard !isPrivateSpace else { return }
        let safeTask = sanitizeComponent(taskID)
        let safeProposal = sanitizeComponent(proposalID)
        guard !safeTask.isEmpty, !safeProposal.isEmpty else { return }
        let key = gateKey(taskID: safeTask, proposalID: safeProposal)
        var gate = quarantineGates[key] ?? {
            var g = MemoryQuarantineGate()
            g.propose(isPrivate: false, webDerived: true, riskChip: false)
            return g
        }()
        gate.reject()
        quarantineGates[key] = gate
        let url = rootDirectory
            .appendingPathComponent("quarantine", isDirectory: true)
            .appendingPathComponent(safeTask, isDirectory: true)
            .appendingPathComponent("\(safeProposal).md")
        try Self.assertNoSymlinks(under: rootDirectory, to: url)
        try io.removeItem(at: url)
    }

    @discardableResult
    public func purgeExpiredQuarantine(isPrivateSpace: Bool) throws -> Int {
        guard !isPrivateSpace else { return 0 }
        let quarantineRoot = rootDirectory.appendingPathComponent("quarantine", isDirectory: true)
        try Self.assertNoSymlinks(under: rootDirectory, to: quarantineRoot)
        let files = try io.listFiles(under: quarantineRoot)
        let now = nowProvider()
        var removed = 0
        for url in files where url.pathExtension == "md" {
            try Self.assertNoSymlinks(under: rootDirectory, to: url)
            let data = try io.readData(at: url)
            if let proposal = try? decodeProposalMarkdown(data, relativePath: relativePath(for: url)),
               proposal.isExpired(at: now) {
                try io.removeItem(at: url)
                removed += 1
            }
        }
        return removed
    }

    // MARK: - Reading & Searching Verified Memories

    /// Lists accepted Markdown files (never `quarantine/`, `routines/`, or `.index/`).
    public func listFiles(isPrivateSpace: Bool) throws -> [String] {
        guard !isPrivateSpace else { return [] }
        try Self.assertNoSymlinks(under: rootDirectory, to: rootDirectory)
        let urls = try io.listFiles(under: rootDirectory)
        return urls.compactMap { url in
            guard url.pathExtension == "md" else { return nil }
            let rel = relativePath(for: url)
            guard !Self.isExcludedPath(rel) else { return nil }
            return rel
        }.sorted()
    }

    public func readFile(relativePath: String, isPrivateSpace: Bool) throws -> String? {
        guard !isPrivateSpace else { return nil }
        let safePath = try validateMainRelativePath(relativePath)
        let url = rootDirectory.appendingPathComponent(safePath)
        try Self.assertNoSymlinks(under: rootDirectory, to: url)
        guard io.fileExists(at: url) else { return nil }
        let data = try io.readData(at: url)
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads only the `^block-id` cards under `## host: <exact-host>` in `sites/<etld+1>.md`.
    public func readSiteBlocks(host: String, isPrivateSpace: Bool) throws -> [MemoryBlock] {
        guard !isPrivateSpace else { return [] }
        guard let normalizedHost = normalizeHost(host) else { return [] }
        let etld1 = PublicSuffix.etldPlusOne(for: normalizedHost)
        let rel = "sites/\(sanitizeComponent(etld1)).md"
        let url = rootDirectory.appendingPathComponent(rel)
        try Self.assertNoSymlinks(under: rootDirectory, to: url)
        guard io.fileExists(at: url) else { return [] }
        let data = try io.readData(at: url)
        return MemoryBlockParser.parse(data).filter { $0.hostSection == normalizedHost }
    }

    public func readManifest(isPrivateSpace: Bool) throws -> MemoryManifest? {
        guard !isPrivateSpace else { return nil }
        let url = rootDirectory.appendingPathComponent("manifest.sig.json")
        try Self.assertNoSymlinks(under: rootDirectory, to: url)
        guard io.fileExists(at: url) else { return nil }
        let data = try io.readData(at: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MemoryManifest.self, from: data)
    }

    public func search(query: String, limit: Int = 10, isPrivateSpace: Bool) async throws -> [MemorySearchHit] {
        guard !isPrivateSpace else { return [] }
        guard let searchIndex else { return [] }
        return try await searchIndex.search(query: query, limit: limit, isPrivateSpace: false)
    }

    public func rebuildIndex(isPrivateSpace: Bool) async throws {
        guard !isPrivateSpace, searchIndex != nil else { return }
        let files = try listFiles(isPrivateSpace: false)
        var documents: [(relativePath: String, blocks: [MemoryBlock])] = []
        for rel in files {
            let url = rootDirectory.appendingPathComponent(rel)
            let data = try io.readData(at: url)
            documents.append((rel, MemoryBlockParser.parse(data)))
        }
        try await serializedIndex { [documents] in try await $0.rebuild(documents: documents, isPrivateSpace: false) }
    }

    public func eraseAllIndex(isPrivateSpace: Bool) async throws {
        guard !isPrivateSpace else { return }
        try await serializedIndex { try await $0.eraseAll(isPrivateSpace: false) }
    }

    // MARK: - Internal Helpers

    private func writeVerifiedCard(
        text: String,
        category: MemoryCategory,
        host: String?,
        shouldIndex: Bool,
        fixedBlockID: String? = nil
    ) async throws -> MemoryWriteUndo {
        let (undo, updatedData) = try writeVerifiedCardSync(
            text: text,
            category: category,
            host: host,
            fixedBlockID: fixedBlockID
        )
        if shouldIndex {
            try await reindex(undo.relativePath, updatedData)
        }
        return undo
    }

    private func reindex(_ relativePath: String, _ data: Data) async throws {
        let blocks = MemoryBlockParser.parse(data)
        try await serializedIndex { try await $0.indexDocument(relativePath: relativePath, blocks: blocks, isPrivateSpace: false) }
    }

    /// Applies index updates in file-write order. Each write suspends at `await`, and actor queues run by
    /// priority, so without this chain an older snapshot could land after a newer one and leave FTS stale.
    private func serializedIndex(_ operation: @escaping @Sendable (MemorySearchIndex) async throws -> Void) async throws {
        guard let searchIndex else { return }
        let previous = indexTail
        let task = Task {
            _ = await previous?.result
            try await operation(searchIndex)
        }
        indexTail = task
        try await task.value
    }

    private func writeVerifiedCardSync(
        text: String,
        category: MemoryCategory,
        host: String?,
        fixedBlockID: String? = nil
    ) throws -> (MemoryWriteUndo, Data) {
        let (scrubbed, _) = MemoryRiskScanner.scrubSecrets(text)
        let normalizedLine = normalizeCardText(scrubbed)
        let (relativePath, normalizedHost) = try resolveRelativePath(for: category, host: host)
        let blockID = fixedBlockID ?? generateBlockID()
        let fileURL = rootDirectory.appendingPathComponent(relativePath)
        try Self.assertNoSymlinks(under: rootDirectory, to: fileURL)

        let existingData: Data = io.fileExists(at: fileURL) ? try io.readData(at: fileURL) : Data()
        if let fixedBlockID,
           MemoryBlockParser.parse(existingData).contains(where: { $0.id == fixedBlockID }) {
            return (MemoryWriteUndo(blockID: fixedBlockID, relativePath: relativePath), existingData)
        }
        let updatedData = appendCard(
            to: existingData,
            cardText: normalizedLine,
            blockID: blockID,
            hostSection: normalizedHost,
            category: category
        )

        try io.writeData(updatedData, to: fileURL)
        try updateManifest(for: relativePath, data: updatedData)
        return (MemoryWriteUndo(blockID: blockID, relativePath: relativePath), updatedData)
    }

    private func gateKey(taskID: String, proposalID: String) -> String {
        "\(taskID)/\(proposalID)"
    }

    private func reconstructedGate(for proposal: QuarantineProposal, isPrivateSpace: Bool) -> MemoryQuarantineGate {
        var gate = MemoryQuarantineGate()
        gate.propose(
            isPrivate: isPrivateSpace,
            webDerived: true,
            riskChip: !proposal.riskReport.chips.isEmpty
        )
        return gate
    }

    public static func isExcludedPath(_ relativePath: String) -> Bool {
        if relativePath.contains("\0") || relativePath.contains("\\") {
            return true
        }
        let rawSegments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var normalized: [String] = []
        for seg in rawSegments {
            if seg.isEmpty || seg == "." { continue }
            if seg == ".." { return true }
            normalized.append(seg.lowercased())
        }
        guard let first = normalized.first else { return true }
        if MemoryNotePath.isV2Layout(normalized) { return true }
        return first == "quarantine" ||
            first == "routines" ||
            first == ".index" ||
            (normalized.count == 1 && first == "manifest.sig.json")
    }

    /// Drops URL userinfo and secret-looking query values so quarantine files never persist credentials.
    static func redactedSourceURL(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let isSecret: (URLQueryItem) -> Bool = { item in
            let name = item.name.lowercased()
            return ["token", "secret", "password"].contains(where: name.contains)
                || ["key", "apikey", "api_key", "sig", "signature", "code"].contains(name)
        }
        guard parts.user != nil || parts.password != nil || parts.queryItems?.contains(where: isSecret) == true else { return url }
        parts.user = nil
        parts.password = nil
        parts.queryItems = parts.queryItems?.map { isSecret($0) ? URLQueryItem(name: $0.name, value: "REDACTED") : $0 }
        return parts.url ?? url
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private struct ProposalApprovalPayload: Codable {
        let id: String
        let taskID: String
        let sourceURL: String
        let host: String
        let category: MemoryCategory
        let expiresAt: String
        let content: String
    }

    public static func proposalApprovalDigest(
        id: String,
        taskID: String,
        sourceURL: URL,
        host: String?,
        category: MemoryCategory,
        expiresAt: Date,
        content: String
    ) throws -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        let payload = ProposalApprovalPayload(
            id: id,
            taskID: taskID,
            sourceURL: sourceURL.absoluteString,
            host: host ?? "",
            category: category,
            expiresAt: formatter.string(from: expiresAt),
            content: content
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(payload)
        return sha256Hex(data)
    }

    public static func assertNoSymlinks(under rootDirectory: URL, to targetURL: URL) throws {
        let rootStd = rootDirectory.standardizedFileURL
        let targetStd = targetURL.standardizedFileURL
        if targetStd.path.contains("\0") {
            throw MemoryVaultError.invalidRelativePath(targetURL.path)
        }
        let rootPath = rootStd.path
        let targetPath = targetStd.path
        guard targetPath == rootPath || targetPath.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else {
            throw MemoryVaultError.invalidRelativePath(targetURL.path)
        }
        var rootStat = stat()
        if lstat(rootPath, &rootStat) == 0 && (rootStat.st_mode & S_IFMT) == S_IFLNK {
            throw MemoryVaultError.invalidRelativePath(rootPath)
        }
        if targetPath == rootPath { return }
        let relSuffix = String(targetPath.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1))
        var cursor = rootStd
        for component in relSuffix.split(separator: "/").map(String.init) {
            cursor.appendPathComponent(component)
            var st = stat()
            if lstat(cursor.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                throw MemoryVaultError.invalidRelativePath(cursor.path)
            }
        }
    }

    private func resolveRelativePath(for category: MemoryCategory, host: String?) throws -> (String, String?) {
        switch category {
        case .general:
            return ("MEMORY.md", nil)
        case .user:
            return ("USER.md", nil)
        case .site:
            guard let normalizedHost = normalizeHost(host) else {
                throw MemoryVaultError.missingHostForSiteCategory
            }
            let safeDomain = sanitizeComponent(PublicSuffix.etldPlusOne(for: normalizedHost))
            guard !safeDomain.isEmpty else { throw MemoryVaultError.missingHostForSiteCategory }
            return ("sites/\(safeDomain).md", normalizedHost)
        case .person(let slug):
            let clean = sanitizeComponent(slug)
            guard !clean.isEmpty else { throw MemoryVaultError.invalidSlug(slug) }
            return ("entities/people/\(clean).md", nil)
        case .project(let slug):
            let clean = sanitizeComponent(slug)
            guard !clean.isEmpty else { throw MemoryVaultError.invalidSlug(slug) }
            return ("entities/projects/\(clean).md", nil)
        case .org(let slug):
            let clean = sanitizeComponent(slug)
            guard !clean.isEmpty else { throw MemoryVaultError.invalidSlug(slug) }
            return ("entities/orgs/\(clean).md", nil)
        case .episodic(let month):
            let label: String
            if let month, !month.isEmpty {
                label = sanitizeComponent(month)
                guard !label.isEmpty else { throw MemoryVaultError.invalidSlug(month) }
            } else {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyy-MM"
                label = formatter.string(from: nowProvider())
            }
            return ("episodic/\(label).md", nil)
        }
    }

    private func appendCard(
        to existingData: Data,
        cardText: String,
        blockID: String,
        hostSection: String?,
        category: MemoryCategory
    ) -> Data {
        var existingText = String(decoding: existingData, as: UTF8.self)
        // Match a CRLF file's line endings; lines below split on scalars, so CRLF lines keep their `\r`.
        let cr = existingText.contains("\r\n") ? "\r" : ""
        let cardLine = "- \(cardText) ^\(blockID)"

        if existingText.isEmpty {
            let header = defaultHeader(for: category)
            if let hostSection {
                return Data("\(header)\n## host: \(hostSection)\n\(cardLine)\n".utf8)
            } else {
                return Data("\(header)\n\(cardLine)\n".utf8)
            }
        }

        if existingData.last != UInt8(ascii: "\n") {
            existingText.append("\(cr)\n")
        }
        if let hostSection {
            let lines = existingText.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let isBlank = { (line: String) in line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            var foundSectionIndex: Int?
            var insertLineIndex: Int?
            for (idx, line) in lines.enumerated() {
                if let parsedHost = MemoryBlockParser.parseHostHeader(line.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    if parsedHost == hostSection {
                        foundSectionIndex = idx
                    } else if foundSectionIndex != nil {
                        insertLineIndex = idx
                        break
                    }
                }
            }

            if let foundIdx = foundSectionIndex {
                var mutableLines = lines
                let targetIdx = insertLineIndex ?? mutableLines.count
                // Insert right before the next section (or before trailing empty line at EOF).
                var effectiveIdx = targetIdx
                while effectiveIdx > foundIdx + 1 && isBlank(mutableLines[effectiveIdx - 1]) {
                    effectiveIdx -= 1
                }
                mutableLines.insert(cardLine + cr, at: effectiveIdx)
                return Data(mutableLines.joined(separator: "\n").utf8)
            } else {
                // `lines` always ends with the empty string after the final newline.
                if !isBlank(lines.dropLast().last ?? "") {
                    existingText.append("\(cr)\n")
                }
                existingText.append("## host: \(hostSection)\(cr)\n\(cardLine)\(cr)\n")
                return Data(existingText.utf8)
            }
        }

        existingText.append("\(cardLine)\(cr)\n")
        return Data(existingText.utf8)
    }

    private func defaultHeader(for category: MemoryCategory) -> String {
        normalizeCardText(rawHeader(for: category))
    }

    private func rawHeader(for category: MemoryCategory) -> String {
        switch category {
        case .general: return "# Memory"
        case .user: return "# User"
        case .site: return "# Site Memory"
        case .person(let slug): return "# Person: \(slug)"
        case .project(let slug): return "# Project: \(slug)"
        case .org(let slug): return "# Organization: \(slug)"
        case .episodic(let month): return "# Episodic \(month ?? "")"
        }
    }

    private func updateManifest(for relativePath: String, data: Data) throws {
        let manifestURL = rootDirectory.appendingPathComponent("manifest.sig.json")
        var manifest: MemoryManifest
        if io.fileExists(at: manifestURL) {
            let existing = try io.readData(at: manifestURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            manifest = (try? decoder.decode(MemoryManifest.self, from: existing)) ?? MemoryManifest()
        } else {
            manifest = MemoryManifest()
        }
        manifest.files[relativePath] = ManifestFileEntry(
            sha256: Self.sha256Hex(data),
            byteCount: data.count,
            updatedAt: nowProvider()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(manifest)
        try io.writeData(encoded, to: manifestURL)
    }

    public static func canonicalizeRelativePath(_ relativePath: String) throws -> String {
        guard !relativePath.contains("\0"),
              !relativePath.contains("\\"),
              !relativePath.hasPrefix("/") else {
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else {
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }

        let rawComponents = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var components: [String] = []
        for seg in rawComponents {
            if seg.isEmpty || seg == ".." {
                throw MemoryVaultError.invalidRelativePath(relativePath)
            }
            if seg == "." {
                continue
            }
            components.append(seg)
        }
        guard !components.isEmpty else {
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }

        let canonical = components.joined(separator: "/")
        guard !isExcludedPath(canonical) else {
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }

        let isValidFilename: (String) -> Bool = { name in
            name.hasSuffix(".md") && name.count > 3 && !name.hasPrefix(".")
        }

        switch components.count {
        case 1:
            guard canonical == "MEMORY.md" || canonical == "USER.md" else {
                throw MemoryVaultError.invalidRelativePath(relativePath)
            }
        case 2:
            guard (components[0] == "sites" || components[0] == "episodic"),
                  isValidFilename(components[1]) else {
                throw MemoryVaultError.invalidRelativePath(relativePath)
            }
        case 3:
            guard components[0] == "entities",
                  ["people", "projects", "orgs"].contains(components[1]),
                  isValidFilename(components[2]) else {
                throw MemoryVaultError.invalidRelativePath(relativePath)
            }
        default:
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }
        return canonical
    }

    private func validateMainRelativePath(_ relativePath: String) throws -> String {
        try Self.canonicalizeRelativePath(relativePath)
    }

    func relativePath(for url: URL) -> String {
        let rootPath = rootDirectory.path.hasSuffix("/") ? rootDirectory.path : rootDirectory.path + "/"
        let filePath = url.standardizedFileURL.path
        if filePath.hasPrefix(rootPath) {
            return String(filePath.dropFirst(rootPath.count))
        }
        return url.lastPathComponent
    }

    /// Lowercases and strips trailing dots; rejects anything that is not a hostname (spaces, newlines, `/`, `#`)
    /// so a model-supplied host can never break out of its `## host:` heading into new Markdown lines.
    private func normalizeHost(_ host: String?) -> String? {
        guard var h = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !h.isEmpty else {
            return nil
        }
        while h.hasSuffix(".") { h.removeLast() }
        guard !h.isEmpty, h.unicodeScalars.allSatisfy(Self.hostScalars.contains) else { return nil }
        return h
    }

    private static let hostScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:[]"))

    /// Folds every Unicode line break (CR, LF, NEL, U+2028/9) into spaces so a card stays one Markdown line.
    private func normalizeCardText(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private func sanitizeComponent(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let mapped = lower.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped).replacingOccurrences(of: "-{2,}", with: "-", options: .regularExpression)
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
    }

    private func generateBlockID() -> String {
        let raw = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return "mem-\(raw.prefix(10))"
    }

    // MARK: - Quarantine Serialization

    private struct ProposalFrontmatter: Codable {
        let id: String
        let taskID: String
        let sourceURL: String
        let host: String?
        let category: MemoryCategory
        let contentSHA256: String
        let createdAt: Date
        let expiresAt: Date
        let riskChips: [MemoryRiskChip]
        let bulkKeepAllowed: Bool
        let reasons: [String]
        let scrubbedSecretKinds: [String]
        let quarantineGate: MemoryQuarantineGate?
    }

    private func encodeProposalMarkdown(_ proposal: QuarantineProposal, gate: MemoryQuarantineGate? = nil) throws -> Data {
        let frontmatter = ProposalFrontmatter(
            id: proposal.id,
            taskID: proposal.taskID,
            sourceURL: proposal.sourceURL.absoluteString,
            host: proposal.host,
            category: proposal.category,
            contentSHA256: proposal.contentSHA256,
            createdAt: proposal.createdAt,
            expiresAt: proposal.expiresAt,
            riskChips: proposal.riskReport.chips,
            bulkKeepAllowed: proposal.riskReport.bulkKeepAllowed,
            reasons: proposal.riskReport.reasons,
            scrubbedSecretKinds: proposal.riskReport.scrubbedSecretKinds,
            quarantineGate: gate
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let metaJSON = String(decoding: try encoder.encode(frontmatter), as: UTF8.self)
        let doc = "---\n\(metaJSON)\n---\n\n\(proposal.content)\n"
        return Data(doc.utf8)
    }

    private func decodeProposalMarkdown(_ data: Data, relativePath: String) throws -> QuarantineProposal {
        let text = String(decoding: data, as: UTF8.self)
        guard text.hasPrefix("---\n"),
              let closingRange = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 4)..<text.endIndex) else {
            throw MemoryVaultError.corruptProposalFile(relativePath)
        }
        let metaSlice = String(text[text.index(text.startIndex, offsetBy: 4)..<closingRange.lowerBound])
        let body = String(text[closingRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let meta = try decoder.decode(ProposalFrontmatter.self, from: Data(metaSlice.utf8))
        guard let url = URL(string: meta.sourceURL) else {
            throw MemoryVaultError.corruptProposalFile(relativePath)
        }
        let report = MemoryRiskReport(
            chips: meta.riskChips,
            scrubbedText: body,
            bulkKeepAllowed: meta.bulkKeepAllowed,
            reasons: meta.reasons,
            scrubbedSecretKinds: meta.scrubbedSecretKinds
        )
        return QuarantineProposal(
            id: meta.id,
            taskID: meta.taskID,
            sourceURL: url,
            host: meta.host,
            category: meta.category,
            content: body,
            contentSHA256: meta.contentSHA256,
            createdAt: meta.createdAt,
            expiresAt: meta.expiresAt,
            riskReport: report,
            relativePath: relativePath
        )
    }
}
