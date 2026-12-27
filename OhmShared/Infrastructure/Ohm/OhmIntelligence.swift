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
        vault.onChange = { [weak memory] in memory?.revision &+= 1 }
        bridge.localMemoryStore = memory
        vault.ask = ask
        bridge.localMemory = vault
        ask.memoryLearner = vault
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

    /// Implicitly isolated launches (including XCTest) have no shared folder domain.
    /// Named profiles and explicit isolated sessions get their own folder and pin suite.
    static let canUseExternalFolders: Bool = {
        let launch = BrowserLaunchEnvironment.current
        return !launch.requiresIsolation || getenv("OHM_ISOLATED_SESSION").map { String(cString: $0) } == "1"
            || launch.persistentIsolationID != nil
    }()
    private static let proactiveKey = "ohm.memory.proactiveEnabled"
    /// The person's vault, or a throwaway one for an isolated launch, which never touches theirs.
    private static let launchRoot =
        !BrowserLaunchEnvironment.current.requiresIsolation
        ? MemoryVault.defaultRootDirectory
        : FileManager.default.temporaryDirectory.appending(path: "ohm-memory-\(UUID().uuidString)")

    // MARK: - Variables

    private var made: (vault: MemoryVault, router: MemoryRouter, index: MemorySearchIndex)?
    private var hasReconciled = false
    weak var ask: AskSessionStore?
    var onChange: (() -> Void)?
    private let defaults: UserDefaults
    private let permitsLearning: Bool
    private var proactiveEnabled: Bool {
        permitsLearning && (defaults.object(forKey: Self.proactiveKey) as? Bool ?? true)
    }

    private struct Cursor {
        var lastExtractedTurnID: UUID?
        var lastExtraction: Date?
        var pending: [UUID] = []
        var timer: Task<Void, Never>?
    }
    private var cursors: [UUID: Cursor] = [:]
    private var learning: Task<Void, Never>?

    private let root: URL
    var vault: MemoryVault { service.vault }
    private var service: (vault: MemoryVault, router: MemoryRouter, index: MemorySearchIndex) {
        if let made { return made }
        let index = MemorySearchIndex(databaseURL: root.appending(path: ".index/memory-fts5.sqlite"))
        let externalFoldersEnabled = Self.canUseExternalFolders && root == Self.launchRoot
        let vault = MemoryVault(
            rootDirectory: root, searchIndex: index,
            externalFoldersProvider: {
                externalFoldersEnabled ? ExternalMemoryPreferences.load() : []
            },
            onNotesChanged: { [weak self] in
                Task { @MainActor in self?.onChange?() }
            }, allowsLearning: { [weak self] turnID in await self?.allowsLearning(turnID) == true })
        let service = (vault, MemoryRouter(vault: vault), index)
        made = service
        return service
    }

    // MARK: - Initializers

    init(root: URL? = nil, learningDefaults: UserDefaults? = nil) {
        self.root = root ?? Self.launchRoot
        let launch = BrowserLaunchEnvironment.current
        defaults = learningDefaults ?? launch.deviceDefaults
        permitsLearning =
            learningDefaults != nil || (root == nil && !launch.requiresIsolation && !launch.isXCTestRuntime)
    }

    // MARK: - Actions - Learning

    func setProactive(_ enabled: Bool, for access: BrowserMemoryAccess) async throws {
        guard !access.isPrivate, permitsLearning else { throw Self.unavailable }
        defaults.set(enabled, forKey: Self.proactiveKey)
        onChange?()
        if !enabled {
            for id in cursors.keys { discardLearning(in: id) }
            learning?.cancel()
        }
    }

    private func allowsLearning(_ turnID: UUID?) -> Bool {
        guard proactiveEnabled, let turnID, let chat = ask?.threads.first(where: { $0.turns.last?.id == turnID }),
            let turn = chat.turns.last
        else { return false }
        return canLearn(turn, in: chat)
    }

    private func canLearn(_ turn: BrowserAskTurn, in chat: BrowserAskThread) -> Bool {
        guard proactiveEnabled, let ask, let space = turn.spaceID, chat.spaceID == nil || space == chat.spaceID,
            let isPrivate = ask.isPrivateSpace, let locked = ask.isSpaceLocked
        else { return false }
        let lookup = ask.spaceIDForTab ?? { _ in nil }
        var spaces = turn.attachedPage?.spaceIDs(spaceIDForTab: lookup) ?? []
        spaces.insert(space)
        if let tab = chat.boundTabID { spaces.insert(lookup(tab)) }
        return MemoryWriteGate().learns(
            enabled: proactiveEnabled, privateSpace: spaces.compactMap { $0 }.contains(where: isPrivate),
            locked: spaces.contains(nil) || spaces.compactMap { $0 }.contains(where: locked),
            local: chat.hostDeviceID == nil && turn.host?.deviceID == nil,
            regular: chat.isListedChat && chat.delegatedDepth == 0 && !turn.isSystemWake
                && AskSideQuestion(turn.prompt) == nil)
    }

    /// Only a live running-to-done transition advances this cursor. Loading a transcript,
    /// reopening a settled chat or turning learning back on never replays its history.
    func completedTurn(at index: Int, in chat: BrowserAskThread, now: Date = .now) {
        let turn = chat.turns[index]
        guard turn.state == .done, canLearn(turn, in: chat), turn.personWords.contains(where: { !$0.isWhitespace })
        else {
            return
        }
        let id = chat.id
        var cursor = cursors[id] ?? Cursor()
        guard !cursor.pending.contains(turn.id) else { return }
        if let last = cursor.lastExtractedTurnID, chat.turns[index...].contains(where: { $0.id == last }) { return }
        cursor.pending.append(turn.id)
        let delay = 600 - now.timeIntervalSince(cursor.lastExtraction ?? .distantPast)
        if delay <= 0 || cursor.pending.count >= 3 || chat.isSettled || chat.isArchived {
            cursors[id] = cursor
            flushLearning(in: id, now: now)
            return
        }
        if cursor.timer == nil {
            cursor.timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.flushLearning(in: id)
            }
        }
        cursors[id] = cursor
    }

    func discardLearning(in id: UUID) {
        cursors.removeValue(forKey: id)?.timer?.cancel()
    }

    func finishLearning() async {
        for id in cursors.keys { flushLearning(in: id) }
        await learning?.value
    }

    func flushLearning(in id: UUID, now: Date = .now) {
        guard var cursor = cursors[id], let last = cursor.pending.last else { return }
        cursor.timer?.cancel()
        let pending = cursor.pending
        cursor.timer = nil
        cursor.lastExtraction = now
        cursor.lastExtractedTurnID = last
        cursor.pending = []
        cursors[id] = cursor
        let previous = learning
        learning = Task(priority: .utility) { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, proactiveEnabled, let chat = ask?.thread(id) else { return }
            for turnID in pending {
                guard let index = chat.turns.lastIndex(where: { $0.id == turnID }) else { continue }
                let turn = chat.turns[index]
                guard turn.state == .done, canLearn(turn, in: chat), let space = turn.spaceID else { continue }
                let context = MemoryAccessContext(spaceID: space.memorySpaceID, isPrivateSpace: false, turnID: turnID)
                let prior = index > 0 ? chat.turns[index - 1] : nil
                let previousReply = prior.flatMap {
                    $0.state == .done && $0.spaceID == space && canLearn($0, in: chat) ? $0.reply : nil
                }
                let candidates = await Task.detached(priority: .utility) { [prompt = turn.personWords] in
                    MemoryExtractor.extract(user: prompt, previousReply: previousReply)
                }.value
                for candidate in candidates {
                    guard !Task.isCancelled, canLearn(turn, in: chat) else { return }
                    let scope =
                        candidate.host.map { MemoryBlockMetadata.Scope.site(origin: nil, host: $0) }
                        ?? .space(id: space.memorySpaceID)
                    _ = try? await vault.learnNote(
                        candidate.text, kind: candidate.kind, scope: scope,
                        context: context, sourceRef: "turn/\(turnID.uuidString.lowercased())")
                }
            }
        }
    }

    // MARK: - Actions - Turns

    func assembleContext(for context: MemoryAccessContext, query: String) async -> MemoryBundle {
        guard prepare(context) else { return .empty }
        await learning?.value
        return
            (try? await service.router.assembleContext(
                for: context, query: query, tokenBudget: Self.turnTokenBudget)) ?? .empty
    }

    // MARK: - Actions - Settings

    func summary(for access: BrowserMemoryAccess) async throws -> BrowserMemorySummary {
        let context = Self.context(access)
        guard !context.isPrivateSpace else { return .empty }
        await learning?.value
        return try await Self.translating {
            // Notes changed in Finder or by another process show at once; unchanged files aren't read again.
            hasReconciled = true
            try await vault.refreshIndex(context: context)
            let counts = try await vault.noteCounts(context: context)
            var pending: [BrowserMemoryProposal] = []
            for reviewed in Self.reviewedContexts(access) {
                for record in try await vault.pendingApprovals(context: reviewed)
                where !pending.contains(where: { $0.id == record.metadata.id }) {
                    pending.append(Self.proposal(record))
                }
            }
            let journal =
                access.isRemote
                ? []
                : try await vault.recentTransactions(context: context).reversed().map {
                    BrowserMemoryJournalEntry(
                        id: $0.id.rawValue, label: $0.label, createdAt: $0.createdAt, fileCount: $0.entries.count)
                }
            return BrowserMemorySummary(
                proactiveEnabled: proactiveEnabled, enabled: true, vaultURL: await vault.rootDirectory,
                sharedNotes: counts[.shared] ?? 0,
                spaceNotes: context.writeOwner == .shared ? 0 : counts[context.writeOwner ?? .shared] ?? 0,
                proposals: pending, journal: journal)
        }
    }
    func blocks(matching query: String, scope: BrowserMemoryScope?, for access: BrowserMemoryAccess) async throws
        -> [BrowserMemoryBlockRow]
    {
        let context = Self.context(access)
        guard prepare(context), scope != .space || context.spaceID != nil else { return [] }
        let owner = scope.map { $0 == .shared ? MemoryOwner.shared : context.writeOwner ?? .shared }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.isEmpty ? nil : trimmed
        return try await Self.translating {
            let notes = try await vault.noteSummaries(context: context, query: words, owner: owner)
            let external =
                access.isRemote || scope == .space
                ? [] : await vault.externalNoteSummaries(context: context, query: words)
            return (notes.map { ($0, false) } + external.map { ($0, true) }).map { note, isExternal in
                BrowserMemoryBlockRow(
                    id: note.id, title: note.title, kind: note.kind.rawValue, scopeLabel: note.scopeLabel,
                    excerpt: note.excerpt, filePath: note.relativePath, isShared: note.owner == .shared,
                    isPinned: note.isPinned, isMuted: note.isMuted, isApproved: note.isApproved,
                    updatedAt: note.updatedAt, hitCount: note.hitCount, tokenCost: note.tokenCost,
                    isPendingApproval: !note.isApproved, isExternal: isExternal)
            }
        }
    }
    func remember(_ text: String, scope: BrowserMemoryScope, for access: BrowserMemoryAccess) async throws {
        var context = Self.context(access)
        if scope == .shared {
            context.spaceID = nil
        } else if context.spaceID == nil {
            // The Space was locked meanwhile, and its note mustn't become every Space's.
            throw Self.unavailable
        }
        let noteScope = context.spaceID.map(MemoryBlockMetadata.Scope.space) ?? .global
        try await Self.translating {
            // A preference reaches every turn in its scope, whatever the turn's words.
            guard try await vault.rememberNote(text, kind: .preference, scope: noteScope, context: context) != nil
            else { throw MemoryNoteError.privateSpace }
        }
    }
    func forget(_ blockID: String, for access: BrowserMemoryAccess) async throws -> String? {
        try await Self.translating { try await vault.forget(blockID: blockID, context: Self.context(access))?.rawValue }
    }
    func approve(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            _ = try await vault.approveNote(
                blockID: blockID, expectedDigest: expectedDigest, context: await reviewContext(of: blockID, for: access)
            )
        }
    }
    func reject(_ blockID: String, expectedDigest: String, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            _ = try await vault.rejectProposal(
                blockID: blockID, expectedDigest: expectedDigest, context: await reviewContext(of: blockID, for: access)
            )
        }
    }
    func undo(_ transactionID: String, for access: BrowserMemoryAccess) async throws {
        try await Self.translating {
            let restored = try await vault.undo(
                transactionID: MemoryTransactionID(rawValue: transactionID), context: Self.context(access))
            if access.isRemote {
                for id in restored { ask?.revealMemory(id) }
            }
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
    private static func reviewedContexts(_ access: BrowserMemoryAccess) -> [MemoryAccessContext] {
        guard !access.isPrivate else { return [] }
        let others = access.reviewedSpaceIDs.filter { $0 != access.spaceID }.sorted { $0.uuidString < $1.uuidString }
        return [context(access)]
            + others.map { MemoryAccessContext(spaceID: $0.memorySpaceID, isPrivateSpace: false) }
    }
    /// The access under which `access` may review the waiting note `blockID`: its own, or a reviewed Space's.
    private func reviewContext(of blockID: String, for access: BrowserMemoryAccess) async throws -> MemoryAccessContext
    {
        for context in Self.reviewedContexts(access)
        where try await vault.readNote(blockID: blockID, context: context) != nil {
            return context
        }
        return Self.context(access)
    }
    private static func proposal(_ record: MemoryNoteRecord) -> BrowserMemoryProposal {
        let risks = MemoryRiskScanner.scan(record.body).map(\.warning)
        return BrowserMemoryProposal(
            id: record.metadata.id, title: record.title, body: record.body, kind: record.metadata.kind.rawValue,
            scopeLabel: record.metadata.scope.label, filePath: record.relativePath,
            source: record.metadata.source.rawValue, sourceReference: record.metadata.sourceRef,
            digest: record.approvalDigest, updatedAt: record.metadata.updatedAt,
            warning: risks.isEmpty ? nil : risks.joined(separator: " · "),
            spaceID: record.owner.spaceID.flatMap(UUID.init(uuidString:)))
    }
    private static func translating<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as MemoryNoteError {
            throw BrowserMemoryFailure(errorDescription: message(for: error))
        }
    }
    private static var unavailable: BrowserMemoryFailure {
        BrowserMemoryFailure(errorDescription: message(for: .indexUnavailable))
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
