import Foundation
import Observation
import OhmCore
import OhmMemory

/// Ohm's intelligence in Ohm: Ask, its memory and Device Link, with the
/// platform's local Ask backend and Device Link host when it has them (the
/// Mac).
@Observable
@MainActor
final class OhmIntelligence {
    let ask: AskSessionStore
    let memory: MemorySessionStore
    let deviceLink: DeviceLinkSessionStore

    /// `local` runs Ask on this device and `hosting` lets it host Device Link;
    /// both take the store's Device Link bridge, which they share, and
    /// `local` the memory vault Settings › Memory shows too.
    init(
        local: (OhmDeviceLinkBridge, OhmLocalMemoryBackend) -> (any BrowserAskBackend)?,
        hosting: (OhmDeviceLinkBridge, @escaping @MainActor () -> AskSessionStore?) -> (any BrowserDeviceLinkHosting)?
    ) {
        let bridge = OhmDeviceLinkBridge()
        let vault = OhmLocalMemoryBackend()
        weak var askStore: AskSessionStore?
        let deviceLink = DeviceLinkSessionStore(bridge: bridge, hosting: hosting(bridge) { askStore })
        let ask = AskSessionStore(
            local: local(bridge, vault), remote: OhmRemoteAskBackend(bridge: bridge), deviceLink: deviceLink)
        let memory = MemorySessionStore(backend: vault)
        memory.onForget = { [weak ask] in ask?.concealMemory($0) }
        askStore = ask
        self.ask = ask
        self.memory = memory
        self.deviceLink = deviceLink
    }

    /// Closes the memory index and drops its caches, as memory pressure asks.
    func relieveMemoryPressure() async {
        await memory.relieveMemoryPressure()
    }

    /// Stops every turn, hosting and link, as the app quits.
    func shutdown() async {
        await ask.shutdown()
        await deviceLink.suspendHosting()
    }
}

/// Ohm's memory vault on this device, shared by Ask's turns, their memory
/// tools and Settings › Memory. The vault, its router and its SQLite index
/// are made on first use, never for a private Space, and the index opens
/// only when a query needs it.
@MainActor
final class OhmLocalMemoryBackend: BrowserMemoryBackend {
    // MARK: - Static Variables

    /// The tokens a turn's memory may take in its prompt.
    static let turnTokenBudget = 512

    // MARK: - Variables

    /// How long the last turn's memory took to gather, in milliseconds.
    private(set) var lastRouteMilliseconds: Double?

    private var made: (vault: MemoryVault, router: MemoryRouter, index: MemorySearchIndex)?
    private var hasReconciled = false
    private var importPlan: AsideImportPlan?
    private var consolidationPlan: MemoryConsolidationPlan?

    /// The vault, made now when it isn't yet; making it touches no file.
    var vault: MemoryVault { service.vault }

    private var service: (vault: MemoryVault, router: MemoryRouter, index: MemorySearchIndex) {
        if let made { return made }
        let root = MemoryVault.defaultRootDirectory
        let index = MemorySearchIndex(databaseURL: root.appending(path: ".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: root, searchIndex: index)
        let service = (vault, MemoryRouter(vault: vault), index)
        made = service
        return service
    }

    // MARK: - Actions - Turns

    /// The notes turn `context` receives before its agent starts: its site's
    /// playbook, its project's conventions, its Space's rules and pinned
    /// notes, within the turn's budget. Empty, touching nothing, for a
    /// private Space.
    func assembleContext(for context: MemoryAccessContext, query: String) async -> MemoryBundle {
        guard !context.isPrivateSpace else { return .empty }
        reconcileOnce()
        let bundle =
            (try? await service.router.assembleContext(
                for: context, query: query, tokenBudget: Self.turnTokenBudget)) ?? .empty
        lastRouteMilliseconds = bundle.assemblyMilliseconds
        return bundle
    }

    // MARK: - Actions - Settings

    func summary(for access: BrowserMemoryAccess) async throws -> BrowserMemorySummary {
        let context = Self.context(access)
        guard !context.isPrivateSpace else { return .empty }
        reconcileOnce()
        return try await Self.translating {
            let statistics = try await vault.statistics(context: context)
            let counts = statistics.countsByOwner
            let pending = try await vault.pendingApprovals(context: context)
            return BrowserMemorySummary(
                vaultURL: await vault.rootDirectory,
                sharedNotes: counts[.shared]?.total ?? 0,
                spaceNotes: context.writeOwner == .shared ? 0 : counts[context.writeOwner ?? .shared]?.total ?? 0,
                pinnedNotes: counts.values.map(\.pinned).reduce(0, +),
                mutedNotes: counts.values.map(\.muted).reduce(0, +),
                indexBytes: statistics.indexBytes,
                journalBytes: statistics.journalBytes,
                isIndexOpen: await service.index.isOpen,
                lastRouteMilliseconds: lastRouteMilliseconds,
                proposals: pending.map(Self.proposal),
                journal: try await vault.recentTransactions(context: context).reversed().map {
                    BrowserMemoryJournalEntry(
                        id: $0.id.rawValue, label: $0.label, createdAt: $0.createdAt, fileCount: $0.entries.count)
                })
        }
    }

    func blocks(matching query: String, scope: BrowserMemoryScope?, for access: BrowserMemoryAccess) async throws
        -> [BrowserMemoryBlockRow]
    {
        let context = Self.context(access)
        guard !context.isPrivateSpace else { return [] }
        reconcileOnce()
        let owner = scope.map { $0 == .shared ? MemoryOwner.shared : context.writeOwner ?? .shared }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await Self.translating {
            try await vault.noteSummaries(context: context, query: trimmed.isEmpty ? nil : trimmed, owner: owner)
                .map {
                    BrowserMemoryBlockRow(
                        id: $0.id, title: $0.title, kind: $0.kind.rawValue, scopeLabel: $0.scopeLabel,
                        excerpt: $0.excerpt, filePath: $0.relativePath, isShared: $0.owner == .shared,
                        isPinned: $0.isPinned, isMuted: $0.isMuted, isApproved: $0.isApproved,
                        updatedAt: $0.updatedAt, hitCount: $0.hitCount, tokenCost: $0.tokenCost,
                        isPendingApproval: !$0.isApproved)
                }
        }
    }

    func noteBody(_ blockID: String, for access: BrowserMemoryAccess) async throws -> String? {
        let context = Self.context(access)
        guard !context.isPrivateSpace else { return nil }
        return try await Self.translating { try await vault.readNote(blockID: blockID, context: context)?.body }
    }

    func pin(_ blockID: String, pinned: Bool, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            try await vault.pin(blockID: blockID, pinned: pinned, context: Self.context(access))
        }
    }

    func setMuted(_ blockID: String, muted: Bool, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            try await vault.setMuted(blockID: blockID, muted: muted, context: Self.context(access))
        }
    }

    func forget(_ blockID: String, for access: BrowserMemoryAccess) async throws -> String? {
        try await Self.translating { try await vault.forget(blockID: blockID, context: Self.context(access))?.rawValue }
    }

    func edit(_ blockID: String, body: String, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            _ = try await vault.editNote(blockID: blockID, newBody: body, context: Self.context(access))
        }
    }

    func approve(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            _ = try await vault.approveNote(
                blockID: blockID, expectedDigest: expectedDigest, context: Self.context(access))
        }
    }

    /// Rejects a pending proposal's exact current text, failing if it changed
    /// since it was shown or is no longer pending.
    func reject(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            _ = try await vault.rejectProposal(
                blockID: blockID, expectedDigest: expectedDigest, context: Self.context(access))
        }
    }

    func undo(_ transactionID: String, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            try await vault.undo(
                transactionID: MemoryTransactionID(rawValue: transactionID), context: Self.context(access))
        }
    }

    // MARK: - Actions - Import and Consolidation

    func previewAsideImport(from source: URL?, for access: BrowserMemoryAccess) async throws
        -> BrowserAsideImportPreview?
    {
        importPlan = nil
        let context = Self.context(access)
        guard !context.isPrivateSpace else { return nil }
        #if os(macOS)
            let importer = source.map(AsideMemoryImporter.init(sourceDirectory:)) ?? AsideMemoryImporter()
        #else
            guard let source else { return nil }
            let importer = AsideMemoryImporter(sourceDirectory: source)
        #endif
        guard let plan = try await Self.translating({ try await importer.preview(into: vault, context: context) })
        else { return nil }
        importPlan = plan
        return BrowserAsideImportPreview(
            sourceURL: importer.sourceDirectory,
            items: plan.items.map { item in
                BrowserAsideImportPreview.Item(
                    id: item.blockID, title: item.title, kind: item.kind.rawValue, scopeLabel: item.scope.label,
                    sourcePath: item.sourcePath, destinationPath: item.destinationPath, isProject: item.scope.isProject,
                    change: item.action == .create ? .new : item.action == .update ? .update : .unchanged,
                    requiresReview: item.requiresReview, redactions: item.redactions.values.reduce(0, +),
                    refusalsStripped: item.refusalsStripped)
            },
            skippedCount: plan.skipped.count, duplicateLinesDropped: plan.duplicateLinesDropped,
            redactionsByCategory: plan.redactionsByCategory,
            itemSummaries: plan.items.map(Self.importSummary)
                + plan.skipped.map {
                    BrowserAsideImportItemSummary(
                        id: "skip:\($0.sourcePath)", title: $0.sourcePath, action: "Skip", detail: $0.reason)
                })
    }

    func applyAsideImport(for access: BrowserMemoryAccess) async throws -> BrowserAsideImportSummary {
        guard let plan = importPlan else {
            throw BrowserMemoryFailure(errorDescription: String(localized: "Preview the import first."))
        }
        let result = try await Self.translating {
            try await AsideMemoryImporter(sourceDirectory: URL(fileURLWithPath: plan.sourceDirectory))
                .apply(plan, to: vault, context: Self.context(access))
        }
        importPlan = nil
        return BrowserAsideImportSummary(
            created: result.created, updated: result.updated, unchanged: result.unchanged,
            pendingReview: result.pendingReview.count)
    }

    func previewConsolidation(for access: BrowserMemoryAccess) async throws -> BrowserConsolidationPreview {
        consolidationPlan = nil
        let context = Self.context(access)
        guard !context.isPrivateSpace else { return BrowserConsolidationPreview(changes: [], contradictions: []) }
        let plan = try await Self.translating { try await MemoryConsolidator(vault: vault).plan(context: context) }
        consolidationPlan = plan
        return BrowserConsolidationPreview(
            changes: plan.changes.map {
                .init(
                    id: $0.blockID, filePath: $0.relativePath, reason: $0.reason, beforeText: $0.beforeText,
                    keptBlockID: $0.keptBlockID)
            },
            contradictions: plan.contradictions.map {
                .init(subject: $0.subject, blockIDs: $0.blockIDs, excerpts: $0.excerpts)
            })
    }

    func applyConsolidation(for access: BrowserMemoryAccess) async throws -> BrowserConsolidationSummary {
        guard let plan = consolidationPlan else {
            throw BrowserMemoryFailure(errorDescription: String(localized: "Preview the consolidation first."))
        }
        let result = try await Self.translating {
            try await MemoryConsolidator(vault: vault).apply(plan, context: Self.context(access))
        }
        consolidationPlan = nil
        return BrowserConsolidationSummary(
            transactionIDs: result.transactionIDs.map(\.rawValue), applied: result.appliedBlockIDs.count,
            skipped: result.skippedBlockIDs.count)
    }

    // MARK: - Actions - Memory

    /// Cancels the router's upkeep, finalizes statements and closes SQLite,
    /// and drops the approval ledger, compiled patterns and kept plans, which
    /// leaves no open handle; nothing reopens until the next query.
    func relieveMemoryPressure() async {
        importPlan = nil
        consolidationPlan = nil
        if let made { await made.router.relieveMemoryPressure() }
        MemoryRiskScanner.releaseCompiledPatterns()
    }

    // MARK: - Mutators

    /// Brings the index up to date with notes edited outside Ohm, once, in
    /// the background, the first time a Space that may read memory asks.
    private func reconcileOnce() {
        guard !hasReconciled else { return }
        hasReconciled = true
        let vault = vault
        Task(priority: .utility) {
            _ = try? await vault.refreshIndex(context: MemoryAccessContext(isPrivateSpace: false))
        }
    }

    private static func context(_ access: BrowserMemoryAccess) -> MemoryAccessContext {
        MemoryAccessContext(spaceID: access.spaceID?.memorySpaceID, isPrivateSpace: access.isPrivate)
    }

    /// What importing `item` does: adds or updates it, holds a rule for
    /// review, or skips it when that revision is already imported.
    private static func importSummary(_ item: AsideImportPlan.Item) -> BrowserAsideImportItemSummary {
        let change = item.action == .create ? "Add" : "Update"
        let action = item.action == .unchanged ? "Skip" : item.requiresReview ? "\(change) · Review" : change
        return BrowserAsideImportItemSummary(
            id: item.blockID, title: item.title, action: action,
            detail: item.action == .unchanged ? String(localized: "Already imported, unchanged") : item.detail)
    }

    private static func proposal(_ record: MemoryNoteRecord) -> BrowserMemoryProposal {
        BrowserMemoryProposal(
            id: record.metadata.id, title: record.title, body: record.body, kind: record.metadata.kind.rawValue,
            scopeLabel: record.metadata.scope.label, filePath: record.relativePath,
            source: record.metadata.source.rawValue, sourceReference: record.metadata.sourceRef,
            digest: record.approvalDigest, updatedAt: record.metadata.updatedAt)
    }

    /// Runs `body`, turning the vault's errors into ones the person can read.
    private static func translating<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as MemoryNoteError {
            throw BrowserMemoryFailure(errorDescription: message(for: error))
        }
    }

    private static func message(for error: MemoryNoteError) -> String {
        switch error {
        case .privateSpace: String(localized: "Memory is off in private Spaces.")
        case .indexUnavailable: String(localized: "Memory isn’t available right now.")
        case .blockNotFound, .notVisible: String(localized: "That note is no longer in memory.")
        case .invalidNote, .legacyBlockReadOnly: String(localized: "That note can’t be changed here.")
        case .digestMismatch: String(localized: "The note changed since you reviewed it. Review it again.")
        case .refusedContent: String(localized: "There’s nothing to remember in that text.")
        case .transactionNotFound: String(localized: "That change can no longer be undone.")
        case .undoConflict: String(localized: "The note changed since then, so the change can’t be undone.")
        }
    }
}

/// Outcome of evaluating an `OhmAskTrust` check for a proposed browser action.
enum OhmAskTrustDecision: Equatable, Sendable {
    case allow
    case ask
    case block
}

/// How far Ask's agents on this Mac act on their own: the Trust Dial and the
/// sites where they act without asking. Kept for next launch and read again
/// at every approval, so a change reaches a running turn's next action.
/// `ActionBlastRadiusGate` says what each mode may do; a trusted site only
/// spares the person the questions about drafts there.
struct OhmAskTrust: Hashable, Sendable {
    // MARK: - Static Variables

    private static let dialKey = "ohm.ask.trustDial"
    private static let sitesKey = "ohm.ask.trustedSites"

    /// The trust the person last chose.
    static var saved: OhmAskTrust {
        let defaults = UserDefaults.standard
        return OhmAskTrust(
            dial: defaults.string(forKey: dialKey).flatMap(TrustDialMode.init(rawValue:)) ?? .ask,
            trustedSites: defaults.stringArray(forKey: sitesKey) ?? [])
    }

    // MARK: - Variables

    var dial: TrustDialMode
    /// Hosts where agents act without asking, sorted.
    private(set) var trustedSites: [String]
    /// Whether Ask itself acts, whose chats say what was paid. The payments switch is for it alone.
    private(set) var isAsks = true

    /// The same for agents that reach Ohm from the command line.
    static var commandLine: OhmAskTrust {
        var trust = saved
        trust.isAsks = false
        return trust
    }

    // MARK: - Actions

    /// What agents may do on this Mac now.
    @MainActor var permissions: AgentPermissions { permissions(switchIsOn: OhmAskPayments.areAllowed) }

    @MainActor func permissions(switchIsOn: Bool) -> AgentPermissions {
        AgentPermissions(
            mode: dial, paysWithoutAsking: isAsks && switchIsOn,
            runsCommands: UserDefaults.standard.bool(forKey: AskSessionStore.fullAccessKey))
    }

    /// Evaluates `action` against `taint` and the person's mode: `.ask` when
    /// `taint` is missing (fail closed) or the gate wants the person's OK,
    /// `.block` when it refuses, or `.allow` when the mode or the trusted site
    /// lets it through.
    @MainActor
    func decision(
        for action: ProposedBrowserAction,
        taint: ScopeTaintGate? = nil,
        sourceOrigin: String? = nil
    ) -> OhmAskTrustDecision {
        guard let taint else { return .ask }
        let siteHost = URL(string: action.origin)?.host ?? action.origin
        return
            switch ActionBlastRadiusGate.evaluate(
                action: action, taint: taint, sourceOrigin: sourceOrigin ?? "", permissions: permissions
            ).disposition
        {
        case .blockTainted: .block
        case .requireExplicitApproval: .ask
        case .allowSilently, .stageForDryRunCommit:
            (dial == .handsFree || trusts(siteHost)) ? .allow : .ask
        }
    }

    /// Whether `host`, or a site it belongs to, is trusted.
    func trusts(_ host: String) -> Bool {
        let host = Self.site(host)
        return !host.isEmpty && trustedSites.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func save() {
        UserDefaults.standard.set(dial.rawValue, forKey: Self.dialKey)
        UserDefaults.standard.set(trustedSites, forKey: Self.sitesKey)
    }

    // MARK: - Mutators

    mutating func trust(_ host: String) {
        let site = Self.site(host)
        guard !site.isEmpty, !trustedSites.contains(site) else { return }
        trustedSites = (trustedSites + [site]).sorted()
    }

    mutating func distrust(_ site: String) {
        trustedSites.removeAll { $0 == site }
    }

    private static func site(_ host: String) -> String {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

extension UUID {
    /// How Ohm's memory names the Space with this ID, in its folders and its
    /// turns' authority.
    var memorySpaceID: String { uuidString.lowercased() }
}

/// Where the app keeps Ohm's intelligence, which it makes only when the
/// person first opens Ask or turns on Device Link. Until then the app holds
/// no Ask store, socket, file handle or agent process for it.
@Observable
@MainActor
final class OhmIntelligenceHost {
    private(set) var intelligence: OhmIntelligence?
    #if os(macOS)
        /// Why the `ohm` command line tool can't reach Ohm though the person
        /// turned it on, which Settings shows.
        var commandLineFailure: String?
    #endif
    @ObservationIgnored private let make: @MainActor () -> OhmIntelligence

    init(make: @escaping @MainActor () -> OhmIntelligence) {
        self.make = make
    }

    /// Ohm's intelligence, made now when it isn't yet.
    @discardableResult
    func activate() -> OhmIntelligence {
        if let intelligence { return intelligence }
        let made = make()
        intelligence = made
        return made
    }

    /// Makes Ohm's intelligence at launch only when the person left Device
    /// Link hosting or peer sync on, and resumes them.
    func resumeHostingIfChosen() {
        let wantsHosting = UserDefaults.standard.bool(forKey: DeviceLinkSessionStore.hostingPreferenceKey)
        let wantsPeerSync = UserDefaults.standard.bool(forKey: DeviceLinkSessionStore.peerSyncPreferenceKey)
        guard wantsHosting || wantsPeerSync else { return }
        let deviceLink = activate().deviceLink
        if wantsHosting && deviceLink.canHost {
            Task { await deviceLink.setHosting(true) }
        }
        if wantsPeerSync && !deviceLink.syncEligibleMacs.isEmpty {
            Task { _ = await deviceLink.syncNow() }
        }
    }

    func shutdown() async {
        await intelligence?.shutdown()
    }
}
