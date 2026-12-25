import Foundation
import Observation
import OhmCore
import OhmMemory

/// Ask, its memory vault, and Device Link wired together with optional local Ask and hosting.
@Observable
@MainActor
final class OhmIntelligence {
    let ask: AskSessionStore
    let memory: MemorySessionStore
    let deviceLink: DeviceLinkSessionStore
    private let onMemoryPressure: @MainActor () async -> Void
    init(
        local: (OhmDeviceLinkBridge, OhmLocalMemoryBackend) -> (any BrowserAskBackend)?,
        hosting: (OhmDeviceLinkBridge, @escaping @MainActor () -> AskSessionStore?) -> (any BrowserDeviceLinkHosting)?,
        onMemoryPressure: @escaping @MainActor () async -> Void = {}
    ) {
        self.onMemoryPressure = onMemoryPressure
        let bridge = OhmDeviceLinkBridge()
        let vault = OhmLocalMemoryBackend()
        weak var askStore: AskSessionStore?
        let deviceLink = DeviceLinkSessionStore(
            bridge: bridge, hosting: hosting(bridge) { OhmAIFeatures.shared.isEnabled ? askStore : nil })
        let ask = AskSessionStore(
            local: local(bridge, vault), remote: OhmRemoteAskBackend(bridge: bridge), deviceLink: deviceLink)
        let memory = MemorySessionStore(backend: vault)
        memory.onForget = { [weak ask] in ask?.concealMemory($0) }
        memory.onBringBack = { [weak ask] in ask?.revealMemory($0) }
        deviceLink.onRevoke = { [weak ask] in ask?.forgetChats(of: $0) }
        bridge.ask = ask
        askStore = ask
        (self.ask, self.memory, self.deviceLink) = (ask, memory, deviceLink)
    }
    func relieveMemoryPressure(_ level: MemoryPressureLevel = .warning) async {
        ask.relieveMemoryPressure(level)
        await memory.relieveMemoryPressure()
        await onMemoryPressure()
    }
    func suspendAI() async {
        await ask.shutdown()
        await memory.relieveMemoryPressure()
    }
    func shutdown() async {
        await suspendAI()
        await deviceLink.suspendHosting()
    }
}

/// On-device memory vault created lazily and never opened for private Spaces.
@MainActor
final class OhmLocalMemoryBackend: BrowserMemoryBackend {
    // MARK: - Static Variables

    static let turnTokenBudget = 512

    // MARK: - Variables

    private var made: (vault: MemoryVault, router: MemoryRouter, index: MemorySearchIndex)?
    private var hasReconciled = false
    private let root: URL
    var vault: MemoryVault { service.vault }
    private var service: (vault: MemoryVault, router: MemoryRouter, index: MemorySearchIndex) {
        if let made { return made }
        let index = MemorySearchIndex(databaseURL: root.appending(path: ".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: root, searchIndex: index)
        let service = (vault, MemoryRouter(vault: vault), index)
        made = service
        return service
    }

    // MARK: - Initializers

    init(root: URL = MemoryVault.defaultRootDirectory) { self.root = root }

    // MARK: - Actions - Turns

    func assembleContext(for context: MemoryAccessContext, query: String) async -> MemoryBundle {
        guard prepare(context) else { return .empty }
        return
            (try? await service.router.assembleContext(
                for: context, query: query, tokenBudget: Self.turnTokenBudget)) ?? .empty
    }

    // MARK: - Actions - Settings

    func summary(for access: BrowserMemoryAccess) async throws -> BrowserMemorySummary {
        let context = Self.context(access)
        guard prepare(context) else { return .empty }
        return try await Self.translating {
            let counts = try await vault.noteCounts(context: context)
            let pending = try await vault.pendingApprovals(context: context)
            let journal = try await vault.recentTransactions(context: context).reversed().map {
                BrowserMemoryJournalEntry(
                    id: $0.id.rawValue, label: $0.label, createdAt: $0.createdAt, fileCount: $0.entries.count)
            }
            return BrowserMemorySummary(
                vaultURL: await vault.rootDirectory, sharedNotes: counts[.shared] ?? 0,
                spaceNotes: context.writeOwner == .shared ? 0 : counts[context.writeOwner ?? .shared] ?? 0,
                proposals: pending.map(Self.proposal), journal: journal)
        }
    }
    func blocks(matching query: String, scope: BrowserMemoryScope?, for access: BrowserMemoryAccess) async throws
        -> [BrowserMemoryBlockRow]
    {
        let context = Self.context(access)
        guard prepare(context) else { return [] }
        let owner = scope.map { $0 == .shared ? MemoryOwner.shared : context.writeOwner ?? .shared }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await Self.translating {
            try await vault.noteSummaries(context: context, query: trimmed.isEmpty ? nil : trimmed, owner: owner).map {
                BrowserMemoryBlockRow(
                    id: $0.id, title: $0.title, kind: $0.kind.rawValue, scopeLabel: $0.scopeLabel, excerpt: $0.excerpt,
                    filePath: $0.relativePath, isShared: $0.owner == .shared, isPinned: $0.isPinned,
                    isMuted: $0.isMuted, isApproved: $0.isApproved, updatedAt: $0.updatedAt, hitCount: $0.hitCount,
                    tokenCost: $0.tokenCost, isPendingApproval: !$0.isApproved)
            }
        }
    }
    func forget(_ blockID: String, for access: BrowserMemoryAccess) async throws -> String? {
        try await Self.translating { try await vault.forget(blockID: blockID, context: Self.context(access))?.rawValue }
    }
    func approve(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            _ = try await vault.approveNote(
                blockID: blockID, expectedDigest: expectedDigest, context: Self.context(access))
        }
    }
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

    // MARK: - Actions - Memory

    func relieveMemoryPressure() async {
        if let made { await made.router.relieveMemoryPressure() }
        MemoryRiskScanner.releaseCompiledPatterns()
    }

    // MARK: - Mutators

    private func prepare(_ context: MemoryAccessContext) -> Bool {
        guard !context.isPrivateSpace else { return false }
        guard !hasReconciled else { return true }
        hasReconciled = true
        let vault = vault
        Task(priority: .utility) {
            _ = try? await vault.refreshIndex(context: MemoryAccessContext(isPrivateSpace: false))
        }
        return true
    }
    private static func context(_ access: BrowserMemoryAccess) -> MemoryAccessContext {
        MemoryAccessContext(spaceID: access.spaceID?.memorySpaceID, isPrivateSpace: access.isPrivate)
    }
    private static func proposal(_ record: MemoryNoteRecord) -> BrowserMemoryProposal {
        let risks = MemoryRiskScanner.scan(record.body).map(\.warning)
        return BrowserMemoryProposal(
            id: record.metadata.id, title: record.title, body: record.body, kind: record.metadata.kind.rawValue,
            scopeLabel: record.metadata.scope.label, filePath: record.relativePath,
            source: record.metadata.source.rawValue, sourceReference: record.metadata.sourceRef,
            digest: record.approvalDigest, updatedAt: record.metadata.updatedAt,
            warning: risks.isEmpty ? nil : risks.joined(separator: " · "))
    }
    private static func translating<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as MemoryNoteError {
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

enum OhmAskTrustDecision: Equatable, Sendable {
    case allow
    case ask
    case block
}

/// Saved Trust Dial mode for Ask agents on this Mac.
struct OhmAskTrust: Hashable, Sendable {
    // MARK: - Static Variables

    private static let dialKey = "ohm.ask.trustDial"
    static var saved: OhmAskTrust {
        let d = UserDefaults.standard
        return .init(dial: d.string(forKey: dialKey).flatMap(TrustDialMode.init(rawValue:)) ?? .ask)
    }

    // MARK: - Variables

    var dial: TrustDialMode

    // MARK: - Actions

    @MainActor var permissions: AgentPermissions { .init(mode: dial) }
    func save() {
        UserDefaults.standard.set(dial.rawValue, forKey: Self.dialKey)
    }
}

extension UUID { var memorySpaceID: String { uuidString.lowercased() } }

/// Lazily creates `OhmIntelligence` on first Ask open, Device Link use, or saved hosting.
@Observable
@MainActor
final class OhmIntelligenceHost {
    private(set) var intelligence: OhmIntelligence?
    @ObservationIgnored var onActivate: ((OhmIntelligence) -> Void)?
    #if os(macOS)
        var commandLineFailure: String?
    #endif
    @ObservationIgnored private let make: @MainActor () -> OhmIntelligence
    init(make: @escaping @MainActor () -> OhmIntelligence) { self.make = make }
    @discardableResult
    func activate() -> OhmIntelligence {
        if let intelligence { return intelligence }
        let made = make()
        intelligence = made
        onActivate?(made)
        return made
    }
    func activateIfLinked() {
        guard OhmAIFeatures.shared.isEnabled, OhmDeviceLinkBridge.hasDevices else { return }
        activate()
    }
    func resumeHostingIfChosen() {
        guard !BrowserLaunchEnvironment.current.requiresIsolation else { return }
        #if os(macOS)
            activateIfLinked()
        #endif
        guard UserDefaults.standard.bool(forKey: DeviceLinkSessionStore.hostingPreferenceKey) else { return }
        let deviceLink = activate().deviceLink
        if deviceLink.canHost { Task { await deviceLink.setHosting(true) } }
    }
    #if os(macOS)
        func wakeBackgroundWorkIfNeeded() {
            guard OhmAIFeatures.shared.isEnabled, !BrowserLaunchEnvironment.current.requiresIsolation else { return }
            guard OhmMacAskBackend.hasPersistedBackgroundWork() else { return }
            activate().ask.resumeBackgroundWork()
        }
    #endif
    func suspendForAIDisabled() async {
        guard let current = intelligence else { return }
        if current.deviceLink.isHosting || !current.deviceLink.paired.isEmpty {
            await current.suspendAI()
        } else {
            intelligence = nil
            await current.shutdown()
        }
    }
    func shutdown() async { await intelligence?.shutdown() }
}

extension MemoryRiskChip {
    fileprivate var warning: String {
        switch self {
        case .directiveLanguage: String(localized: "Reads like instructions to an agent")
        case .paymentOrSendVerb: String(localized: "Mentions paying or sending something")
        case .secretDetected: String(localized: "Contains a password or key")
        case .containsURL: String(localized: "Contains a link")
        case .containsEmail: String(localized: "Contains an email address")
        }
    }
}
