import Foundation
import ImageIO
import LocalAuthentication
import Observation
import OhmCore
import OhmDeviceLink
import UniformTypeIdentifiers

#if os(macOS)
    import OhmAgentRuntime
#endif

// MARK: - Types

/// Allows a local Ask backend to report on-demand availability without eagerly touching system models.
protocol LocalAskAvailabilityChecking: AnyObject {
    @MainActor var isAvailableLocally: Bool { get }
}

/// What a paired Mac last offered, the model last chosen there, and what it still has to hear.
struct AskMacModels: Codable, Sendable {
    var snapshot: RemoteProviderSettingsSnapshot?
    var providerID: String?
    var modelID: String?
    var effortID: String?
    var changes: [UUID: ChatChange]?
    var spaceIDs: [UUID]?
    var folders: [String: Date]?
    var entries: [ChatFolder]?
    var hostLoad: DeviceHostLoad?
}

enum AskAnswerDelivery: Equatable {
    /// The owner of this device is being asked who they are, before a yes that signs in on a paired Mac.
    case confirming
    case sending
    case failed
    case authFailed(String)
}

/// Where a chat was last shown on Mac so notifications reopen it in the same place.
enum AskSurfacePlacement: Equatable {
    case tab
    case sidebar
}

/// How reading a chat's turns from its Mac went.
enum AskTurnsLoad {
    /// They are here, or came now.
    case loaded
    /// The Mac was asked and gave none.
    case failed
    /// The Mac can't be reached.
    case unavailable
}

/// What a chat's next prompt carries, the same in every field that shows the chat. Never saved.
struct AskComposer: Equatable {
    var draft = ""
    var page: BrowserAskPageContext?
    var tabs: [UUID] = []
    var quotes: [ChatQuote] = []
    var elements: [BrowserAskElement] = []
    var errors: BrowserAskPageErrors?
    var files: [BrowserAskAttachment] = []
    var omitsPage = false
    var takenOut = BrowserAskTakenOut()

    /// Whether it holds nothing the person wrote or added.
    var isEmpty: Bool {
        draft.allSatisfy(\.isWhitespace) && page == nil && tabs.isEmpty && quotes.isEmpty && elements.isEmpty
            && errors == nil && files.isEmpty
    }

    /// Whether the person wrote and added nothing. A whole page goes along by itself.
    var isUntouched: Bool {
        guard draft.isEmpty else { return false }
        var rest = self
        if rest.page?.selection == nil { rest.page = nil }
        return rest.isEmpty
    }
}

/// The model a message field named last for one choice of agent and model, for the next time it shows before the agents
/// are found.
struct AskModelLabel: Codable, Equatable {
    let providerID: String?
    let symbol: String
    let title: String
}

/// Where the person reads in a chat that they scrolled up in.
struct AskReadingPlace: Equatable {
    let turnID: UUID
    /// The turn's place among all of the chat's.
    let index: Int
    /// How far into the turn the top of the view is, as a part of its height, which the width of the chat changes.
    let depth: CGFloat
}

/// What a chat's message field held before a sent prompt took its place there.
struct BrowserAskComposerBackup: Equatable {
    fileprivate let composer: AskComposer

    var draft: String { composer.draft }
}

struct AskOffer {
    var suggestion: String?
    var commands: [HarnessCommand] = []
}

struct AskThreadIndex: Codable, Sendable {
    var version = 1
    var threads: [AskThreadSummary]
}

/// Shell-visible summary of a thread. Equality ignores streaming reply, reasoning, and step output
/// so shell chrome only invalidates when metadata, membership, order, or lifecycle state changes.
struct AskShellThreadSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let hostDeviceID: UUID?
    let remoteSessionID: UUID?
    let providerID: String?
    let lastTurnProviderID: String?
    let spaceID: UUID?
    let boundTabID: UUID?
    let isRunning: Bool
    let isSettled: Bool
    let isArchived: Bool
    let isPinned: Bool
    let hasUnread: Bool
    let hasTurns: Bool
    let hasPendingSecretPrompt: Bool
    let isReconnecting: Bool
    let leaseHeldByUser: Bool
    let lifecycleState: BrowserAskLifecycleState
    let canSettle: Bool
    let updatedAt: Date
    let lastTurnState: BrowserAskTurnState?
    let hasPendingBackgroundWork: Bool
    let waitingSince: Date?
    let hasChildPendingApproval: Bool
    let activeSubagentCount: Int
    let totalSubagentCount: Int
    let touchedSpaceIDs: Set<UUID?>
}

/// Ohm's Ask: its threads and their turns, the agents and models it can ask,
/// and the Macs that run it. Stores a lightweight `index.json` plus per-thread
/// `threads/<uuid>.json` files, hydrating full turns lazily within a bounded LRU pool.
@Observable
@MainActor
final class AskSessionStore {
    // MARK: - Static Variables

    #if os(macOS)
        private static let maxHydratedThreads = 8
    #else
        private static let maxHydratedThreads = 3
    #endif
    private static let deltaBatchInterval: Duration = .milliseconds(90)
    private static let agentTabLife: Duration = .seconds(15 * 60)
    private static let stepsSaveDelay: Duration = .seconds(1)
    private static let prewarmDebounce: Duration = .milliseconds(150)
    private static let remoteProgressInterval: Duration = .seconds(1)
    private static let remoteProgressLimit = 12
    private static let newDraftKey = "new"
    private static let modelLabelsKey = "ohm.ask.modelLabels"
    private static let modelEffortsKey = "ohm.ask.modelEfforts"
    static let autoOffloadDefaultsKey = "ohm.ask.autoOffloadWhenBusy"
    static let remoteRetryDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(30), .seconds(60)]
    static let reconnectDelays: [Duration] = [.seconds(1), .seconds(4), .seconds(10)]
    private static let listedHostName = hostName()

    // MARK: - Variables

    /// Lets what runs outside of a turn know that the app quits, before its processes end.
    @ObservationIgnored var onQuit: (() -> Void)?
    @ObservationIgnored var sendChat: ((ChatMoveRequest) async -> ChatMoveAnswer)?
    var moves: [UUID: Move] = [:]
    @ObservationIgnored var onTurnEvent: ((UUID, UUID, BrowserAskEvent) -> Void)?
    @ObservationIgnored var isPrivateSpace: ((UUID) -> Bool)?
    @ObservationIgnored var isSpaceLocked: ((UUID) -> Bool)?
    @ObservationIgnored var localHostLoadProvider: (() -> DeviceHostLoad)?
    /// How short of memory this Mac is now.
    @ObservationIgnored var memoryPressure: () -> DeviceMemoryPressure = { .normal }
    /// The limits other devices sent along with the chats they asked for here.
    @ObservationIgnored var askedCompactLimits: [UUID: AskCompactionLimit] = [:]
    @ObservationIgnored var spaceIDForTab: ((UUID) -> UUID?)?
    @ObservationIgnored var homeSpaceID: ((UUID?) -> UUID?)?
    @ObservationIgnored var followed: (macs: [UUID], task: Task<Void, Never>)?
    @ObservationIgnored var openLink: ((URL, BrowserAskReadPage?) -> Bool)?
    @ObservationIgnored weak var memoryLearner: OhmLocalMemoryBackend?
    @ObservationIgnored var onThreadOver: ((UUID) -> Void)?

    @ObservationIgnored private var _threads: [BrowserAskThread] = []
    /// Incremented only when the ordered list of `AskShellThreadSummary` values changes; never on streaming text deltas.
    private var shellStatusVersion: UInt64 = 0
    @ObservationIgnored private var lastShellStatusSnapshot: [AskShellThreadSummary] = []
    /// O(1) lookup caches maintained whenever `_threads` order, membership, parent links, or archive flags change.
    @ObservationIgnored private var threadIndexByID: [UUID: Int] = [:]
    @ObservationIgnored private var childrenByParentID: [UUID: [Int]] = [:]
    @ObservationIgnored private var indexesDirty = true
    /// Per-thread streaming content signal for structural turn changes (steps, reasoning, output, state).
    @ObservationIgnored private var contentSignals: [UUID: ThreadContentSignal] = [:]
    /// Per-thread streaming text signal so reply deltas only wake the pace leaf buffer.
    @ObservationIgnored private var textSignals: [UUID: ThreadContentSignal] = [:]
    @ObservationIgnored var threadsNewsPause: Duration = .seconds(1)
    @ObservationIgnored private var threadsNews: Task<Void, Never>?

    @Observable
    final class ThreadContentSignal {
        var revision: UInt64 = 0
    }

    /// Every thread, most recently used first. Cold threads hold a lightweight summary stub until opened.
    var threads: [BrowserAskThread] {
        get {
            access(keyPath: \.threads)
            return _threads
        }
        set {
            mutateThreads { $0 = newValue }
        }
    }

    /// Reads the current thread list without registering a SwiftUI observation dependency on `\.threads`.
    var threadsSnapshot: [BrowserAskThread] { _threads }

    /// Batches mutations to `_threads` so shell summaries are rebuilt once after all changes complete.
    func mutateThreads(_ body: (inout [BrowserAskThread]) -> Void) {
        withMutation(keyPath: \.threads) {
            body(&_threads)
        }
        indexesDirty = true
        syncShellStatusIfChanged()
    }

    private func ensureThreadIndexes() {
        guard indexesDirty else { return }
        var byID: [UUID: Int] = [:]
        byID.reserveCapacity(_threads.count)
        var byParent: [UUID: [Int]] = [:]
        for index in _threads.indices {
            let thread = _threads[index]
            byID[thread.id] = index
            if let parentID = thread.parentThreadID, !thread.isArchived {
                byParent[parentID, default: []].append(index)
            }
        }
        threadIndexByID = byID
        childrenByParentID = byParent
        indexesDirty = false
    }

    private static func signal(for id: UUID, in signals: inout [UUID: ThreadContentSignal]) -> ThreadContentSignal {
        if let existing = signals[id] { return existing }
        let created = ThreadContentSignal()
        signals[id] = created
        return created
    }

    /// Subscribes the caller to structural streaming changes for `id` only, leaving other threads and sidebars quiet.
    func observeContent(of id: UUID) {
        _ = Self.signal(for: id, in: &contentSignals).revision
    }

    /// Subscribes the caller to streaming reply text deltas for `id` only.
    @discardableResult
    func observeText(of id: UUID) -> UInt64 {
        Self.signal(for: id, in: &textSignals).revision
    }

    /// Tells whoever lists the chats of what is being written in them, once in a while and not with every word.
    private func tellThreadsSoon() {
        guard threadsNews == nil else { return }
        threadsNews = Task { [weak self, threadsNewsPause] in
            try? await Task.sleep(for: threadsNewsPause)
            guard let self else { return }
            threadsNews = nil
            syncShellStatusIfChanged()
            withMutation(keyPath: \.threads) {}
        }
    }

    func signalContentChanged(for id: UUID) {
        contentSignals[id]?.revision &+= 1
    }

    private func signalTextChanged(for id: UUID) {
        textSignals[id]?.revision &+= 1
    }
    private(set) var previewTabIDs: [UUID: [UUID]] = [:]
    var shown: [UUID: Shown] = [:]
    @ObservationIgnored var chatsBesideTabs: [UUID: UUID] = [:]
    /// Where the person left each chat they aren't at the end of, for the sidebar and the Ask tab alike.
    @ObservationIgnored var readingPlaces: [UUID: AskReadingPlace] = [:]
    @ObservationIgnored private var modelLabels: [String: AskModelLabel] =
        UserDefaults.standard.data(forKey: modelLabelsKey)
        .flatMap { try? JSONDecoder().decode([String: AskModelLabel].self, from: $0) } ?? [:]
    /// The effort each model was last given, by its Mac, provider and ID.
    var modelEfforts = UserDefaults.standard.dictionary(forKey: modelEffortsKey) as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(modelEfforts, forKey: Self.modelEffortsKey) }
    }
    var composers: [UUID?: AskComposer] = [:]
    private var offers: [UUID: AskOffer] = [:]
    /// The message field a sent prompt was last put back in, as it was left then, and what the prompt took the place of.
    @ObservationIgnored private var lastEdit: (id: UUID, composer: AskComposer, displaced: BrowserAskComposerBackup?)?
    private(set) var providers: [BrowserAskProvider] = []
    var macModels: [UUID: AskMacModels] = [:]
    private var remoteRefreshes: [UUID: (task: Task<Void, Never>, isForced: Bool)] = [:]
    var refreshingRemoteHosts: Set<UUID> { Set(remoteRefreshes.keys) }
    private(set) var silentRemoteHosts: Set<UUID> = []
    private(set) var requestingAccessHostIDs: Set<UUID> = []
    private(set) var isRefreshingProviders = false
    private(set) var hasFoundProviders = false
    var defaultProviderID: String?
    var defaultModelID: String?
    var defaultEffortID: String?
    private(set) var localSnapshot: RemoteProviderSettingsSnapshot?
    private(set) var pendingSecretPrompts: [UUID: BrowserAskSecretPrompt] = [:]
    @ObservationIgnored var answerSecretPrompt:
        ((_ requestID: UUID, _ values: [String: String], _ approved: Bool) -> Void)?

    var trust = OhmAskTrust.saved {
        didSet {
            trust.save()
            guard trust.dial != oldValue.dial else { return }
            trustDialChanged?(!isTakingPermissions)
            stopFreeAgents()
        }
    }

    var permissions: AskPermissions {
        get { AskPermissions(dial: trust.dial, editsFiles: trust.dial != .look) }
        set {
            if trust.dial != newValue.dial { trust.dial = newValue.dial }
        }
    }

    var shownMacID = UserDefaults.standard.string(forKey: "ohm.ask.shownMac").flatMap(UUID.init(uuidString:)) {
        didSet { UserDefaults.standard.set(shownMacID?.uuidString, forKey: "ohm.ask.shownMac") }
    }
    var shownFolder = UserDefaults.standard.string(forKey: "ohm.ask.shownFolder") {
        didSet { UserDefaults.standard.set(shownFolder, forKey: "ohm.ask.shownFolder") }
    }
    @ObservationIgnored var trustDialChanged: ((_ isHere: Bool) -> Void)?
    var runsLocally: Bool {
        if let checking = local as? any LocalAskAvailabilityChecking {
            return checking.isAvailableLocally
        }
        return local != nil
    }
    func localHostLoad(excludingTurnID: UUID? = nil) -> DeviceHostLoad {
        let pendingLocal = orchestration.reservedLocalDelegations
        if var provided = localHostLoadProvider?() {
            provided.activeTurns = max(0, provided.activeTurns + pendingLocal)
            return provided
        }
        let activeLocalTurns = _threads.count {
            $0.hostDeviceID == nil && $0.isRunning && $0.runningTurn?.id != excludingTurnID
        }
        return AskConcurrencyBudget.hostLoad(
            activeTurns: activeLocalTurns + pendingLocal, pressure: memoryPressure())
    }

    var localHostDisplayName: String { Self.hostName() }
    #if os(macOS)
        var scheduledTaskStore: OhmScheduledTaskStore? { local?.liveScheduledTaskStore }
        /// Takes up what a quit left undone. The turns it cut short are noted first, so the wakes of the jobs and
        /// watches restored next wait for them.
        func resumeBackgroundWork() {
            resumeInterruptedTurns()
            local?.resumeBackgroundWork()
        }
    #endif
    var hostAccessGrantCommand: String {
        let escaped = localHostDisplayName.replacingOccurrences(of: "'", with: "'\\''")
        return "ohm devices access '\(escaped)' ask"
    }

    @ObservationIgnored var localHostIdentity: (name: String, symbol: String)?

    var hosts: [BrowserAskHost] {
        #if os(macOS)
            let defaultName = Self.listedHostName
            let defaultSymbol =
                defaultName.localizedCaseInsensitiveContains("book") ? "laptopcomputer" : "desktopcomputer"
        #else
            let defaultName = String(localized: "This Device")
            let defaultSymbol = "iphone"
        #endif
        let localName = localHostIdentity?.name ?? defaultName
        let localSymbol = localHostIdentity?.symbol ?? defaultSymbol
        let localHosts =
            runsLocally
            ? [
                BrowserAskHost(
                    id: nil, name: localName, symbol: localSymbol, isReachable: true,
                    load: localHostLoad())
            ] : []
        return localHosts
            + deviceLink.pairedMacs.map {
                BrowserAskHost(
                    id: $0.id, name: $0.name, symbol: $0.symbol, isReachable: $0.isReachable,
                    access: $0.access,
                    load: macModels[$0.id]?.hostLoad ?? macModels[$0.id]?.snapshot?.hostLoad)
            }
    }

    @ObservationIgnored private let local: (any BrowserAskBackend)?
    @ObservationIgnored let remote: any BrowserAskBackend
    @ObservationIgnored let deviceLink: DeviceLinkSessionStore
    @ObservationIgnored private let archive: OhmLocalArchive<[BrowserAskThread]>
    @ObservationIgnored private let indexArchive: OhmLocalArchive<AskThreadIndex>
    @ObservationIgnored private let threadsDirectory: URL
    @ObservationIgnored private let draftsArchive: OhmLocalArchive<[String: String]>
    @ObservationIgnored private let draftAttachmentsArchive: OhmLocalArchive<[String: [BrowserAskAttachment]]>
    @ObservationIgnored private var persistedDrafts: [String: String] = [:]
    @ObservationIgnored private var persistedDraftAttachments: [String: [BrowserAskAttachment]] = [:]
    @ObservationIgnored private var draftsDirty = false
    @ObservationIgnored private var draftAttachmentsDirty = false
    @ObservationIgnored private let works: AskStepWorkArchive
    @ObservationIgnored let files: AskFileCache
    @ObservationIgnored var sites: OrbitAskSites?
    @ObservationIgnored private let macArchive: OhmLocalArchive<[UUID: AskMacModels]>
    @ObservationIgnored let lastFolders: AskLastFolders
    var folders: [String: ChatFolder] = [:]
    @ObservationIgnored var resolvedPaths: [String: String] = [:]
    @ObservationIgnored var readFolder: ((String) async -> ChatFolder)?
    @ObservationIgnored let folderArchive: OhmLocalArchive<[String: ChatFolderSettings]>
    @ObservationIgnored private var concealed: [UUID: [Int: BrowserAskMemoryReceipt]] = [:]
    @ObservationIgnored private var isTakingPermissions = false
    @ObservationIgnored private var workingFreely: Set<UUID> = []
    @ObservationIgnored private var askedElsewhere: Set<UUID> = []
    @ObservationIgnored private var titleTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var stepsSave: Task<Void, Never>?
    @ObservationIgnored private let reconnectDelays: [Duration]
    @ObservationIgnored private let authenticator: any BrowserDeviceAuthenticating
    @ObservationIgnored var running: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var offloadedSessions: [UUID: UUID] = [:]
    @ObservationIgnored var orchestration = OrchestrationState()
    @ObservationIgnored private var _backgroundWorkRevision: Int = 0
    var backgroundWorkRevision: Int {
        get {
            access(keyPath: \.backgroundWorkRevision)
            return _backgroundWorkRevision
        }
        set {
            withMutation(keyPath: \.backgroundWorkRevision) {
                _backgroundWorkRevision = newValue
            }
            syncShellStatusIfChanged()
        }
    }
    @ObservationIgnored var pendingBackgroundTasksByThread: [UUID: [AskPendingBackgroundTask]] = [:]
    @ObservationIgnored var wakeCoalesceDelay: Duration = .milliseconds(80)
    /// How long a task on another Mac is looked for again before the chat that waits for it hears that it can't be.
    @ObservationIgnored var delegatedRetryDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(5)]
    @ObservationIgnored var macGenerations: [UUID: Int] = [:]
    @ObservationIgnored var macSyncs: [UUID: Task<Bool, Never>] = [:]
    @ObservationIgnored private var providerRefreshGeneration = 0
    @ObservationIgnored private var providerRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var activeDeltaBatchers: [UUID: AskDeltaBatcher] = [:]
    @ObservationIgnored private var clearedWorkspaces: Set<UUID> = []
    @ObservationIgnored private var leaseGates: [UUID: OhmHandLeaseGate] = [:]
    @ObservationIgnored private var lastPlacementByThreadID: [UUID: AskSurfacePlacement] = [:]
    @ObservationIgnored private var lastSurfacePlacement: AskSurfacePlacement?
    private var viewedThreadBySurface: [UUID: UUID] = [:]
    private var viewedThreadsByDevice: [UUID: (sessions: Set<UUID>, expires: Date)] = [:]
    var isPersonHere = true {
        didSet {
            guard oldValue != isPersonHere else { return }
            if isPersonHere { for id in Set(viewedThreadBySurface.values) { markRead(id) } }
            deviceLink.bridge.publishPresence()
        }
    }
    var notificationDestination: AgentNotificationDestination?
    var notificationWindowID: UUID?
    var routingHosts: Set<UUID> = []
    var heardMacs: Set<UUID> = []
    var requestedChatID: UUID?
    @ObservationIgnored private var reservedDraft: (threadID: UUID, spaceID: UUID?)?
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?
    private(set) var answerDeliveries: [UUID: AskAnswerDelivery] = [:]
    var activeTakeover: AskTakeoverRequest?
    @ObservationIgnored let takeover: AskTakeoverController

    // Lazy persistence and bounded LRU state (all observation-ignored except `hydratingThreadIDs`).
    nonisolated private static var archiveQueue: DispatchQueue { OhmLocalArchiveQueue.queue }
    private var archiveQueue: DispatchQueue { OhmLocalArchiveQueue.queue }
    @ObservationIgnored let threadArchiveCoordinator = AskThreadArchive()
    /// Thread IDs currently hydrating from disk off the main actor.
    var hydratingThreadIDs: Set<UUID> { threadArchiveCoordinator.hydratingThreadIDs }
    struct RemoteTurnFetchKey: Hashable, Sendable {
        let hostDeviceID: UUID
        let sessionID: UUID
        let targetVersion: String?
    }

    final class InFlightRemoteTurnFetch {
        let token: UUID
        let fetchGen: Int
        let task: Task<[BrowserAskTurn], Error>
        var didApply = false

        init(token: UUID, fetchGen: Int, task: Task<[BrowserAskTurn], Error>) {
            self.token = token
            self.fetchGen = fetchGen
            self.task = task
        }
    }

    @ObservationIgnored var staleRemoteVersions: [UUID: String] = [:]
    @ObservationIgnored var remoteTurnFetchGenerations: [UUID: Int] = [:]
    @ObservationIgnored var inFlightRemoteTurnFetches: [RemoteTurnFetchKey: InFlightRemoteTurnFetch] = [:]
    @ObservationIgnored var folderAvailability: [String: Bool] = [:]
    @ObservationIgnored private var pendingFolderChecks: Set<String> = []
    @ObservationIgnored private var dirtyThreadIDs: Set<UUID> = []
    @ObservationIgnored private var deletedThreadIDs: Set<UUID> = []
    @ObservationIgnored private var persistedThreadIDs: Set<UUID> = []
    @ObservationIgnored private var threadEditVersion: [UUID: UInt64] = [:]
    @ObservationIgnored private var queuedThreadVersion: [UUID: UInt64] = [:]
    @ObservationIgnored private var persistedThreadVersion: [UUID: UInt64] = [:]
    @ObservationIgnored private var indexDirty = false
    @ObservationIgnored private var indexEditVersion: UInt64 = 0
    @ObservationIgnored private var queuedIndexVersion: UInt64?
    @ObservationIgnored private var persistedIndexVersion: UInt64?
    @ObservationIgnored private(set) var lastArchiveError: String?
    @ObservationIgnored private var hydratedOrder: [UUID] = []
    @ObservationIgnored private var cancellationGeneration: [UUID: UInt64] = [:]

    /// The turns of this Mac a restart can go on with. Nil on a device that runs no agents.
    @ObservationIgnored let restartLedger: AskRestartLedger?
    /// The chats whose turn waits to go on after a restart, in order.
    @ObservationIgnored var pendingRestarts: [UUID] = []
    /// Whether Ask was put away for a quit, when no wake may start a turn any more.
    @ObservationIgnored var isSuspended = false
    /// The turns that went on by themselves after a restart, of which only a few run at once.
    @ObservationIgnored var restartedTurns: Set<UUID> = []
    @ObservationIgnored var restartedAt = Date.distantPast
    /// Waits for the windows, Spaces and agents to be there. Nil once they are.
    @ObservationIgnored var restartSettling: Task<Void, Never>?
    @ObservationIgnored var restartSettleDelay: Duration = .milliseconds(200)
    @ObservationIgnored var allowsRestartResume: () -> Bool = {
        OhmAIFeatures.shared.isEnabled && !BrowserLaunchEnvironment.current.requiresIsolation
            && UserDefaults.standard.object(forKey: AskRestartLedger.autoResumeDefaultsKey) as? Bool ?? true
    }

    // MARK: - Initializers

    init(
        local: (any BrowserAskBackend)?, remote: any BrowserAskBackend, deviceLink: DeviceLinkSessionStore,
        archive: OhmLocalArchive<[BrowserAskThread]> = OhmLocalArchive("Ask", "threads.json"),
        lastFolders: AskLastFolders = .shared,
        reconnectDelays: [Duration] = AskSessionStore.reconnectDelays,
        authenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    ) {
        self.local = local
        self.remote = remote
        self.deviceLink = deviceLink
        takeover = AskTakeoverController(bridge: deviceLink.bridge)
        self.archive = archive
        self.lastFolders = lastFolders
        self.reconnectDelays = reconnectDelays
        self.authenticator = authenticator
        let folder = archive.url.deletingLastPathComponent()
        let isStandard = archive.url.lastPathComponent == "threads.json"
        let stem = archive.url.deletingPathExtension().lastPathComponent
        indexArchive = OhmLocalArchive(url: folder.appending(path: isStandard ? "index.json" : "\(stem).index.json"))
        threadsDirectory = folder.appending(
            path: isStandard ? "threads" : "\(stem).threads", directoryHint: .isDirectory)
        draftsArchive = OhmLocalArchive(url: folder.appending(path: "drafts.json"))
        draftAttachmentsArchive = OhmLocalArchive(url: folder.appending(path: "draft-attachments.json"))
        macArchive = OhmLocalArchive(url: folder.appending(path: "mac-models.json"))
        works = AskStepWorkArchive(folder: folder.appending(path: "Work"))
        files = AskFileCache(folder: OhmLocalArchive<Data>(url: folder.appending(path: "Files")).cachesURL)
        folderArchive = OhmLocalArchive(url: folder.appending(path: "folders.json"))
        let ledgerName = isStandard ? "restart-recovery.json" : "\(stem).restart-recovery.json"
        restartLedger = local.map { _ in AskRestartLedger(storeURL: folder.appending(path: ledgerName)) }
        _ = OrbitGeneralSettingsPane.migrateWorkingShelfPreference()

        macModels = macArchive.read() ?? [:]
        folders = (folderArchive.read() ?? [:]).reduce(into: [:]) {
            $0[$1.key] = ChatFolder(path: $1.key, settings: $1.value)
        }
        for (rawKey, text) in draftsArchive.read() ?? [:]
        where Self.hasDraftText(text) {
            let key: UUID? = rawKey == Self.newDraftKey ? nil : UUID(uuidString: rawKey)
            guard rawKey == Self.newDraftKey || key != nil else { continue }
            composers[key] = AskComposer(draft: text)
            persistedDrafts[rawKey] = text
        }
        for (rawKey, savedAttachments) in draftAttachmentsArchive.read() ?? [:] {
            let key: UUID? = rawKey == Self.newDraftKey ? nil : UUID(uuidString: rawKey)
            guard rawKey == Self.newDraftKey || key != nil else { continue }
            let existing = savedAttachments.filter { FileManager.default.fileExists(atPath: $0.path) }
            if existing.count != savedAttachments.count { draftAttachmentsDirty = true }
            guard !existing.isEmpty else { continue }
            composers[key, default: .init()].files = existing
            persistedDraftAttachments[rawKey] = existing
        }
        flushDrafts()

        Self.archiveQueue.sync {}
        if let index = indexArchive.read() {
            loadFromIndex(index)
        } else if let legacy = archive.read() {
            migrateLegacyArchive(legacy)
        }

        for thread in _threads where thread.lifecycleState == .unreachable { rejoin(thread.id) }
        local?.listenForOffers { [weak self] id, offer in
            switch offer {
            case .suggestion(let text): self?.offers[id, default: .init()].suggestion = text
            case .commands(let commands): self?.offers[id, default: .init()].commands = commands
            }
        }
    }

    private func loadFromIndex(_ index: AskThreadIndex) {
        let pausedQueues = Set(index.threads.filter(\.thread.isQueuePaused).map(\.thread.id))
        _threads = index.threads.map { summary in
            var stub = summary.stub
            stub.isQueuePaused = !stub.queue.isEmpty
            persistedThreadIDs.insert(stub.id)
            return stub
        }.sorted { $0.updatedAt > $1.updatedAt }

        let beforeCount = _threads.count
        _threads.removeAll { isBlank($0) }
        indexesDirty = true
        if _threads.count != beforeCount {
            let remaining = Set(_threads.map(\.id))
            deletedThreadIDs.formUnion(persistedThreadIDs.subtracting(remaining))
            persistedThreadIDs.formIntersection(remaining)
            markIndexDirty()
        }

        // Only hydrate threads whose last turn was still running at quit so cold threads never hit disk on launch.
        // One the restart ledger lists may be running in its own file though the index was saved before that.
        for idx in _threads.indices
        where _threads[idx].activeColdSummary?.lastTurnState?.isRunning == true
            || restartLedger?.entries[_threads[idx].id] != nil
        {
            let id = _threads[idx].id
            hydrateInPlace(id, evict: false)
            guard let refreshed = threadIndex(id), !_threads[refreshed].isCold else { continue }
            if settleLoadedThread(&_threads[refreshed], hadPausedQueue: pausedQueues.contains(id)) {
                markDirty(id, content: true)
            }
        }
        restartLedger?.reconcile { id in
            guard let index = threadIndex(id), !_threads[index].isCold, _threads[index].hostDeviceID == nil,
                let last = _threads[index].turns.last, last.state == .stopped, last.endedByQuit
            else { return nil }
            return last.id
        }
        for idx in _threads.indices where _threads[idx].hostDeviceID == nil && _threads[idx].hasPendingSecretPrompt {
            _threads[idx].hasPendingSecretPrompt = false
            markDirty(_threads[idx].id, content: false)
        }
        syncShellStatusIfChanged()
        if indexDirty || !dirtyThreadIDs.isEmpty || !deletedThreadIDs.isEmpty { save() }
    }

    private func migrateLegacyArchive(_ legacy: [BrowserAskThread]) {
        var migrated: [BrowserAskThread] = []
        migrated.reserveCapacity(legacy.count)
        for loaded in legacy {
            var thread = loaded
            _ = settleLoadedThread(&thread)
            thread.isQueuePaused = !thread.queue.isEmpty
            thread.spaceID =
                thread.spaceID
                ?? thread.turns.reversed().lazy.compactMap { $0.spaceID ?? $0.attachedPage?.spaceID }.first
            migrated.append(thread)
        }
        migrated.sort { $0.updatedAt > $1.updatedAt }
        migrated.removeAll(where: isBlank)
        _threads = migrated
        indexesDirty = true
        syncShellStatusIfChanged()

        let snapshots = migrated.map { (id: $0.id, url: threadArchive(for: $0.id).url, thread: $0.archived) }
        let indexSnapshot = AskThreadIndex(threads: migrated.map(AskThreadSummary.init(of:)))
        let indexURL = indexArchive.url
        let legacyURL = archive.url
        let backupURL = legacyURL.appendingPathExtension("migrated-backup")

        let migrationResult: Result<Void, Error> = archiveQueue.sync {
            do {
                for item in snapshots {
                    try Self.writeChecked(item.thread, to: item.url)
                }
                try Self.writeChecked(indexSnapshot, to: indexURL)
                let fm = FileManager.default
                if fm.fileExists(atPath: legacyURL.path) {
                    if fm.fileExists(atPath: backupURL.path) {
                        try fm.removeItem(at: backupURL)
                    }
                    try fm.moveItem(at: legacyURL, to: backupURL)
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }

        switch migrationResult {
        case .success:
            lastArchiveError = nil
            for thread in migrated {
                persistedThreadIDs.insert(thread.id)
                persistedThreadVersion[thread.id] = 0
                threadEditVersion[thread.id] = 0
            }
            dirtyThreadIDs.removeAll()
            indexDirty = false
            persistedIndexVersion = 0
            indexEditVersion = 0
        case .failure(let error):
            lastArchiveError = error.localizedDescription
            for thread in migrated {
                dirtyThreadIDs.insert(thread.id)
                threadEditVersion[thread.id] = 1
            }
            indexDirty = true
            indexEditVersion = 1
        }
        hydratedOrder = migrated.map(\.id).reversed()
        evictColdThreadsIfNeeded()
    }

    /// Scrubs legacy remote/forgotten memory receipts and settles turns interrupted by a previous quit.
    @discardableResult
    private func settleLoadedThread(_ thread: inout BrowserAskThread, hadPausedQueue: Bool = false) -> Bool {
        var changed = false
        if thread.hostDeviceID == nil, let last = thread.runningTurn, last.host?.isOffloaded != true {
            restartLedger?.interrupt(last, in: thread, byCrash: true, hadPausedQueue: hadPausedQueue)
        }
        if thread.hostDeviceID == nil, thread.hasPendingSecretPrompt {
            thread.hasPendingSecretPrompt = false
            changed = true
        }
        if thread.hostDeviceID != nil {
            let scrubbed = thread.archived
            if scrubbed != thread {
                thread = scrubbed
                changed = true
            }
        } else {
            for turn in thread.turns.indices {
                for receipt in thread.turns[turn].memoryReceipts.indices
                where thread.turns[turn].memoryReceipts[receipt].excerpt == "" {
                    let before = thread.turns[turn].memoryReceipts[receipt]
                    thread.turns[turn].memoryReceipts[receipt].concealContent(remotePlaceholder: false)
                    if thread.turns[turn].memoryReceipts[receipt] != before { changed = true }
                }
            }
        }
        if thread.remoteSessionID != nil, thread.isRunning {
            thread.turns[thread.turns.count - 1].isReconnecting = true
        } else if let last = thread.turns.indices.last, thread.turns[last].state.isRunning {
            thread.turns[last].state = .stopped
            thread.turns[last].endedByQuit = true
            thread.turns[last].approval = nil
            Self.settleUnfinishedSteps(of: &thread.turns[last], as: .interrupted)
            changed = true
        }
        return changed
    }

    // MARK: - Actions - Providers

    func stopFreeAgents() {
        for thread in _threads
        where thread.isRunning && workingFreely.contains(thread.id) && !permissions(of: thread.id).worksFreely {
            stop(thread.id)
        }
        cancelRestarts()
    }

    private func permissions(of id: UUID) -> AskPermissions {
        let mode = dial(of: id)
        return AskPermissions(dial: mode, editsFiles: mode != .look)
    }

    private static func hostName() -> String {
        #if os(macOS)
            let rawName = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (rawName?.isEmpty == false ? rawName : nil) ?? String(localized: "This Mac")
        #else
            return String(localized: "This Device")
        #endif
    }

    func refreshProviders() async {
        guard let local else { return }
        providerRefreshGeneration += 1
        if let existing = providerRefreshTask {
            await existing.value
            return
        }
        isRefreshingProviders = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isRefreshingProviders = false
                self.providerRefreshTask = nil
            }
            var scannedGeneration = 0
            while scannedGeneration != self.providerRefreshGeneration {
                scannedGeneration = self.providerRefreshGeneration
                let catalog = await local.providerCatalog()
                guard scannedGeneration == self.providerRefreshGeneration else { continue }
                self.providers = catalog.providers
                self.hasFoundProviders = true
                let preferredID =
                    catalog.defaultProviderID
                    ?? (self.localSnapshot == nil ? self.defaultProviderID : self.localSnapshot?.defaultProviderID)
                (self.defaultProviderID, self.defaultModelID, self.defaultEffortID) = self.resolveSelection(
                    in: catalog.providers, preferredID: preferredID, on: nil)
            }
        }
        providerRefreshTask = task
        await task.value
    }

    func fetchProviderSettings(
        scope: ProviderSettingsScope = .thisMac, forceRefresh: Bool = false
    ) async -> (snapshot: RemoteProviderSettingsSnapshot?, warning: String?) {
        switch scope {
        case .thisMac, .allMacs:
            guard let local else { return (nil, nil) }
            let snapshot = await local.providerSettingsSnapshot(forceRefresh: forceRefresh)
            localSnapshot = snapshot
            if forceRefresh { await refreshProviders() }
            if scope == .allMacs { refreshHosts() }
            return (snapshot, nil)
        case .linkedMac(let macID):
            await refreshRemoteProviders(for: macID, forceRefresh: forceRefresh)
            return (settingsSnapshot(for: macID), silence(of: macID))
        }
    }

    func isPersonHere(for id: UUID) -> Bool { !askedElsewhere.contains(id) }

    func takePermissions(_ permissions: AskPermissions) {
        isTakingPermissions = true
        defer { isTakingPermissions = false }
        self.permissions = permissions
    }

    func applyProviderSettings(
        _ patch: RemoteProviderSettingsPatch, scope: ProviderSettingsScope
    ) async -> ProviderSettingsApplyOutcome {
        let affectsLocal = scope == .thisMac || scope == .allMacs
        let generations = macGenerations
        let outcome = await ProviderSettingsCoordinator.apply(
            patch, scope: scope, linkedMacs: deviceLink.pairedMacs.map { (id: $0.id, name: $0.name) },
            applyLocal: { patch in
                guard let local = self.local,
                    let snapshot = await local.applyProviderSettingsPatch(patch.withoutPermissions)
                else { return nil }
                self.permissions = patch.permissions(from: self.permissions)
                self.localSnapshot = snapshot
                self.rememberEffort(setBy: patch, in: snapshot, on: nil)
                return snapshot
            },
            applyRemote: { [weak self] macID, patch in
                let generation = generations[macID, default: 0]
                guard let self, self.isCurrent(macID, generation) else {
                    throw OhmDeviceLinkBridge.Failure.unknownDevice
                }
                do {
                    let snapshot = try await self.deviceLink.bridge.updateProviderSettings(on: macID, patch: patch)
                    guard self.isCurrent(macID, generation) else { throw OhmDeviceLinkBridge.Failure.unknownDevice }
                    self.cacheRemoteProviders(from: snapshot, for: macID)
                    self.rememberEffort(setBy: patch, in: snapshot, on: macID)
                    return snapshot
                } catch let error where OhmDeviceLinkBridge.wasRefused(error) {
                    throw ProviderSettingsCoordinator.Refused()
                }
            })
        if affectsLocal { await refreshProviders() }
        return outcome
    }

    private func resolveSelection(
        in list: [BrowserAskProvider], preferredID: String?, on hostID: UUID?
    ) -> (providerID: String?, modelID: String?, effortID: String?) {
        let chosen =
            preferredID.flatMap { id in list.first { $0.id == id } }
            ?? list.first(where: \.isReady) ?? list.first
        guard let chosen else { return (nil, nil, nil) }
        guard let model = chosen.defaultModel else { return (chosen.id, nil, nil) }
        return (chosen.id, model.id, effort(for: model, of: chosen.id, on: hostID))
    }

    func provider(_ id: String?) -> BrowserAskProvider? {
        id.flatMap { id in providers.first { $0.id == id } }
    }

    func providers(for hostDeviceID: UUID?) -> [BrowserAskProvider] {
        guard let hostDeviceID else { return providers }
        return macModels[hostDeviceID]?.snapshot.map(Self.browserProviders) ?? []
    }

    func provider(_ id: String?, for hostDeviceID: UUID?) -> BrowserAskProvider? {
        let list = providers(for: hostDeviceID)
        return id.flatMap { target in list.first { $0.id == target } }
    }

    func defaultSelection(for hostDeviceID: UUID?) -> (providerID: String?, modelID: String?, effortID: String?) {
        let mac = hostDeviceID.map { macModels[$0] ?? AskMacModels() }
        let (providerID, modelID, effortID) =
            mac.map { ($0.providerID, $0.modelID, $0.effortID) } ?? (defaultProviderID, defaultModelID, defaultEffortID)
        return (
            providerID, modelID, effort(forModelID: modelID, of: providerID, on: hostDeviceID, setting: effortID)
        )
    }

    func defaultSelection(for folder: AskFolder) -> (providerID: String?, modelID: String?, effortID: String?) {
        let settings = entry(of: folder).settings
        guard let id = settings.providerID, mayRun(id, on: folder.hostID) else {
            return defaultSelection(for: folder.hostID)
        }
        return (
            id, settings.modelID,
            settings.effortID ?? effort(forModelID: settings.modelID, of: id, on: folder.hostID)
        )
    }

    /// The label a message field showed last for `thread`'s choice of model, or for `folder`'s in a new chat.
    func modelLabel(of thread: BrowserAskThread?, in folder: AskFolder) -> AskModelLabel? {
        modelLabels[modelLabelKey(of: thread, in: folder)]
    }

    func rememberModelLabel(_ label: AskModelLabel, of thread: BrowserAskThread?, in folder: AskFolder) {
        let key = modelLabelKey(of: thread, in: folder)
        guard modelLabels[key] != label else { return }
        modelLabels[key] = label
        UserDefaults.standard.set(try? JSONEncoder().encode(modelLabels), forKey: Self.modelLabelsKey)
    }

    /// What was chosen, before the agents say what that comes to.
    private func modelLabelKey(of thread: BrowserAskThread?, in folder: AskFolder) -> String {
        let settings = thread == nil ? entry(of: folder).settings : nil
        let (providerID, modelID) = (
            thread?.providerID ?? settings?.providerID, thread?.modelID ?? settings?.modelID
        )
        return [folder.hostID?.uuidString, providerID, modelID].map { $0 ?? "" }.joined(separator: "|")
    }

    static func isOnDeviceOnlyProvider(_ providerID: String?) -> Bool {
        providerID == "apple-intelligence"
    }

    func selection(of thread: BrowserAskThread) -> (providerID: String?, modelID: String?, effortID: String?) {
        resolvedSelection(of: thread, allowsProviderFallback: true)
    }

    func resolvedSelection(
        of thread: BrowserAskThread, allowsProviderFallback: Bool
    ) -> (providerID: String?, modelID: String?, effortID: String?) {
        let defaults = defaultSelection(for: thread.hostDeviceID)
        guard let id = thread.providerID else {
            return (defaults.providerID, thread.modelID ?? defaults.modelID, thread.effortID ?? defaults.effortID)
        }
        // Never silently route an on-device conversation to a cloud or CLI provider.
        if Self.isOnDeviceOnlyProvider(id) {
            return (id, thread.modelID, thread.effortID)
        }
        if allowsProviderFallback, !mayRun(id, on: thread.hostDeviceID) { return defaults }
        let modelID =
            thread.modelID
            ?? (id == defaults.providerID
                ? defaults.modelID : provider(id, for: thread.hostDeviceID)?.defaultModel?.id)
        return (
            id, modelID,
            thread.effortID ?? effort(forModelID: modelID, of: id, on: thread.hostDeviceID)
                ?? (id == defaults.providerID ? defaults.effortID : nil)
        )
    }

    func mayRun(_ id: String, on hostDeviceID: UUID?) -> Bool {
        let isChecking = hostDeviceID.map { macModels[$0]?.snapshot?.isRefreshing == true } ?? false
        return isChecking || providers(for: hostDeviceID).isEmpty || provider(id, for: hostDeviceID) != nil
    }

    func refreshRemoteProviders(for hostID: UUID, forceRefresh: Bool = false) async {
        let generation = macGenerations[hostID, default: 0]
        guard isCurrent(hostID, generation) else { return }
        while let running = remoteRefreshes[hostID] {
            await running.task.value
            guard isCurrent(hostID, generation), !running.isForced, forceRefresh else { return }
        }
        let task = Task { await loadRemoteProviders(for: hostID, generation: generation, forceRefresh: forceRefresh) }
        remoteRefreshes[hostID] = (task, forceRefresh)
        await task.value
    }

    private func loadRemoteProviders(for hostID: UUID, generation: Int, forceRefresh: Bool) async {
        defer {
            if macGenerations[hostID, default: 0] == generation { remoteRefreshes[hostID] = nil }
        }
        for attempt in 0..<Self.remoteProgressLimit {
            if attempt > 0 { try? await Task.sleep(for: Self.remoteProgressInterval) }
            guard isCurrent(hostID, generation) else { return }
            let snapshot = try? await deviceLink.bridge.providerSettings(
                on: hostID, forceRefresh: forceRefresh && attempt == 0)
            guard isCurrent(hostID, generation) else { return }
            guard let snapshot else {
                silentRemoteHosts.insert(hostID)
                return
            }
            silentRemoteHosts.remove(hostID)
            cacheRemoteProviders(from: snapshot, for: hostID)
            guard snapshot.isRefreshing == true else { return }
        }
    }

    func keepRemoteProvidersFresh(for hostID: UUID) async {
        let generation = macGenerations[hostID, default: 0]
        for attempt in 0... {
            guard isCurrent(hostID, generation) else { return }
            await refreshRemoteProviders(for: hostID)
            guard silentRemoteHosts.contains(hostID), isCurrent(hostID, generation)
            else { return }
            let delay = Self.remoteRetryDelays[min(attempt, Self.remoteRetryDelays.count - 1)]
            do { try await Task.sleep(for: delay) } catch { return }
        }
    }

    func silence(of hostID: UUID) -> String? {
        guard silentRemoteHosts.contains(hostID), let host = hosts.first(where: { $0.id == hostID }) else { return nil }
        return host.isReachable
            ? String(localized: "\(host.name) isn’t responding.") : String(localized: "\(host.name) can’t be reached.")
    }

    func settingsSnapshot(for hostDeviceID: UUID?) -> RemoteProviderSettingsSnapshot? {
        hostDeviceID.map { macModels[$0]?.snapshot } ?? localSnapshot?.with(permissions)
    }

    func refreshHosts() {
        for mac in deviceLink.pairedMacs { Task { await refreshRemoteProviders(for: mac.id) } }
    }

    func requestRemoteAskAccess(for hostID: UUID) async -> (approved: Bool, message: String?) {
        guard !requestingAccessHostIDs.contains(hostID) else {
            return (false, String(localized: "Already waiting for approval on the host Mac."))
        }
        let generation = macGenerations[hostID, default: 0]
        guard isCurrent(hostID, generation) else { return (false, nil) }
        requestingAccessHostIDs.insert(hostID)
        defer {
            if macGenerations[hostID, default: 0] == generation { requestingAccessHostIDs.remove(hostID) }
        }
        do {
            let response = try await deviceLink.bridge.requestAskAccess(on: hostID)
            guard isCurrent(hostID, generation) else { return (false, nil) }
            return (response.approved, response.message)
        } catch {
            guard isCurrent(hostID, generation) else { return (false, nil) }
            return (false, error.localizedDescription)
        }
    }

    func forgetRemoteThread(_ thread: BrowserAskThread) {
        for turn in thread.turns {
            cancelStreamingTurn(turn.id, in: thread.id, flush: false)
            for approval in turn.pendingApprovals { answerDeliveries[approval.id] = nil }
            concealed[turn.id] = nil
        }
        previewTabIDs[thread.id] = nil
        forgetThreadState(thread.id)
        remote.forget(threadID: thread.id)
        markDeleted(thread.id)
    }

    func forgetRemoteProviders(for mac: UUID) {
        remoteRefreshes.removeValue(forKey: mac)?.task.cancel()
        silentRemoteHosts.remove(mac)
        requestingAccessHostIDs.remove(mac)
        macModels[mac] = nil
        saveMacModels()
    }

    private func cacheRemoteProviders(from answer: RemoteProviderSettingsSnapshot, for hostID: UUID) {
        var mac = macModels[hostID] ?? AskMacModels()
        let snapshot = answer.filled(from: mac.snapshot)
        mac.snapshot = snapshot
        mac.hostLoad = snapshot.hostLoad ?? mac.hostLoad
        let mapped = Self.browserProviders(from: snapshot)
        if !mapped.contains(where: { $0.id == mac.providerID }) {
            (mac.providerID, mac.modelID, mac.effortID) = resolveSelection(
                in: mapped, preferredID: snapshot.defaultProviderID, on: hostID)
        }
        macModels[hostID] = mac
        saveMacModels()
        guard snapshot.isRefreshing != true else { return }
        var changed = false
        for index in _threads.indices
        where _threads[index].hostDeviceID == hostID && !_threads[index].isRunning
            && !Self.isOnDeviceOnlyProvider(_threads[index].providerID)
        {
            if !mapped.contains(where: { $0.id == _threads[index].providerID }) {
                withMutation(keyPath: \.threads) {
                    _threads[index].providerID = mac.providerID
                    _threads[index].modelID = mac.modelID
                    _threads[index].effortID = mac.effortID
                }
                changed = true
            }
        }
        if changed {
            syncShellStatusIfChanged()
            markIndexDirty()
            save()
        }
    }

    func saveMacModels() {
        let paired = Set(deviceLink.pairedMacs.map(\.id))
        macArchive.write(filteredMacModels(paired: paired))
    }

    func saveMacModelsSoon() {
        let paired = Set(deviceLink.pairedMacs.map(\.id))
        macArchive.writeSoon(filteredMacModels(paired: paired))
    }

    private func filteredMacModels(paired: Set<UUID>) -> [UUID: AskMacModels] {
        macModels.filter {
            paired.contains($0.key)
                && ($0.value.snapshot != nil || $0.value.changes != nil || $0.value.spaceIDs != nil)
        }
    }

    static func browserProviders(from snapshot: RemoteProviderSettingsSnapshot) -> [BrowserAskProvider] {
        snapshot.providers.compactMap { status in
            guard status.isInstalled, status.isEnabled else { return nil }
            let models = status.models.map { model in
                let isDefault = status.defaultModelID.map { model.id == $0 } ?? model.isDefault
                let effortID = (isDefault ? status.defaultEffortID : nil) ?? model.defaultEffortID
                return BrowserAskModel(
                    id: model.id, title: model.title,
                    efforts: model.efforts.map { BrowserAskEffort(id: $0.id, title: $0.title) },
                    defaultEffortID: effortID, isDefault: isDefault)
            }
            let override = status.displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
            return BrowserAskProvider(
                id: status.id, title: override?.isEmpty == false ? override! : status.title,
                symbol: status.symbol, models: models, isReady: status.isReadyToRun,
                status: status.isReadyToRun ? nil : status.compactStatusLine)
        }
    }

    func readiness(of providerID: String? = nil) -> BrowserAskReadiness {
        guard !providers.isEmpty else {
            return isRefreshingProviders || !hasFoundProviders ? .checking : .noAgentsInstalled
        }
        if let provider = provider(providerID) { return provider.readiness }
        if Self.isOnDeviceOnlyProvider(providerID) { return .noAgentsInstalled }
        return providers.contains(where: \.isReady) ? .ready : .signInRequired
    }

    // MARK: - Actions - Readiness

    func host(of thread: BrowserAskThread?) -> BrowserAskHost? {
        hosts.first { $0.id == thread?.hostDeviceID } ?? hosts.first
    }

    func blocker(in thread: BrowserAskThread?) -> BrowserAskReadiness? {
        guard host(of: thread)?.isLocal == true else { return nil }
        let readiness = readiness(of: thread?.providerID ?? defaultProviderID)
        return readiness.canSend ? nil : readiness
    }

    func sendBlocker(in thread: BrowserAskThread?) -> String? {
        if let id = thread?.id, case .underway(let mac) = moves[id] { return String(localized: "Moving to \(mac)…") }
        if let thread, thread.isCold, isThreadHydrating(thread.id) {
            return String(localized: "Loading chat history…")
        }
        if let thread, thread.isCold, hasHydrationFailure(thread.id) {
            return String(localized: "Couldn’t load this chat’s history.")
        }
        if let thread, host(of: thread)?.isLocal == true, Self.isOnDeviceOnlyProvider(thread.providerID),
            hasFoundProviders, provider(thread.providerID) == nil
        {
            return String(
                localized: "On-device Apple Intelligence isn’t available right now. Choose another agent to continue.")
        }
        if let blocker = blocker(in: thread) { return blocker.guidance ?? blocker.title }
        if hasLockedAttachedPage(for: thread?.id) || thread.map(isVisible) == false {
            return String(localized: "Unlock the Space this chat uses to go on.")
        }
        guard let host = host(of: thread) else { return String(localized: "Pair a Mac to use Agents on this device.") }
        return host.isReachable ? nil : String(localized: "\(host.name) is offline.")
    }

    // MARK: - Actions - Threads

    /// Returns thread `id` with full turns hydrated from disk if it was evicted to a cold summary stub.
    /// Does not mutate observed `threads`, keeping SwiftUI view reads free of update loops.
    func thread(_ id: UUID) -> BrowserAskThread? {
        access(keyPath: \.threads)
        observeContent(of: id)
        observeText(of: id)
        return threadContentSnapshot(id)
    }

    func branch(_ id: UUID, after turnID: UUID, quoting quote: ChatQuote? = nil) {
        guard let thread = thread(id), thread.hostDeviceID == nil,
            let end = thread.turns.firstIndex(where: { $0.id == turnID }), !thread.turns[end].state.isRunning
        else { return }
        _ = forkThread(id, upToTurnID: turnID, title: nil, quoting: quote, select: true)
    }

    /// Clones `sourceID` turns up to `upToTurnID` (default latest) into a new thread without auto-running.
    @discardableResult
    func forkThread(
        _ sourceID: UUID, upToTurnID: UUID? = nil, title: String? = nil,
        quoting quote: ChatQuote? = nil, select: Bool = false
    ) -> BrowserAskThread? {
        guard let source = thread(sourceID), !source.isCold else { return nil }
        let slice: [BrowserAskTurn]
        if let upToTurnID {
            guard let end = source.turns.firstIndex(where: { $0.id == upToTurnID }) else { return nil }
            slice = source.turns[...end].map { $0.copied() }
        } else {
            slice = source.turns.map { $0.copied() }
        }
        let copies = Dictionary(uniqueKeysWithValues: zip(source.turns, slice).map { ($0.id, $1.id) })
        func remapped(_ quote: ChatQuote) -> ChatQuote {
            var q = quote
            q.turnID = copies[q.turnID] ?? q.turnID
            return q
        }
        let turns = slice.map { original in
            var turn = original
            if turn.state.isRunning {
                turn.state = .stopped
                turn.finishedAt = turn.finishedAt ?? .now
                turn.pendingApprovals = []
            }
            let quotes = turn.quotes.map(remapped)
            if !quotes.isEmpty { turn.attachedPage?.quotes = quotes }
            return turn
        }
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        var forked = BrowserAskThread(
            id: UUID(),
            title: cleanTitle?.isEmpty == false ? cleanTitle! : source.title,
            hostDeviceID: source.hostDeviceID,
            workspacePath: source.workspacePath,
            providerID: source.providerID,
            modelID: source.modelID,
            effortID: source.effortID,
            turns: turns,
            spaceID: source.spaceID,
            awaitsTitle: false)
        forked.omitsPage = source.omitsPage
        forked.takenOut = source.takenOut
        if let quote { setQuotes([remapped(quote)], for: forked.id) }
        withMutation(keyPath: \.threads) {
            _threads.insert(forked, at: 0)
        }
        indexesDirty = true
        syncShellStatusIfChanged()
        markDirty(forked.id, content: true)
        touchHydrated(forked.id)
        if select { show(forked.id) }
        save()
        return forked
    }

    /// Appends a structured `.system` merge-back handoff turn from `sourceID` into `targetID` in the same workspace.
    /// If `targetID` is currently running, queues the handoff as a wake notification so the running turn stays stoppable.
    @discardableResult
    func mergeBackThread(_ sourceID: UUID, into targetID: UUID, summary: String) -> Bool {
        guard sourceID != targetID, let source = thread(sourceID), let target = thread(targetID),
            source.workspacePath == target.workspacePath
        else { return false }
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let notification = AskWakeNotification(
            source: .system, outcome: "merged", summary: trimmed, taskIDs: [sourceID.uuidString])
        let prompt = "Merged back from \"\(source.title)\": \(trimmed)"
        if target.isRunning {
            return enqueueWake(notification, prompt: prompt, in: targetID, mode: .queue) != nil
        }
        guard !target.isCold else { return false }
        let turn = BrowserAskTurn(
            id: UUID(), prompt: prompt, reply: "", state: .done,
            providerID: target.providerID, modelID: target.modelID, finishedAt: .now,
            wakeNotification: notification)
        update(targetID, content: true) {
            guard !$0.isRunning else { return }
            $0.turns.append(turn)
            $0.hasUnread = !isViewedOnScreen(targetID)
            $0.settledAt = nil
        }
        return true
    }

    func setPendingSecretPrompt(_ prompt: BrowserAskSecretPrompt?, for threadID: UUID) {
        if let prompt {
            pendingSecretPrompts[threadID] = prompt
        } else {
            pendingSecretPrompts.removeValue(forKey: threadID)
        }
        if let index = threadIndex(threadID), _threads[index].hasPendingSecretPrompt != (prompt != nil) {
            withMutation(keyPath: \.threads) {
                _threads[index].hasPendingSecretPrompt = (prompt != nil)
            }
            syncShellStatusIfChanged()
        }
        restartLedger?.note(threadID, hasPrompt: threadMetadata(threadID)?.hasPendingPrompt == true)
    }

    func respondToSecretPrompt(_ requestID: UUID, for threadID: UUID, values: [String: String], approved: Bool) {
        if pendingSecretPrompts[threadID]?.id == requestID {
            pendingSecretPrompts.removeValue(forKey: threadID)
        }
        answerSecretPrompt?(requestID, values, approved)
    }

    /// Shows what an agent asks in chat `threadID`, or takes its card away.
    func setPendingQuestion(_ request: UserQuestionRequest?, for threadID: UUID) {
        if let index = threadIndex(threadID), _threads[index].pendingQuestion != request {
            withMutation(keyPath: \.threads) {
                _threads[index].pendingQuestion = request
                if let turn = _threads[index].turns.indices.last, _threads[index].turns[turn].state.isRunning {
                    _threads[index].turns[turn].wait(request != nil)
                }
            }
            syncShellStatusIfChanged()
            syncDelegatedTask(of: threadID)
        }
        restartLedger?.note(threadID, hasPrompt: threadMetadata(threadID)?.hasPendingPrompt == true)
    }

    /// Gives the agent the person's answers, or says they dismissed the card. The card of a chat on another Mac stays
    /// until that Mac has them.
    func respondToQuestion(
        _ requestID: UUID, for threadID: UUID, answers: [UserQuestionAnswer], submitted: Bool
    ) {
        guard let thread = threadMetadata(threadID), thread.pendingQuestion?.id == requestID,
            answerDeliveries[requestID] != .sending
        else { return }
        let response = submitted ? UserQuestionResponse(submitted: true, answers: answers) : .cancelled
        let turn = thread.runningTurn?.host
        guard let host = turn?.isOffloaded == true ? turn?.deviceID : thread.hostDeviceID else {
            setPendingQuestion(nil, for: threadID)
            Task { _ = await backend(for: nil).answerQuestion(requestID, with: response, hostDeviceID: nil) }
            return
        }
        let generation = macGenerations[host, default: 0]
        answerDeliveries[requestID] = .sending
        Task {
            let isDelivered = await remote.answerQuestion(requestID, with: response, hostDeviceID: host)
            answerDeliveries[requestID] = isDelivered || !isCurrent(host, generation) ? nil : .failed
            if isDelivered, threadMetadata(threadID)?.pendingQuestion?.id == requestID {
                setPendingQuestion(nil, for: threadID)
            }
        }
    }

    @discardableResult
    func startThread(
        in spaceID: UUID?, on hostDeviceID: UUID? = nil, workspacePath: String? = nil,
        select: Bool = true, adoptsUnsavedComposer: Bool? = nil
    ) -> BrowserAskThread {
        let shouldAdopt = adoptsUnsavedComposer ?? select
        let threadID: UUID
        if shouldAdopt, runsLocally, hostDeviceID == nil, let reservedDraft, reservedDraft.spaceID == spaceID {
            threadID = reservedDraft.threadID
            self.reservedDraft = nil
        } else {
            threadID = UUID()
        }
        let resolvedHostID = runsLocally ? hostDeviceID : hostDeviceID ?? deviceLink.pairedMacs.first?.id
        let workspacePath = workspacePath ?? (resolvedHostID == nil ? startingFolder(in: spaceID) : nil)
        let defaults = defaultSelection(for: AskFolder(hostID: resolvedHostID, path: workspacePath))
        var thread = BrowserAskThread(
            id: threadID, title: String(localized: "New Chat"), hostDeviceID: resolvedHostID,
            workspacePath: workspacePath, providerID: defaults.providerID, modelID: defaults.modelID,
            effortID: defaults.effortID, spaceID: spaceID, awaitsTitle: true)
        if shouldAdopt, let composer = composers.removeValue(forKey: spaceID) {
            thread.omitsPage = composer.omitsPage
            thread.takenOut = composer.takenOut
            composers[threadID] = composer
            persistDrafts(for: [spaceID, threadID])
        }
        withMutation(keyPath: \.threads) {
            _threads.insert(thread, at: 0)
        }
        indexesDirty = true
        syncShellStatusIfChanged()
        markDirty(threadID, content: true)
        touchHydrated(threadID)
        if let resolvedHostID, macModels[resolvedHostID]?.snapshot == nil {
            Task { [weak self] in await self?.refreshRemoteProviders(for: resolvedHostID) }
        }
        if select, let spaceID { shown[spaceID] = .chat(threadID) }
        save()
        return thread
    }

    func schedulePrewarm(threadID: UUID?, spaceID: UUID?, isPrivateSpace: Bool, isSpaceLocked: Bool) {
        guard let local, !isPrivateSpace, !isSpaceLocked else {
            cancelScheduledPrewarm(clearDraftReservation: true)
            return
        }
        cancelScheduledPrewarm()
        let targetThread = threadID.flatMap { thread($0) }
        if let targetThread {
            guard targetThread.hostDeviceID == nil, !targetThread.isRunning else { return }
            if self.isSpaceLocked != nil, !isVisible(targetThread) { return }
        } else if threadID != nil {
            return
        }
        let (providerID, modelID, effortID) = targetThread.map(selection) ?? defaultSelection(for: nil as UUID?)
        guard let readinessProvider = provider(providerID) ?? providers.first(where: \.isReady),
            readinessProvider.isReady
        else { return }
        let resolvedThreadID: UUID
        if let threadID {
            resolvedThreadID = threadID
        } else if let reservedDraft, reservedDraft.spaceID == spaceID {
            resolvedThreadID = reservedDraft.threadID
        } else {
            resolvedThreadID = UUID()
            reservedDraft = (resolvedThreadID, spaceID)
        }
        let workspacePath = targetThread == nil ? startingFolder(in: spaceID) : targetThread?.workspacePath
        let page = attachedPage(for: threadID ?? spaceID)
        let boundTabID = targetThread.flatMap(Self.sharedTab)
        let effectiveSpaceID = targetThread?.spaceID ?? spaceID
        prewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.prewarmDebounce)
            guard !Task.isCancelled, let self else { return }
            if let active = self.thread(resolvedThreadID), active.isRunning || active.hostDeviceID != nil { return }
            if let hook = self.isSpaceLocked, let effectiveSpaceID, hook(effectiveSpaceID) {
                if self.reservedDraft?.threadID == resolvedThreadID { self.reservedDraft = nil }
                return
            }
            await local.prewarm(
                threadID: resolvedThreadID, providerID: providerID, modelID: modelID, effortID: effortID,
                workspacePath: workspacePath, page: page, boundTabID: boundTabID, spaceID: effectiveSpaceID)
        }
    }

    func cancelScheduledPrewarm(clearDraftReservation: Bool = false) {
        prewarmTask?.cancel()
        prewarmTask = nil
        if clearDraftReservation { reservedDraft = nil }
    }

    func draft(for id: UUID?) -> String { composers[id]?.draft ?? "" }

    func setDraft(_ draft: String, for id: UUID?) {
        guard composers[id]?.draft ?? "" != draft else { return }
        composers[id, default: .init()].draft = draft
        persistDraft(for: id)
    }

    func offer(for id: UUID?) -> AskOffer {
        (id ?? reservedDraft?.threadID).flatMap { offers[$0] } ?? .init()
    }

    func dismissSuggestion(for id: UUID) { offers[id]?.suggestion = nil }

    func attachedPage(for id: UUID?) -> BrowserAskPageContext? {
        guard let page = composers[id]?.page, hasAuthorizedPage(page) else { return nil }
        return page
    }

    func hasLockedAttachedPage(for id: UUID?) -> Bool {
        composers[id]?.page.map { !hasAuthorizedPage($0) } ?? false
    }

    func setAttachedPage(_ page: BrowserAskPageContext?, for id: UUID?) {
        composers[id, default: .init()].page = page
        putBack(page, in: id)
    }

    func attachedTabs(for id: UUID?) -> [UUID] { composers[id]?.tabs ?? [] }

    func setAttachedTabs(_ tabs: [UUID], for id: UUID?) {
        composers[id, default: .init()].tabs = tabs
        changeTakenOut(of: id) { $0.tabIDs.subtract(tabs) }
    }

    func quotes(for id: UUID?) -> [ChatQuote] { composers[id]?.quotes ?? [] }
    func setQuotes(_ quotes: [ChatQuote], for id: UUID?) { composers[id, default: .init()].quotes = quotes }

    func elements(for id: UUID?) -> [BrowserAskElement] { composers[id]?.elements ?? [] }
    func setElements(_ elements: [BrowserAskElement], for id: UUID?) {
        composers[id, default: .init()].elements = elements
    }

    func pageErrors(for id: UUID?) -> BrowserAskPageErrors? { composers[id]?.errors }
    func setPageErrors(_ errors: BrowserAskPageErrors?, for id: UUID?) {
        composers[id, default: .init()].errors = errors
    }

    func detachElement(_ elementID: BrowserAskElement.ID, for id: UUID?) {
        setElements(elements(for: id).filter { $0.id != elementID }, for: id)
    }

    /// Adds an element picked for composer `id`, a chat or the Space of a new one, in place of the same one picked
    /// before. Its sources are checked against the folder the chat works in.
    func attach(_ element: BrowserAskElement, for id: UUID?) {
        let element = element.located(in: localFolder(of: id))
        let others = elements(for: id).filter {
            $0.tabID != element.tabID || $0.address != element.address
                || $0.inspection.selector != element.inspection.selector
        }
        setElements(others + [element], for: id)
    }

    /// Puts `turn`'s prompt back in its chat's message field with all that went along, and answers what the person had
    /// there, if anything. A prompt put back before and left as it was isn't theirs, so what it displaced is answered.
    @discardableResult
    func restoreForEditing(_ turn: BrowserAskTurn, in threadID: UUID) -> BrowserAskComposerBackup? {
        let previous = composers[threadID] ?? .init()
        let displaced: BrowserAskComposerBackup? =
            if let lastEdit, lastEdit.id == threadID, lastEdit.composer == previous {
                lastEdit.displaced
            } else {
                previous.isEmpty ? nil : BrowserAskComposerBackup(composer: previous)
            }
        var composer = previous
        composer.draft = turn.displayPrompt
        composer.page = turn.attachedPage.flatMap(pageAlone)
        composer.tabs = turn.attachedPage?.tabs.map(\.id) ?? []
        composer.quotes = turn.quotes
        composer.elements = turn.elements
        composer.errors = turn.attachedPage?.errors
        composer.files = turn.attachments
        #if os(iOS)
            // Nor has it one for a page's errors.
            composer.errors = nil
            // The field there has no page chip of its own, so a whole open tab moves into tabs; preserve any
            // selection, excerpt, or address that cannot be represented by a tab ID.
            if let page = composer.page, page.selection == nil, page.excerpts.isEmpty, let tabID = page.tabID {
                if !composer.tabs.contains(tabID) { composer.tabs.insert(tabID, at: 0) }
                composer.page = nil
            }
        #endif
        composers[threadID] = composer
        lastEdit = (threadID, composer, displaced)
        persistDraft(for: threadID)
        return displaced
    }

    func restoreComposerBackup(_ backup: BrowserAskComposerBackup, for threadID: UUID) {
        composers[threadID] = backup.composer
        persistDraft(for: threadID)
    }

    /// `page` without the tabs, quotes and elements that go with a prompt by themselves, which would otherwise be sent
    /// even after the person removes them. Nil when nothing else is left or the page can't be shown.
    private func pageAlone(_ page: BrowserAskPageContext) -> BrowserAskPageContext? {
        var rest = page
        rest.sources = page.excerpts.isEmpty ? nil : page.excerpts
        rest.quotes = nil
        rest.elements = nil
        rest.errors = nil
        guard rest.address != nil || rest.selection != nil || rest.sources != nil else { return nil }
        return hasAuthorizedPage(rest) ? rest : nil
    }

    /// The folder on this Mac that composer `id`, a chat or the Space of a new one, works in.
    func localFolder(of id: UUID?) -> String? {
        guard let thread = id.flatMap(threadMetadata) else { return startingFolder(in: id) }
        return thread.hostDeviceID == nil ? thread.workspacePath : nil
    }

    func omitsPage(for id: UUID?) -> Bool {
        id.flatMap(threadMetadata)?.omitsPage ?? composers[id]?.omitsPage ?? false
    }

    func setOmitsPage(_ omits: Bool, tabID: UUID? = nil, address: String? = nil, for id: UUID?) {
        if let id = id.flatMap(threadMetadata)?.id {
            update(id, touch: false, content: false) { $0.omitsPage = omits }
        } else {
            composers[id, default: .init()].omitsPage = omits
        }
        let page = address.map(BrowserAskPageContext.fingerprint)
        changeTakenOut(of: id) {
            if omits {
                if let tabID { $0.tabIDs.insert(tabID) }
                if let page { $0.pages.insert(page) }
            } else if tabID == nil && page == nil {
                $0 = .init()
            } else {
                if let tabID { $0.tabIDs.remove(tabID) }
                if let page { $0.pages.remove(page) }
            }
        }
    }

    func takenOut(of id: UUID?) -> BrowserAskTakenOut {
        id.flatMap(threadMetadata)?.takenOut ?? composers[id]?.takenOut ?? .init()
    }

    private func putBack(_ page: BrowserAskPageContext?, in id: UUID?) {
        guard let page, page.selection == nil else { return }
        changeTakenOut(of: id) {
            $0.tabIDs.subtract(page.tabs.map(\.id) + [page.tabID].compactMap(\.self))
            $0.pages.subtract(
                (page.tabs.map(\.address) + [page.address].compactMap(\.self)).map(BrowserAskPageContext.fingerprint))
        }
    }

    private func changeTakenOut(of id: UUID?, _ change: (inout BrowserAskTakenOut) -> Void) {
        var takenOut = takenOut(of: id)
        change(&takenOut)
        guard takenOut != self.takenOut(of: id) else { return }
        if let id = id.flatMap(threadMetadata)?.id {
            update(id, touch: false, content: false) { $0.takenOut = takenOut }
        } else {
            composers[id, default: .init()].takenOut = takenOut
        }
    }

    private static func sharedTab(of thread: BrowserAskThread) -> UUID? {
        thread.omitsPage ? nil : thread.boundTabID.flatMap { thread.takenOut.tabIDs.contains($0) ? nil : $0 }
    }

    func attachments(for id: UUID?) -> [BrowserAskAttachment] { composers[id]?.files ?? [] }
    func setAttachments(_ attachments: [BrowserAskAttachment], for id: UUID?) {
        guard composers[id]?.files ?? [] != attachments else { return }
        composers[id, default: .init()].files = attachments
        persistDraft(for: id)
    }

    struct TriageBuckets: Sendable {
        var pinned: [BrowserAskThread] = []
        var active: [BrowserAskThread] = []
        var working: [BrowserAskThread] = []
        var settled: [BrowserAskThread] = []
        var elsewhere: [BrowserAskThread] = []

        var ids: [[UUID]] { [pinned, active, working, settled, elsewhere].map { $0.map(\.id) } }
        var isEmpty: Bool { ids.allSatisfy(\.isEmpty) }

        func next(after id: UUID) -> BrowserAskThread? {
            let open = pinned + active + working
            guard let index = open.firstIndex(where: { $0.id == id }) else { return open.first }
            return (open[(index + 1)...] + open[..<index]).first
        }
    }

    func triageBuckets(in spaceID: UUID?, workingShelfEnabled: Bool, query: String = "") -> TriageBuckets {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hostNamesByID: [UUID?: String] =
            trimmed.isEmpty
            ? [:]
            : Dictionary(hosts.map { ($0.id, $0.name.lowercased()) }, uniquingKeysWith: { first, _ in first })
        let visible = visibleThreads.filter { thread in
            guard !trimmed.isEmpty else { return true }
            if thread.title.lowercased().contains(trimmed) { return true }
            if let context = thread.contextLabel?.lowercased(), context.contains(trimmed) { return true }
            if let host = hostNamesByID[thread.hostDeviceID], host.contains(trimmed) { return true }
            let searchedTurns =
                thread.isCold ? (threadArchive(for: thread.id).read()?.turns ?? thread.turns) : thread.turns
            return searchedTurns.contains { turn in
                turn.visualStates?.values.contains { $0.text?.localizedStandardContains(trimmed) == true } == true
                    || turn.prompt.localizedStandardContains(trimmed) || turn.reply.localizedStandardContains(trimmed)
            }
        }

        let own = Set(folderChoices(in: spaceID).map(\.id))
        let shownFolder = trimmed.isEmpty ? shownFolder.flatMap { own.contains($0) ? $0 : nil } : nil
        var buckets = TriageBuckets()
        for thread in visible {
            if !thread.isListedChat || thread.isEphemeralOffload { continue }
            let state = effectiveLifecycleState(of: thread)
            if trimmed.isEmpty, self.spaceID(of: thread) != spaceID {
                if thread.hasUnread || [.needsInput, .working, .waiting].contains(state) {
                    buckets.elsewhere.append(thread)
                }
            } else if let shownFolder, folderKey(of: thread) != shownFolder {
                continue
            } else if state == .settled {
                buckets.settled.append(thread)
            } else if thread.isPinned {
                buckets.pinned.append(thread)
            } else if workingShelfEnabled && [.working, .waiting, .unreachable].contains(state) {
                buckets.working.append(thread)
            } else {
                buckets.active.append(thread)
            }
        }
        buckets.settled.sort { ($0.settledAt ?? $0.updatedAt) > ($1.settledAt ?? $1.updatedAt) }
        return buckets
    }

    @discardableResult
    func settleThread(_ id: UUID) -> Bool {
        guard let index = threadIndex(id), canSettle(_threads[index]) else { return false }
        guard !isBlank(_threads[index]) else {
            deleteThread(id)
            return true
        }
        settle(at: index, now: Date())
        save()
        return true
    }

    func settleAllDone(in spaceID: UUID? = nil) {
        var changed = false
        let now = Date()
        for index in _threads.indices {
            let thread = _threads[index]
            let state = effectiveLifecycleState(of: thread)
            guard !thread.isArchived, !thread.isPinned, canSettle(thread),
                spaceID == nil || self.spaceID(of: thread) == spaceID,
                state == .unreadDone || state == .failed
            else { continue }
            settle(at: index, now: now)
            changed = true
        }
        if changed { save() }
    }

    private func settle(at index: Int, now: Date) {
        let id = _threads[index].id
        memoryLearner?.flushLearning(in: id)
        restartLedger?.remove(id)
        withMutation(keyPath: \.threads) {
            _threads[index].settledAt = now
            _threads[index].hasUnread = false
            _threads[index].isPinned = false
        }
        markIndexDirty()
        syncShellStatusIfChanged()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if let self, threadMetadata(id)?.settledAt == now { onThreadOver?(id) }
        }
        shown = shown.filter { $0.value != .chat(id) }
        tellMac(of: id) { $0.isSettled = true }
    }

    func setViewedThread(
        _ threadID: UUID?, forSurface surfaceID: UUID, in placement: AskSurfacePlacement? = nil
    ) {
        if let threadID, let placement {
            lastPlacementByThreadID[threadID] = placement
            lastSurfacePlacement = placement
        }
        guard viewedThreadBySurface[surfaceID] != threadID else { return }
        viewedThreadBySurface[surfaceID] = threadID
        if let threadID {
            ensureChatLoaded(threadID)
            if isPersonHere { markRead(threadID) }
        }
        deviceLink.bridge.publishPresence()
        evictColdThreadsIfNeeded()
    }

    /// Where `threadID` was last viewed on this Mac, or the surface last used for Ask when it came from another device.
    func preferredPlacement(for threadID: UUID) -> AskSurfacePlacement? {
        lastPlacementByThreadID[threadID] ?? lastSurfacePlacement
    }

    func viewedSessions(on host: UUID?) -> Set<UUID> {
        guard isPersonHere else { return [] }
        return Set(
            viewedThreadBySurface.values.compactMap { id in
                guard let thread = threadMetadata(id), thread.hostDeviceID == host, isVisible(thread) else {
                    return nil
                }
                return host == nil ? thread.id : thread.remoteSessionID
            })
    }

    func setViewedThreads(_ ids: Set<UUID>, onDevice deviceID: UUID, until expiry: Date = .distantFuture) {
        let prior = viewedThreadsByDevice[deviceID]
        let previous = prior.flatMap { $0.expires > .now ? $0.sessions : nil } ?? []
        guard prior != nil || !ids.isEmpty else { return }
        viewedThreadsByDevice[deviceID] = ids.isEmpty ? nil : (ids, expiry)
        guard previous != ids else { return }
        for id in ids.subtracting(previous) {
            if let meta = threadMetadataSnapshot(id), meta.isCold {
                requestAsyncHydration(id)
            } else {
                touchHydrated(id)
            }
            markRead(id)
        }
        evictColdThreadsIfNeeded()
    }

    func isViewedOnScreen(_ id: UUID) -> Bool {
        viewedThreadsByDevice.values.contains { $0.expires > .now && $0.sessions.contains(id) }
            || isPersonHere && viewedThreadBySurface.values.contains(id)
    }

    // MARK: - Actions - Shell Summaries

    private func makeShellSummary(of thread: BrowserAskThread) -> AskShellThreadSummary {
        let lastTurn = thread.turns.last
        let lookup = spaceIDForTab ?? { _ in nil }
        let subagents = subagentSummarySnapshot(for: thread.id)
        let state = effectiveLifecycleState(of: thread, subagents: subagents)
        return AskShellThreadSummary(
            id: thread.id,
            title: thread.title,
            hostDeviceID: thread.hostDeviceID,
            remoteSessionID: thread.remoteSessionID,
            providerID: thread.providerID,
            lastTurnProviderID: thread.activeColdSummary?.lastTurnProviderID ?? lastTurn?.providerID,
            spaceID: thread.spaceID,
            boundTabID: thread.boundTabID,
            isRunning: thread.isRunning,
            isSettled: state == .settled,
            isArchived: thread.isArchived,
            isPinned: thread.isPinned,
            hasUnread: thread.hasUnread,
            hasTurns: thread.hasTurns,
            hasPendingSecretPrompt: thread.hasPendingSecretPrompt,
            isReconnecting: thread.runningTurn?.isReconnecting == true,
            leaseHeldByUser: thread.leaseHeldByUser,
            lifecycleState: state,
            canSettle: !thread.isSettled && state.settleBlocker == nil,
            updatedAt: thread.updatedAt,
            lastTurnState: thread.activeColdSummary?.lastTurnState ?? lastTurn?.state,
            hasPendingBackgroundWork: subagents.isWaitingForBackground,
            waitingSince: subagents.waitingSince,
            hasChildPendingApproval: subagents.hasChildPendingApproval,
            activeSubagentCount: subagents.activeCount,
            totalSubagentCount: subagents.totalCount,
            touchedSpaceIDs: thread.touchedSpaceIDs(spaceIDForTab: lookup))
    }

    private func syncShellStatusIfChanged() {
        let next = _threads.map(makeShellSummary(of:))
        guard next != lastShellStatusSnapshot else { return }
        lastShellStatusSnapshot = next
        shellStatusVersion &+= 1
    }

    private func filteredShellStatusThreads(in spaceID: UUID?) -> [BrowserAskThread] {
        _threads
            .filter {
                !$0.isArchived && !$0.isEphemeralOffload && $0.isListedChat
                    && effectiveLifecycleStateSnapshot(of: $0).surfacesInShellStatus
                    && isVisible($0) && (spaceID == nil || self.spaceID(of: $0) == spaceID)
            }
            .sorted { lhs, rhs in
                let lr = effectiveLifecycleStateSnapshot(of: lhs).shellStatusRank
                let rr = effectiveLifecycleStateSnapshot(of: rhs).shellStatusRank
                return lr != rr ? lr < rr : lhs.updatedAt > rhs.updatedAt
            }
    }

    func shellSummary(for id: UUID) -> AskShellThreadSummary? {
        _ = shellStatusVersion
        guard let index = threadIndex(id), !_threads[index].isEphemeralOffload else { return nil }
        return makeShellSummary(of: _threads[index])
    }

    func shellVisibleSummary(_ id: UUID) -> AskShellThreadSummary? {
        _ = shellStatusVersion
        guard let index = threadIndex(id) else { return nil }
        let thread = _threads[index]
        guard !thread.isEphemeralOffload, isVisible(thread) else { return nil }
        return makeShellSummary(of: thread)
    }

    func shellSpaceID(of summary: AskShellThreadSummary) -> UUID? {
        homeSpaceID.map { $0(summary.spaceID) } ?? summary.spaceID
    }

    func shellCurrentSummary(in spaceID: UUID?) -> AskShellThreadSummary? {
        _ = shellStatusVersion
        guard let spaceID, areUnlocked([spaceID]), shown[spaceID] != .new else { return nil }
        if case .chat(let id) = shown[spaceID],
            let index = threadIndex(id),
            !_threads[index].isEphemeralOffload,
            isVisible(_threads[index]),
            self.spaceID(of: _threads[index]) == spaceID
        {
            return makeShellSummary(of: _threads[index])
        }
        return _threads.first {
            !$0.isArchived && !$0.isEphemeralOffload && $0.isListedChat && isVisible($0) && !$0.isSettled
                && self.spaceID(of: $0) == spaceID
        }.map(makeShellSummary(of:))
    }

    /// Search the Space across all hosts using only the metadata kept for cold chats.
    func sidebarChats(in spaceID: UUID, matching query: String) -> TriageBuckets {
        _ = shellStatusVersion
        var result = TriageBuckets()
        for chat in _threads {
            guard chat.isListedChat, !chat.isArchived, !chat.isEphemeralOffload,
                self.spaceID(of: chat) == spaceID, isVisible(chat),
                query.isEmpty || chat.title.localizedStandardContains(query)
                    || chat.contextLabel?.localizedStandardContains(query) == true
                    || chat.shortLiveSummary.localizedStandardContains(query)
                    || chat.turns.last?.promptPreview.localizedStandardContains(query) == true
            else { continue }
            let state = effectiveLifecycleStateSnapshot(of: chat)
            if state == .settled {
                result.settled.append(chat)
            } else if chat.isPinned {
                result.pinned.append(chat)
            } else if state.showsSpinner || state == .needsInput || state == .waiting {
                result.working.append(chat)
            } else {
                result.active.append(chat)
            }
        }
        result.settled.sort { ($0.settledAt ?? $0.updatedAt) > ($1.settledAt ?? $1.updatedAt) }
        return result
    }

    func shellStatusSummaries(in spaceID: UUID? = nil) -> [AskShellThreadSummary] {
        _ = shellStatusVersion
        return filteredShellStatusThreads(in: spaceID).map(makeShellSummary(of:))
    }

    func shellOfferedTitle(for id: UUID, in spaceID: UUID?, hasLockedSpace: Bool) -> String? {
        _ = shellStatusVersion
        guard let spaceID, let index = threadIndex(id) else { return nil }
        let thread = _threads[index]
        guard !thread.isArchived, !thread.isEphemeralOffload, self.spaceID(of: thread) == spaceID else { return nil }
        let visible = (isSpaceLocked != nil && !hasLockedSpace) || isVisible(thread)
        return visible ? thread.title : nil
    }

    func shellStatusThreads(in spaceID: UUID? = nil) -> [BrowserAskThread] {
        _ = shellStatusVersion
        return filteredShellStatusThreads(in: spaceID)
    }

    func unsettleThread(_ id: UUID) {
        guard threadMetadata(id)?.settledAt != nil else { return }
        update(id, touch: false, content: false) { $0.settledAt = nil }
        tellMac(of: id) { $0.isSettled = false }
    }

    func undoSettle(of chat: BrowserAskThread) {
        update(chat.id, touch: false, content: false) {
            $0.settledAt = nil
            $0.isPinned = chat.isPinned
            $0.hasUnread = chat.hasUnread
        }
        tellMac(of: chat.id) {
            $0.isSettled = false
            $0.isPinned = chat.isPinned
            $0.isUnread = chat.hasUnread
        }
    }

    func markUnread(_ id: UUID) {
        guard threadMetadata(id)?.hasCompletedRun == true else { return }
        update(id, touch: false, content: false) {
            $0.hasUnread = true
            $0.settledAt = nil
        }
        tellMac(of: id) { $0.isUnread = true }
    }

    func markRead(_ id: UUID) {
        guard threadMetadata(id)?.hasUnread == true else { return }
        update(id, touch: false, content: false) { $0.hasUnread = false }
        tellMac(of: id) { $0.isUnread = false }
    }

    func renameThread(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        titleTasks.removeValue(forKey: id)?.cancel()
        update(id, content: false) {
            $0.title = title
            $0.awaitsTitle = false
        }
        tellMac(of: id) { $0.title = title }
    }

    func deleteThread(_ id: UUID) {
        let existing = thread(id)
        memoryLearner?.discardLearning(in: id)
        restartLedger?.remove(id)
        tellMac(of: id) { $0.isDeleted = true }
        let runningRemoteStop: (turnID: UUID, sessionID: UUID?, hostID: UUID)?
        if let existing {
            if let turn = existing.runningTurn {
                cancelStreamingTurn(turn.id, in: id, flush: false)
                turnEnded(turn.id, in: id)
                runningRemoteStop = existing.hostDeviceID.map { (turn.id, existing.remoteSessionID, $0) }
            } else {
                runningRemoteStop = nil
            }
            for turn in existing.turns {
                for approval in turn.pendingApprovals { answerDeliveries[approval.id] = nil }
            }
        } else {
            runningRemoteStop = nil
        }
        previewTabIDs[id] = nil
        onThreadOver?(id)
        // Whoever deleted a subagent's chat wants no word of it, and its own subagents go with it.
        if let (parentID, task) = delegatedTask(of: id) {
            changeTask(task.id, in: parentID) { $0.delivery.dispose() }
            sync(task, in: parentID, as: .cancelled())
        }
        let children = childThreads(of: id).map(\.id)
        cancelAllPendingWork(in: id)
        let turns = existing?.turns ?? []
        withMutation(keyPath: \.threads) {
            _threads.removeAll { $0.id == id }
        }
        indexesDirty = true
        syncShellStatusIfChanged()
        markDeleted(id)
        forgetPictures(of: id)
        forgetWorks(of: turns)
        forgetThreadState(id)
        local?.forget(threadID: id)
        if let remoteStop = runningRemoteStop {
            let remoteBackend = remote
            Task {
                await remoteBackend.stop(
                    threadID: id, turnID: remoteStop.turnID, remoteSessionID: remoteStop.sessionID,
                    hostDeviceID: remoteStop.hostID)
                remoteBackend.forget(threadID: id)
            }
        } else {
            remote.forget(threadID: id)
        }
        shown = shown.filter { $0.value != .chat(id) }
        for child in children { deleteThread(child) }
        save()
    }

    private func forgetThreadState(_ id: UUID) {
        composers[id] = nil
        persistDraft(for: id)
        readingPlaces[id] = nil
        offers[id] = nil
        clearedWorkspaces.remove(id)
        leaseGates.removeValue(forKey: id)
        askedCompactLimits.removeValue(forKey: id)
        lastPlacementByThreadID.removeValue(forKey: id)
        titleTasks.removeValue(forKey: id)?.cancel()
    }

    func discardIfBlank(_ id: UUID, leaving surfaceID: UUID) {
        guard let thread = threadMetadata(id), isBlank(thread),
            !viewedThreadBySurface.contains(where: { $0.key != surfaceID && $0.value == id })
        else { return }
        let space = shown.first { $0.value == .chat(id) }?.key
        deleteThread(id)
        showNew(in: space)
    }

    private func isBlank(_ thread: BrowserAskThread) -> Bool {
        !thread.hasTurns && !thread.isPinned && thread.remoteSessionID == nil
            && thread.workspacePath == nil
            && draft(for: thread.id).allSatisfy(\.isWhitespace) && composers[thread.id]?.page == nil
            && attachedTabs(for: thread.id).isEmpty && attachments(for: thread.id).isEmpty
            && elements(for: thread.id).isEmpty && pageErrors(for: thread.id) == nil && thread.queue.isEmpty
    }

    func setWorkspace(_ path: String?, for id: UUID) {
        let path = path?.isEmpty == false ? path : nil
        if path == nil { clearedWorkspaces.insert(id) } else { clearedWorkspaces.remove(id) }
        update(id, content: false) {
            if $0.workspacePath != path { $0.isFolderAgents = false }
            $0.workspacePath = path
        }
    }

    @discardableResult
    func startTask(
        prompt: String, page: BrowserAskPageContext? = nil, tabID: UUID? = nil, spaceID: UUID? = nil,
        hostDeviceID: UUID? = nil, select: Bool = true
    ) -> BrowserAskThread {
        let thread = startThread(in: spaceID, on: hostDeviceID, select: select, adoptsUnsavedComposer: false)
        bindThread(thread.id, toTab: tabID)
        send(prompt, in: thread.id, page: page)
        return self.thread(thread.id) ?? thread
    }

    func setHost(_ hostDeviceID: UUID?, for id: UUID) {
        guard threadMetadata(id)?.isRunning == false else { return }
        if threadMetadata(id)?.hostDeviceID != hostDeviceID { clearedWorkspaces.remove(id) }
        let defaults = defaultSelection(for: hostDeviceID)
        update(id, content: true) {
            if $0.hostDeviceID != nil, $0.hostDeviceID != hostDeviceID { $0 = $0.archived }
            if $0.hostDeviceID != hostDeviceID {
                $0.workspacePath = nil
                $0.providerID = defaults.providerID
                $0.modelID = defaults.modelID
                $0.effortID = defaults.effortID
            }
            $0.hostDeviceID = hostDeviceID
            $0.remoteSessionID = nil
        }
        if let hostDeviceID, macModels[hostDeviceID]?.snapshot == nil {
            Task { [weak self] in await self?.refreshRemoteProviders(for: hostDeviceID) }
        }
    }

    func setModel(providerID: String?, modelID: String?, effortID: String?, for id: UUID) {
        let targetHostID = threadMetadata(id)?.hostDeviceID
        update(id, content: false) {
            $0.providerID = providerID
            $0.modelID = modelID
            $0.effortID = effortID
        }
        if let targetHostID {
            macModels[targetHostID, default: .init()].providerID = providerID
            macModels[targetHostID]?.modelID = modelID
            macModels[targetHostID]?.effortID = effortID
            saveMacModels()
        }
        // What a model doesn't offer isn't the person's choice of level for it.
        if let effortID, let providerID,
            let model = provider(providerID, for: targetHostID)?.models.first(where: { $0.id == modelID }),
            model.efforts.contains(where: { $0.id == effortID })
        {
            rememberEffort(effortID, for: model.id, of: providerID, on: targetHostID)
        }
    }

    // MARK: - Actions - Turns

    @discardableResult
    func send(
        _ prompt: String, in id: UUID, page: BrowserAskPageContext? = nil, attachments: [BrowserAskAttachment] = [],
        turnID: UUID? = nil, clearsPendingAttachments: Bool = true, continues: Bool = false,
        supportsHandwriting: Bool = false, wakeNotification: AskWakeNotification? = nil, allowOffload: Bool = true,
        startedBy starterID: UUID? = nil, allowsProviderFallback: Bool = true, handoffContext: String? = nil
    ) -> Bool {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.saysSomething(prompt, page, attachments) else { return false }
        if let current = threadMetadataSnapshot(id), current.isCold, isThreadHydrating(id) { return false }
        hydrateInPlace(id, waitForPendingWrite: true)
        guard let thread = threadMetadata(id), !thread.isCold else { return false }
        isSuspended = false
        // A chat that wakes itself, or that another one started, is followed from wherever that one is.
        if let starterID = starterID ?? (wakeNotification == nil ? nil : id) {
            if askedElsewhere.contains(starterID) { askedElsewhere.insert(id) }
        } else {
            askedElsewhere.remove(id)
        }
        if clearsPendingAttachments && wakeNotification == nil {
            composers[id] = .init(draft: draft(for: id))
            persistDraft(for: id)
        }
        let replaced = thread.runningTurn
        if let replaced {
            if clearsPendingAttachments && wakeNotification == nil,
                draft(for: id).trimmingCharacters(in: .whitespacesAndNewlines) == prompt
            {
                composers[id] = nil
                persistDraft(for: id)
            }
            cancelStreamingTurn(replaced.id, in: id, flush: true)
            endTurn(replaced.id, in: id, as: .redirected, steps: .interrupted)
        }
        dismissSuggestion(for: id)
        let priorTurns = thread.turns.filter { !$0.state.isRunning }
        let (turnProviderID, turnModelID, turnEffortID) = resolvedSelection(
            of: thread, allowsProviderFallback: allowsProviderFallback)
        let turnModelTitle = initialModelTitle(
            providerID: turnProviderID, modelID: turnModelID, hostDeviceID: thread.hostDeviceID)
        let turn = BrowserAskTurn(
            id: turnID ?? UUID(), prompt: prompt, providerID: turnProviderID, modelID: turnModelID,
            modelTitle: turnModelTitle, host: .init(deviceID: thread.hostDeviceID), attachedPage: page,
            isSteered: replaced != nil, attachments: attachments, wakeNotification: wakeNotification)
        let clearsWorkspace = clearedWorkspaces.remove(id) != nil
        if thread.hostDeviceID == nil, !thread.isFolderAgents,
            thread.workspacePath != nil || thread.turns.isEmpty || clearsWorkspace
        {
            lastFolders[thread.spaceID] = thread.workspacePath
        }
        if thread.hostDeviceID == nil, thread.turns.isEmpty, let path = thread.workspacePath,
            case var settings = entry(of: AskFolder(path: path)).settings, settings.isRemoved == true
        {
            settings.isRemoved = nil
            keep(settings, for: path)
        }
        update(id, content: true) {
            if $0.turns.isEmpty, $0.awaitsTitle, wakeNotification == nil, !prompt.isEmpty {
                $0.title = ChatTitle.local(for: BrowserAskTurn.shown(of: prompt))
            }
            Self.fillSelection((turnProviderID, turnModelID, turnEffortID), in: &$0)
            $0.turns.append(turn)
            $0.isArchived = false
            $0.settledAt = nil
            $0.hasUnread = false
            $0.leaseHeldByUser = false
            $0.remoteIsWorking = $0.hostDeviceID != nil
        }
        if let (parentID, task) = delegatedTask(of: id), task.stoppedThere == false {
            changeTask(task.id, in: parentID) { $0.stoppedThere = nil }
        }
        beginLease(id)
        workingFreely.remove(id)
        if thread.hostDeviceID == nil, thread.workspacePath != nil, permissions(of: id).worksFreely {
            workingFreely.insert(id)
        }
        let stoppedNote =
            wakeNotification == nil ? orchestration.stoppedTasksNoteByThread.removeValue(forKey: id) : nil
        let basePrompt = page?.modelPrompt(for: prompt, onThisMac: thread.hostDeviceID == nil) ?? prompt
        let modelPrompt = stoppedNote.map { basePrompt + BrowserAskTurn.contextMarker + $0 } ?? basePrompt
        let forwardedTrustDial: TrustDialMode? = thread.hostDeviceID != nil ? thread.delegatedTrustCeiling : nil
        let forwardedDepth: Int? = thread.hostDeviceID != nil && thread.delegatedDepth > 0 ? thread.delegatedDepth : nil
        let delegation: RemoteChatDelegation? =
            if thread.hostDeviceID != nil, let origin = thread.delegatedFrom, let taskID = thread.delegatedTaskID {
                {
                    #if os(macOS)
                        let baseCommit =
                            orchestration.delegatedGitRecords[taskID]?.baseCommit
                            ?? delegatedTask(taskID)?.task.baseCommit
                        let resultRef = baseCommit != nil ? DelegatedGitWire.resultRef(for: taskID) : nil
                        return .init(
                            from: origin, taskID: taskID, title: thread.title, role: thread.delegatedRole,
                            usesWorktree: thread.delegatedBranch != nil,
                            baseCommit: baseCommit, resultRef: resultRef)
                    #else
                        return .init(
                            from: origin, taskID: taskID, title: thread.title, role: thread.delegatedRole,
                            usesWorktree: thread.delegatedBranch != nil)
                    #endif
                }()
            } else { nil }
        start(
            BrowserAskTurnRequest(
                threadID: id, turnID: turn.id,
                prompt: modelPrompt,
                steer: replaced != nil, providerID: turnProviderID, modelID: turnModelID, effortID: turnEffortID,
                workspacePath: thread.workspacePath, clearWorkspace: clearsWorkspace,
                hostDeviceID: thread.hostDeviceID, remoteSessionID: thread.remoteSessionID, page: page,
                boundTabID: Self.sharedTab(of: thread), spaceID: thread.spaceID, attachments: attachments,
                priorTurns: priorTurns,
                command: offer(for: id).commands.contains { $0.isRun(by: prompt) } ? prompt : nil,
                personWords: (priorTurns + [turn]).map(\.personWords).joined(separator: "\n"),
                personRequest: ((continues ? Self.turnsGoneOnWith(in: priorTurns) : []) + [turn]).map(\.personWords)
                    .joined(separator: "\n"),
                takenOutPages: thread.takenOut.pages, supportsHandwriting: supportsHandwriting,
                trustDial: forwardedTrustDial, delegatedDepth: forwardedDepth, delegation: delegation,
                compactLimit: compactLimit(of: id), handoffContext: handoffContext),
            allowOffload: allowOffload, allowsProviderFallback: allowsProviderFallback)
        return true
    }

    /// The limit chat `id` runs under: the one its device sent along, which the subagents it starts here share, else
    /// this device's own.
    func compactLimit(of id: UUID) -> AskCompactionLimit? {
        if let asked = askedCompactLimits[id] { return asked }
        return threadMetadata(id)?.parentThreadID.map { compactLimit(of: $0) } ?? .saved()
    }

    /// The turn that goes on now, with the ones it went on from itself, back to what the person asked for.
    private static func turnsGoneOnWith(in priorTurns: [BrowserAskTurn]) -> ArraySlice<BrowserAskTurn> {
        var start = max(priorTurns.count - 1, 0)
        while start > 0, priorTurns[start].displayPrompt == BrowserAskTurn.continueWords,
            priorTurns[start - 1].endedByQuit
        {
            start -= 1
        }
        return priorTurns[start...]
    }

    private static func saysSomething(
        _ prompt: String, _ page: BrowserAskPageContext?, _ attachments: [BrowserAskAttachment] = []
    ) -> Bool {
        !prompt.isEmpty || page?.quotes?.isEmpty == false || page?.elements?.isEmpty == false || !attachments.isEmpty
    }

    private static func fillSelection(
        _ sel: (providerID: String?, modelID: String?, effortID: String?), in thread: inout BrowserAskThread
    ) {
        thread.providerID = thread.providerID ?? sel.providerID
        guard thread.providerID == sel.providerID else { return }
        thread.modelID = thread.modelID ?? sel.modelID
        if thread.modelID == sel.modelID { thread.effortID = thread.effortID ?? sel.effortID }
    }

    func start(
        _ request: BrowserAskTurnRequest, tries: Int = 0, allowOffload: Bool = true,
        allowsProviderFallback: Bool = true
    ) {
        let id = request.threadID
        let turnID = request.turnID
        let startGeneration = currentCancellationGeneration(for: id)
        if runsLocally, request.hostDeviceID == nil, !hasFoundProviders {
            running[turnID] = Task { [weak self] in
                await self?.refreshProviders()
                guard let self, !Task.isCancelled, self.running[turnID] != nil,
                    self.currentCancellationGeneration(for: id) == startGeneration
                else { return }
                self.launchTurn(
                    request, tries: tries, allowOffload: allowOffload,
                    allowsProviderFallback: allowsProviderFallback, startGeneration: startGeneration)
            }
            return
        }
        launchTurn(
            request, tries: tries, allowOffload: allowOffload,
            allowsProviderFallback: allowsProviderFallback, startGeneration: startGeneration)
    }

    private func launchTurn(
        _ request: BrowserAskTurnRequest, tries: Int, allowOffload: Bool,
        allowsProviderFallback: Bool, startGeneration: UInt64
    ) {
        let id = request.threadID
        let turnID = request.turnID
        var effectiveRequest = request
        if effectiveRequest.hostDeviceID == nil,
            effectiveRequest.modelID == nil
                || (effectiveRequest.providerID.map({
                    allowsProviderFallback && !Self.isOnDeviceOnlyProvider($0) && !mayRun($0, on: nil)
                }) ?? true),
            let currentThread = threadMetadata(id)
        {
            let sel = resolvedSelection(of: currentThread, allowsProviderFallback: allowsProviderFallback)
            (effectiveRequest.providerID, effectiveRequest.modelID, effectiveRequest.effortID) = sel
            if sel.providerID != nil || sel.modelID != nil {
                if currentThread.providerID == nil
                    || (currentThread.providerID == sel.providerID && currentThread.modelID == nil)
                {
                    update(id, touch: false, content: false) { Self.fillSelection(sel, in: &$0) }
                }
                let title = initialModelTitle(providerID: sel.providerID, modelID: sel.modelID, hostDeviceID: nil)
                setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) {
                    ($0.providerID, $0.modelID) = (sel.providerID, sel.modelID)
                    if let title { $0.modelTitle = title }
                }
            }
        }
        var isOffloadedDispatch = false
        #if os(macOS)
            if allowOffload, tries == 0, runsLocally, effectiveRequest.hostDeviceID == nil,
                !effectiveRequest.isRunningThere, !effectiveRequest.isOffloaded,
                !effectiveRequest.steer, effectiveRequest.priorTurns.isEmpty,
                (threadMetadata(id)?.turns.count ?? 0) <= 1,
                // A subagent runs on the Mac it was given to and no other.
                threadMetadata(id)?.isDelegatedChild != true,
                !Self.isOnDeviceOnlyProvider(effectiveRequest.providerID),
                !Self.isOnDeviceOnlyProvider(threadMetadata(id)?.providerID),
                let isPrivateSpace, let isSpaceLocked,
                UserDefaults.standard.object(forKey: Self.autoOffloadDefaultsKey) as? Bool ?? false
            {
                let activeLocalTurns = _threads.count {
                    $0.hostDeviceID == nil && $0.isRunning && $0.runningTurn?.id != turnID
                }
                let localLoad =
                    localHostLoadProvider?()
                    ?? AskConcurrencyBudget.hostLoad(activeTurns: activeLocalTurns, pressure: memoryPressure())
                if localLoad.isOverloaded {
                    let currentThread = threadMetadata(id)
                    let lookup = spaceIDForTab ?? { _ in nil }
                    let touchedSpaces = currentThread?.touchedSpaceIDs(spaceIDForTab: lookup) ?? []
                    let requestPageSpaces = effectiveRequest.page?.spaceIDs(spaceIDForTab: lookup) ?? []
                    let allSpaceIDs = touchedSpaces.union(requestPageSpaces)
                    let knownSpaceIDs = Set(([effectiveRequest.spaceID] + Array(allSpaceIDs)).compactMap(\.self))
                    let hasUnresolvedBoundTab =
                        [currentThread?.boundTabID, effectiveRequest.boundTabID].compactMap(\.self).contains {
                            lookup($0) == nil
                        }
                    let hasUnresolvedPageContent =
                        (effectiveRequest.page?.hasUnresolvedSpaceContent == true)
                        || (currentThread?.turns.contains {
                            $0.attachedPage?.hasUnresolvedSpaceContent == true
                        } == true)
                    let hasUnresolvedSpace =
                        effectiveRequest.spaceID == nil || allSpaceIDs.contains(nil) || hasUnresolvedBoundTab
                        || hasUnresolvedPageContent
                    let privateSpace = knownSpaceIDs.contains { isPrivateSpace($0) }
                    let lockedSpace = knownSpaceIDs.contains { isSpaceLocked($0) }
                    let hasLocalFolder = effectiveRequest.workspacePath?.isEmpty == false
                    let hasBoundTab = (currentThread?.boundTabID != nil) || (effectiveRequest.boundTabID != nil)
                    // What a picked element names is on this Mac.
                    let hasAttachments =
                        !effectiveRequest.attachments.isEmpty || effectiveRequest.page?.elements?.isEmpty == false
                    if !hasUnresolvedSpace, !hasBoundTab, !hasAttachments,
                        let target = offloadTarget(
                            forSpaceID: effectiveRequest.spaceID,
                            isPrivateSpace: privateSpace,
                            isLockedSpace: lockedSpace,
                            hasLocalFolder: hasLocalFolder,
                            providerID: effectiveRequest.providerID),
                        let targetID = target.id
                    {
                        effectiveRequest.hostDeviceID = targetID
                        effectiveRequest.remoteSessionID = nil
                        effectiveRequest.trustDial = dial(of: id)
                        effectiveRequest.delegatedDepth = currentThread?.delegatedDepth ?? 0
                        effectiveRequest.isOffloaded = true
                        isOffloadedDispatch = true
                        setTurn(turnID, in: id, syncsShell: false) {
                            $0.host = BrowserAskTurn.Host(deviceID: targetID, isOffloaded: true)
                        }
                    }
                }
            }
        #endif
        let dispatchedRequest = effectiveRequest
        if dispatchedRequest.hostDeviceID == nil, let thread = threadMetadata(id), !touchesPrivateSpace(thread) {
            restartLedger?.begin(turnID, in: thread)
        } else {
            restartLedger?.remove(id)
        }
        let offloaded = isOffloadedDispatch
        let events = backend(for: dispatchedRequest.hostDeviceID).run(dispatchedRequest)
        let batcher = AskDeltaBatcher(interval: Self.deltaBatchInterval) { [weak self] text, reasoning, output in
            self?.applyBufferedDeltas(text: text, reasoning: reasoning, output: output, to: turnID, in: id)
        }
        activeDeltaBatchers[id] = batcher
        running[turnID] = Task { [weak self] in
            var delay: Duration?
            var sawRemoteSession = false
            defer {
                batcher.cancel()
                if self?.activeDeltaBatchers[id] === batcher { self?.activeDeltaBatchers.removeValue(forKey: id) }
                if offloaded { self?.offloadedSessions.removeValue(forKey: turnID) }
            }
            for await event in events {
                guard !Task.isCancelled else { return }
                guard delay == nil else { continue }
                if case .remoteSession(let sessionID) = event {
                    sawRemoteSession = true
                    if offloaded {
                        self?.offloadedSessions[turnID] = sessionID
                        continue
                    }
                }
                switch event {
                case .offloadUnavailable where offloaded && !sawRemoteSession:
                    batcher.cancel()
                    self?.setTurn(turnID, in: id, syncsShell: false) {
                        $0.host = BrowserAskTurn.Host(deviceID: nil, isOffloaded: nil)
                        $0.isReconnecting = false
                    }
                    self?.start(
                        request, tries: tries, allowOffload: false, allowsProviderFallback: allowsProviderFallback)
                    return
                case .failed(let message)
                where dispatchedRequest.hostDeviceID == nil && AskFailure(message).passesByItself:
                    batcher.flushNow()
                    delay = self?.reconnectDelays.dropFirst(tries).first
                    if delay == nil { self?.apply(event, to: turnID, in: id) }
                case .textDelta(let text): batcher.appendText(text)
                case .reasoningDelta(let text): batcher.appendReasoning(text)
                case .stepOutput(let step, let chunk): batcher.appendOutput(chunk, of: step)
                case .offloadUnavailable: break
                case .lost:
                    batcher.flushNow()
                    self?.apply(event, to: turnID, in: id)
                    return
                default:
                    batcher.flushNow()
                    self?.apply(event, to: turnID, in: id)
                }
            }
            batcher.flushNow()
            guard let delay else {
                self?.finish(turnID, in: id, generation: startGeneration)
                return
            }
            self?.setTurn(turnID, in: id) {
                $0.isReconnecting = true
                Self.settleUnfinishedSteps(of: &$0, as: .interrupted)
            }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.reconnect(dispatchedRequest, tries: tries + 1)
        }
    }

    private func reconnect(_ request: BrowserAskTurnRequest, tries: Int) {
        guard let turn = thread(request.threadID)?.runningTurn, turn.id == request.turnID else { return }
        var request = request
        request.steer = false
        if !turn.steps.isEmpty {
            var history = turn
            history.state = .stopped
            history.endedByQuit = true
            request.prompt = BrowserAskTurn.reconnectPrompt
            request.command = nil
            request.priorTurns = request.priorTurns.filter { $0.id != turn.id } + [history]
        }
        setTurn(turn.id, in: request.threadID) {
            $0.isReconnecting = false
            if $0.steps.isEmpty {
                $0.reply = ""
                $0.reasoning = ""
            } else if !$0.reply.isEmpty {
                $0.reply += "\n\n"
            }
        }
        start(request, tries: tries, allowOffload: false)
    }

    func retry(_ turnID: UUID, in id: UUID) {
        guard let thread = thread(id), sendBlocker(in: thread) == nil,
            let turn = thread.turns.last, turn.id == turnID,
            turn.state.failureMessage != nil || turn.state == .stopped
        else { return }
        if turn.state.failureMessage != nil { update(id, touch: false, content: false) { $0.isQueuePaused = false } }
        send(turn.prompt, in: id, page: resentPage(of: turn, in: thread), attachments: turn.attachments)
    }

    private func resentPage(of turn: BrowserAskTurn, in thread: BrowserAskThread) -> BrowserAskPageContext? {
        guard thread.omitsPage, let page = turn.attachedPage, page.selection == nil else { return turn.attachedPage }
        var rest = BrowserAskPageContext(link: nil, title: "", sources: page.tabs)
        rest.quotes = page.quotes
        rest.elements = page.elements
        rest.errors = page.errors
        return page.tabs.isEmpty && turn.quotes.isEmpty && page.elements?.isEmpty != false && page.errors == nil
            ? nil : rest
    }

    func continueTurn(_ turnID: UUID, in id: UUID) {
        guard let thread = thread(id), sendBlocker(in: thread) == nil,
            let turn = thread.turns.last, turn.id == turnID, turn.endedByQuit
        else { return }
        goOn(from: turn, in: thread, saying: BrowserAskTurn.continuePrompt)
    }

    /// Goes on with `turn`, which a quit cut short, in a new one.
    func goOn(from turn: BrowserAskTurn, in thread: BrowserAskThread, saying prompt: String, as nextID: UUID? = nil) {
        send(
            prompt, in: thread.id, page: resentPage(of: turn, in: thread), attachments: turn.attachments,
            turnID: nextID, clearsPendingAttachments: false, continues: true, allowOffload: nextID == nil)
    }

    func queuedFollowUps(in threadID: UUID) -> [QueuedAskFollowUp] { threadMetadata(threadID)?.queue ?? [] }

    func visibleQueuedFollowUps(in threadID: UUID) -> [QueuedAskFollowUp] {
        guard let thread = threadMetadata(threadID) else { return [] }
        return thread.queue.filter { mayRead($0.page, in: thread) }
    }

    @discardableResult
    func submit(
        prompt: String, steer: Bool = false, in threadID: UUID, page: BrowserAskPageContext? = nil,
        attachments: [BrowserAskAttachment] = [], boundTabID: UUID? = nil, supportsHandwriting: Bool = false
    ) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.saysSomething(trimmed, page, attachments), let existing = threadMetadata(threadID),
            canSubmit(in: existing, page: page, boundTabID: boundTabID)
        else { return false }
        if existing.isCold {
            if isThreadHydrating(threadID) || hasHydrationFailure(threadID) { return false }
            hydrateInPlace(threadID, waitForPendingWrite: true)
            guard let hydrated = threadMetadata(threadID), !hydrated.isCold else { return false }
        }
        guard let ready = threadMetadata(threadID) else { return false }
        if ready.isRunning && !steer {
            if let home = spaceID(of: ready), home != ready.spaceID { place(threadID, in: home) }
            if let boundTabID { bindThread(threadID, toTab: boundTabID) }
            putBack(page, in: threadID)
            return enqueue(trimmed, in: threadID, page: page, attachments: attachments)
        }
        let sent = send(
            trimmed, in: threadID, page: page, attachments: attachments, supportsHandwriting: supportsHandwriting)
        guard sent else { return false }
        if let home = spaceID(of: ready), home != ready.spaceID { place(threadID, in: home) }
        if let boundTabID { bindThread(threadID, toTab: boundTabID) }
        putBack(page, in: threadID)
        return true
    }

    func canSubmit(
        in thread: BrowserAskThread, page: BrowserAskPageContext? = nil, boundTabID: UUID? = nil
    ) -> Bool {
        mayRead(page ?? composers[thread.id]?.page, in: thread)
            && areUnlocked([boundTabID.flatMap { spaceIDForTab?($0) }])
    }

    private func mayRead(_ page: BrowserAskPageContext?, in thread: BrowserAskThread) -> Bool {
        isVisible(thread) && page.map(hasAuthorizedPage) != false
    }

    @discardableResult
    func enqueue(
        _ prompt: String, in threadID: UUID, page: BrowserAskPageContext? = nil,
        attachments: [BrowserAskAttachment] = []
    ) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.saysSomething(trimmed, page, attachments), let thread = threadMetadata(threadID) else {
            return false
        }
        if let waiting = thread.runningTurn?.pendingApprovals, !waiting.isEmpty {
            for approval in waiting { answer(approval.id, allowed: false) }
            return send(trimmed, in: threadID, page: page, attachments: attachments)
        }
        if thread.isRunning {
            composers[threadID] = .init(draft: draft(for: threadID))
            persistDraft(for: threadID)
            changeQueue(of: threadID) {
                $0.append(QueuedAskFollowUp(prompt: trimmed, page: page, attachments: attachments))
            }
            return true
        }
        return send(trimmed, in: threadID, page: page, attachments: attachments)
    }

    @discardableResult
    func editQueuedFollowUp(_ itemID: UUID, in threadID: UUID, prompt: String) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let thread = threadMetadata(threadID),
            let index = thread.queue.firstIndex(where: { $0.id == itemID }),
            Self.saysSomething(text, thread.queue[index].page, thread.queue[index].attachments),
            canSubmit(in: thread, page: thread.queue[index].page)
        else { return false }
        changeQueue(of: threadID) { $0[index].prompt = text }
        return true
    }

    @discardableResult
    func sendQueuedFollowUp(_ itemID: UUID, in threadID: UUID) -> Bool {
        guard let thread = threadMetadata(threadID),
            let item = queuedFollowUps(in: threadID).first(where: { $0.id == itemID }),
            canAutoDispatchQueued(item, in: thread), canSubmit(in: thread, page: item.page)
        else { return false }
        guard
            send(
                item.prompt, in: threadID, page: item.page, attachments: item.attachments,
                clearsPendingAttachments: false)
        else { return false }
        removeQueuedFollowUp(item.id, in: threadID)
        return true
    }

    func removeQueuedFollowUp(_ itemID: UUID, in threadID: UUID) {
        changeQueue(of: threadID) { $0.removeAll { $0.id == itemID } }
    }

    func moveQueuedFollowUp(_ itemID: UUID, to targetID: UUID, in threadID: UUID) {
        let queue = queuedFollowUps(in: threadID)
        guard itemID != targetID, let from = queue.firstIndex(where: { $0.id == itemID }),
            let to = queue.firstIndex(where: { $0.id == targetID })
        else { return }
        changeQueue(of: threadID) { $0.insert($0.remove(at: from), at: to) }
    }

    func resumeQueue(in threadID: UUID) {
        guard threadMetadata(threadID)?.isQueuePaused == true else { return }
        update(threadID, touch: false, content: false) { $0.isQueuePaused = false }
        runNextQueued(in: threadID)
    }

    func canAutoDispatchQueued(_ queued: QueuedAskFollowUp, in thread: BrowserAskThread) -> Bool {
        sendBlocker(in: thread) == nil && mayRead(queued.page, in: thread)
    }

    private func hasAuthorizedPage(_ page: BrowserAskPageContext) -> Bool {
        let spaceIDs = page.spaceIDs(spaceIDForTab: spaceIDForTab ?? { _ in nil })
        return !spaceIDs.contains(nil) && areUnlocked(spaceIDs)
    }

    @discardableResult
    private func runNextQueued(in id: UUID) -> Bool {
        guard let thread = threadMetadata(id), !thread.isRunning, !thread.isQueuePaused, let next = thread.queue.first
        else { return false }
        guard canAutoDispatchQueued(next, in: thread) else {
            pauseQueue(in: id)
            return false
        }
        changeQueue(of: id) { $0.removeFirst() }
        send(next.prompt, in: id, page: next.page, attachments: next.attachments, clearsPendingAttachments: false)
        return true
    }

    private func pauseQueue(in id: UUID) {
        guard let thread = threadMetadata(id), !thread.queue.isEmpty, !thread.isQueuePaused else { return }
        update(id, touch: false, content: false) { $0.isQueuePaused = true }
    }

    private func changeQueue(of id: UUID, _ change: (inout [QueuedAskFollowUp]) -> Void) {
        update(id, touch: false, content: false) {
            change(&$0.queue)
            if $0.queue.isEmpty { $0.isQueuePaused = false }
        }
    }

    func currentCancellationGeneration(for threadID: UUID) -> UInt64 {
        cancellationGeneration[threadID] ?? 1
    }

    func stop(_ id: UUID, turn turnID: UUID? = nil) {
        guard let thread = threadMetadata(id) else { return }
        if let turnID, thread.runningTurn?.id != turnID { return }
        var seen: Set<UUID> = []
        stopDelegatedTasks(from: id, seen: &seen)
    }

    /// Ends the turn chat `id` runs, and turns away what else still comes of it.
    func endRun(of id: UUID) {
        cancellationGeneration[id] = currentCancellationGeneration(for: id) &+ 1
        restartLedger?.remove(id)
        guard let thread = threadMetadata(id), let turn = thread.runningTurn else { return }
        cutShort(turn, in: thread)
    }

    /// Ends `turn` where it is and tells its agent.
    private func cutShort(_ turn: BrowserAskTurn, in thread: BrowserAskThread) {
        let id = thread.id
        pauseQueue(in: id)
        cancelStreamingTurn(turn.id, in: id, flush: true)
        endTurn(turn.id, in: id, as: .stopped, steps: .interrupted)
        save()
        let hostDeviceID = turn.host?.isOffloaded == true ? turn.host?.deviceID : thread.hostDeviceID
        let remoteSessionID =
            turn.host?.isOffloaded == true ? offloadedSessions[turn.id] : thread.remoteSessionID
        let backend = backend(for: hostDeviceID)
        Task {
            await backend.stop(
                threadID: id, turnID: turn.id, remoteSessionID: remoteSessionID,
                hostDeviceID: hostDeviceID)
        }
    }

    func allowAlways(_ approvalID: UUID) {
        guard let context = approvalContext(for: approvalID), context.approval.alwaysTitle != nil else { return }
        if context.thread.hostDeviceID == nil, context.approval.app != nil {
            keepAppAnswer(approvalID, always: true)
        }
        answer(approvalID, allowed: true, always: true)
    }

    func neverAllow(_ approvalID: UUID) {
        keepAppAnswer(approvalID, always: false)
        answer(approvalID, allowed: false)
    }

    private func keepAppAnswer(_ approvalID: UUID, always: Bool) {
        guard let context = approvalContext(for: approvalID) else { return }
        backend(for: context.thread.hostDeviceID).keepAnswer(approvalID: approvalID, always: always)
    }

    /// Answers a question a chat waits on. A yes that signs in on a paired Mac first takes this device's owner, and
    /// the question stays open when they don't prove who they are.
    func answer(
        _ approvalID: UUID, allowed: Bool, always: Bool = false, chosenWorkspacePath: String? = nil,
        isFromLinkedDevice: Bool = false
    ) {
        guard ![.confirming, .sending].contains(answerDeliveries[approvalID]),
            let context = approvalContext(for: approvalID)
        else { return }
        guard allowed, context.approval.usesSavedSignIn else {
            return deliver(approvalID, allowed: allowed, always: always, chosenWorkspacePath: chosenWorkspacePath)
        }
        // A linked device asked its own owner before it passed on a yes.
        guard context.hostDeviceID != nil, !isFromLinkedDevice else {
            // Whoever says yes at this Mac is here, where a sign-in that always asks takes their touch or password.
            if !isFromLinkedDevice { askedElsewhere.remove(context.thread.id) }
            return deliver(approvalID, allowed: true, always: always)
        }
        answerDeliveries[approvalID] = .confirming
        Task {
            let outcome: Result<Bool, Error>
            do {
                outcome = .success(try await authenticator.authenticate(reason: context.approval.summary))
            } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
                outcome = .success(false)
            } catch {
                outcome = .failure(error)
            }
            guard answerDeliveries[approvalID] == .confirming else { return }
            switch outcome {
            case .success(let isOwner):
                answerDeliveries[approvalID] = nil
                // Its Space may have been locked while the person was asked.
                guard isOwner, let now = approvalContext(for: approvalID), isVisible(now.thread) else { return }
                deliver(approvalID, allowed: true, always: always)
            case .failure(let error):
                answerDeliveries[approvalID] = .authFailed(Self.authenticationFailureMessage(for: error))
            }
        }
    }

    private static func authenticationFailureMessage(for error: Error) -> String {
        guard let laError = error as? LAError else {
            let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? String(localized: "Couldn’t verify your identity on this device. Try again.") : detail
        }
        switch laError.code {
        case .passcodeNotSet:
            return String(localized: "Set a passcode on this device to approve sign-ins.")
        case .biometryLockout:
            #if os(macOS)
                return String(localized: "Touch ID is locked. Unlock your Mac with your password, then try again.")
            #else
                return String(localized: "Biometrics are locked. Unlock with your passcode, then try again.")
            #endif
        case .biometryNotEnrolled:
            #if os(macOS)
                return String(
                    localized: "Touch ID isn’t set up. Use your password or set up Touch ID in System Settings.")
            #else
                return String(localized: "Set up Face ID or Touch ID in Settings to approve sign-ins.")
            #endif
        case .biometryNotAvailable:
            return String(localized: "Authentication isn’t available on this device.")
        default:
            let detail = laError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? String(localized: "Couldn’t verify your identity on this device. Try again.") : detail
        }
    }

    private func deliver(_ approvalID: UUID, allowed: Bool, always: Bool, chosenWorkspacePath: String? = nil) {
        guard let context = approvalContext(for: approvalID) else { return }
        let (threadID, hostDeviceID) = (context.thread.id, context.hostDeviceID)
        let isWorkspaceApproval = context.approval.kind != .action
        let backend = backend(for: hostDeviceID)
        var allowed = allowed
        if allowed, !isWorkspaceApproval {
            leaseGates[threadID]?.issueGrant()
            allowed = leaseGates[threadID]?.executeIrreversibleWrite() == true
        }
        let deliver = { [allowed] in
            isWorkspaceApproval
                ? await backend.answerWorkspace(
                    approvalID: approvalID, allowed: allowed, chosenWorkspacePath: chosenWorkspacePath,
                    hostDeviceID: hostDeviceID)
                : await backend.answer(
                    approvalID: approvalID, allowed: allowed, always: always, hostDeviceID: hostDeviceID)
        }
        let receipt = makeApprovalReceipt(
            id: approvalID, approval: context.approval, allowed: allowed, isWorkspaceApproval: isWorkspaceApproval)
        guard let hostDeviceID else {
            commitApprovalRemoval(approvalID, turnID: context.turn.id, threadID: threadID, receipt: receipt)
            Task { _ = await deliver() }
            return
        }
        let generation = macGenerations[hostDeviceID, default: 0]
        guard isCurrent(hostDeviceID, generation) else { return }
        answerDeliveries[approvalID] = .sending
        Task {
            guard isCurrent(hostDeviceID, generation) else { return }
            let delivered = await deliver()
            guard isCurrent(hostDeviceID, generation) else { return }
            if delivered {
                commitApprovalRemoval(approvalID, turnID: context.turn.id, threadID: threadID, receipt: receipt)
            } else {
                answerDeliveries[approvalID] = .failed
            }
        }
    }

    private func approvalContext(for approvalID: UUID) -> (
        thread: BrowserAskThread, turn: BrowserAskTurn, approval: BrowserAskApproval, hostDeviceID: UUID?
    )? {
        guard
            let thread = _threads.first(where: {
                !$0.isCold && $0.turns.last?.pendingApprovals.contains { $0.id == approvalID } == true
            }),
            let turn = thread.turns.last,
            let approval = turn.pendingApprovals.first(where: { $0.id == approvalID })
        else { return nil }
        return (
            thread, turn, approval, turn.host?.isOffloaded == true ? turn.host?.deviceID : thread.hostDeviceID
        )
    }

    private func makeApprovalReceipt(
        id approvalID: UUID, approval: BrowserAskApproval, allowed: Bool, isWorkspaceApproval: Bool
    ) -> BrowserAskActionReceipt? {
        if isWorkspaceApproval {
            guard !allowed else { return nil }
            return BrowserAskActionReceipt(
                id: approvalID, outcome: .skipped, summary: String(localized: "Skipped folder access"),
                detail: approval.candidatePath.map { ApprovalTextSanitizer.sanitize(Self.abbreviateHome($0)) })
        }
        let summary =
            allowed
            ? String(localized: "Allowed: \(approval.summary)") : String(localized: "Skipped: \(approval.summary)")
        return BrowserAskActionReceipt(
            id: approvalID, outcome: allowed ? .allowed : .skipped, summary: summary,
            detail: approval.site.isEmpty ? nil : approval.site)
    }

    private func commitApprovalRemoval(
        _ approvalID: UUID, turnID: UUID, threadID: UUID, receipt: BrowserAskActionReceipt?
    ) {
        answerDeliveries[approvalID] = nil
        setTurn(turnID, in: threadID) {
            $0.pendingApprovals.removeAll { $0.id == approvalID }
            if let receipt, !$0.actionReceipts.contains(where: { $0.id == receipt.id }) {
                $0.actionReceipts.append(receipt)
            }
        }
        save()
    }

    /// Cuts every turn short for a restart and saves all of it before returning, since nothing that waits is sure to
    /// run once the app quits. Unlike `stop(_:)` it forgets no pull request, scheduled task or delegated task.
    func suspendForRestart() {
        // Turning AI off ends the work for good; only a quit means to go on with it.
        let goesOn = OhmAIFeatures.shared.isEnabled
        restartSettling?.cancel()
        restartSettling = nil
        pendingRestarts.removeAll()
        isSuspended = true
        if goesOn { onQuit?() }
        for thread in _threads {
            guard let turn = thread.runningTurn else { continue }
            cancellationGeneration[thread.id] = currentCancellationGeneration(for: thread.id) &+ 1
            if thread.hostDeviceID != nil, thread.remoteSessionID != nil, goesOn {
                // It runs on its own Mac, and this device joins it again on the next launch.
                cancelStreamingTurn(turn.id, in: thread.id, flush: true)
                continue
            }
            if thread.hostDeviceID == nil, turn.host?.isOffloaded != true, !touchesPrivateSpace(thread) {
                restartLedger?.interrupt(turn, in: thread, byCrash: false, hadPausedQueue: thread.isQueuePaused)
            }
            setTurn(turn.id, in: thread.id, syncsShell: false) { $0.endedByQuit = true }
            cutShort(turn, in: thread)
        }
        if goesOn { restartLedger?.save() } else { restartLedger?.removeAll() }
        saveNow()
    }

    func shutdown() async {
        suspendForRestart()
        await memoryLearner?.finishLearning()
        deviceLink.bridge.publishPresence(leaving: true)
        notificationDestination = nil
        notificationWindowID = nil
        routingHosts.removeAll()
        viewedThreadsByDevice.removeAll()
        followed?.task.cancel()
        followed = nil
        cancelScheduledPrewarm(clearDraftReservation: true)
        for task in titleTasks.values { task.cancel() }
        titleTasks.removeAll()
        for thread in _threads { takeover.clearSurfaces(for: thread.id) }
        await local?.shutdown()
        await remote.shutdown()
        saveNow()
    }

    // MARK: - Actions - Memory

    private static let recallStopWords: Set<String> = [
        "about", "after", "again", "all", "also", "am", "an", "and", "any", "are", "as", "at", "be", "because",
        "been", "before", "being", "between", "both", "but", "by", "can", "could", "did", "do", "does", "doing",
        "done", "each", "for", "from", "get", "got", "had", "has", "have", "he", "hello", "help", "here", "hey",
        "how", "if", "in", "into", "is", "it", "its", "just", "know", "let", "like", "look", "make", "may", "me",
        "might", "more", "most", "much", "must", "my", "need", "no", "not", "now", "of", "off", "on", "one", "only",
        "or", "other", "our", "out", "over", "please", "pls", "really", "said", "same", "see", "she", "should", "so",
        "some", "still", "such", "sure", "take", "tell", "than", "thank", "thanks", "that", "the", "their", "them",
        "then", "there", "these", "they", "thing", "think", "this", "those", "through", "to", "too", "try", "up",
        "us", "use", "using", "very", "want", "was", "way", "we", "well", "were", "what", "when", "where", "which",
        "while", "who", "why", "will", "with", "would", "yes", "you", "your",
    ]

    /// Distinctive lowercase terms from `query` for browsing history and past-chat recall.
    static func searchKeywords(for query: String) -> Set<String> {
        let tokens = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let filtered = Set(tokens.filter { $0.count >= 3 && !recallStopWords.contains($0) })
        if !filtered.isEmpty { return filtered }
        return Set(tokens.filter { $0.count >= 2 && !recallStopWords.contains($0) })
    }

    func finishedTurns(
        in spaceID: UUID, matching query: String, limit: Int, excludingThreadID: UUID? = nil, maxChats: Int? = nil
    ) -> [BrowserAskTurn] {
        let words = Self.searchKeywords(for: query)
        guard !words.isEmpty, limit > 0 else { return [] }
        let minimumMatches = words.count >= 4 ? 2 : 1
        let candidates = chats(in: spaceID).filter { $0.id != excludingThreadID }
        let scoped = maxChats.map { Array(candidates.prefix($0)) } ?? candidates
        let scored = scoped.flatMap { chat in
            chat.isCold ? (threadArchive(for: chat.id).read()?.turns ?? chat.turns) : chat.turns
        }.compactMap { turn -> (turn: BrowserAskTurn, score: Int)? in
            guard turn.state == .done else { return nil }
            let text = (turn.prompt + " " + turn.reply).lowercased()
            let score = words.count { text.contains($0) }
            return score >= minimumMatches ? (turn, score) : nil
        }
        return scored.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.turn.startedAt > $1.turn.startedAt
        }.prefix(limit).map(\.turn)
    }

    func concealMemory(_ blockID: String) {
        var changed = false
        for idx in _threads.indices {
            if _threads[idx].isCold {
                guard _threads[idx].activeColdSummary?.hasMemoryReceipts == true else { continue }
                hydrateInPlace(_threads[idx].id, evict: false)
                guard !_threads[idx].isCold else { continue }
            }
            var threadChanged = false
            for turn in _threads[idx].turns.indices {
                for receipt in _threads[idx].turns[turn].memoryReceipts.indices
                where _threads[idx].turns[turn].memoryReceipts[receipt].id == blockID {
                    concealed[_threads[idx].turns[turn].id, default: [:]][receipt] =
                        _threads[idx].turns[turn].memoryReceipts[receipt]
                    withMutation(keyPath: \.threads) {
                        _threads[idx].turns[turn].memoryReceipts[receipt].concealContent(remotePlaceholder: false)
                    }
                    threadChanged = true
                }
            }
            if threadChanged {
                markDirty(_threads[idx].id, content: true)
                threadArchiveCoordinator.removeCachedTurns(for: _threads[idx].id)
                changed = true
            }
        }
        evictColdThreadsIfNeeded()
        if changed { save() }
    }

    func revealMemory(_ blockID: String) {
        guard !concealed.isEmpty else { return }
        for idx in _threads.indices {
            if _threads[idx].isCold, _threads[idx].activeColdSummary?.hasMemoryReceipts == true {
                hydrateInPlace(_threads[idx].id, evict: false)
            }
            guard !_threads[idx].isCold else { continue }
            var threadChanged = false
            for turn in _threads[idx].turns.indices {
                for (rIdx, receipt) in concealed[_threads[idx].turns[turn].id] ?? [:] where receipt.id == blockID {
                    withMutation(keyPath: \.threads) {
                        _threads[idx].turns[turn].memoryReceipts[rIdx] = receipt
                    }
                    threadChanged = true
                }
            }
            if threadChanged {
                markDirty(_threads[idx].id, content: true)
                threadArchiveCoordinator.removeCachedTurns(for: _threads[idx].id)
            }
        }
        concealed = concealed.mapValues { $0.filter { $0.value.id != blockID } }
        evictColdThreadsIfNeeded()
        save()
    }

    func refreshMemoryReceipts(in id: UUID) async {
        guard let meta = threadMetadataSnapshot(id), let host = meta.hostDeviceID,
            let session = meta.remoteSessionID
        else { return }
        let hasReceipts =
            meta.isCold
            ? (meta.activeColdSummary?.hasMemoryReceipts == true)
            : meta.turns.contains { !$0.memoryReceipts.isEmpty }
        guard hasReceipts else { return }
        let generation = macGenerations[host, default: 0]
        guard isCurrent(host, generation) else { return }
        if let paired = deviceLink.pairedMacs.first(where: { $0.id == host }), !paired.isReachable {
            concealRemoteMemoryReceipts(in: id)
            return
        }
        // Always revalidate through the authenticated host detail request (which returns a compact ~245 B
        // unchanged marker via delta sync when authorized and unchanged) so locked Spaces, revoked access,
        // or forgotten notes are concealed immediately.
        let latest = await backend(for: host).memoryReceipts(sessionID: session, hostDeviceID: host)
        guard isCurrent(host, generation), threadMetadata(id)?.hostDeviceID == host,
            threadMetadata(id)?.remoteSessionID == session
        else { return }
        guard let latest else {
            concealRemoteMemoryReceipts(in: id)
            return
        }
        hydrateInPlace(id)
        guard let index = threadIndex(id), !_threads[index].isCold else { return }
        var didChange = false
        for turn in _threads[index].turns.indices where !_threads[index].turns[turn].state.isRunning {
            let next: [BrowserAskMemoryReceipt]
            if let message = _threads[index].turns[turn].remoteMessageID, let receipts = latest[message] {
                next = receipts
            } else {
                next = []
            }
            if _threads[index].turns[turn].memoryReceipts != next {
                didChange = true
                break
            }
        }
        guard didChange else { return }
        withMutation(keyPath: \.threads) {
            for turn in _threads[index].turns.indices where !_threads[index].turns[turn].state.isRunning {
                guard let message = _threads[index].turns[turn].remoteMessageID, let receipts = latest[message] else {
                    _threads[index].turns[turn].memoryReceipts = []
                    continue
                }
                _threads[index].turns[turn].memoryReceipts = receipts
            }
        }
        threadArchiveCoordinator.removeCachedTurns(for: id)
    }

    private func concealRemoteMemoryReceipts(in id: UUID) {
        guard let index = threadIndex(id), !_threads[index].isCold else { return }
        let needsConceal = _threads[index].turns.contains { turn in
            !turn.state.isRunning
                && turn.memoryReceipts.contains { !($0.id.hasPrefix("concealed-") && $0.excerpt == nil) }
        }
        guard needsConceal else { return }
        withMutation(keyPath: \.threads) {
            for turn in _threads[index].turns.indices where !_threads[index].turns[turn].state.isRunning {
                for receipt in _threads[index].turns[turn].memoryReceipts.indices {
                    _threads[index].turns[turn].memoryReceipts[receipt].concealContent(remotePlaceholder: true)
                }
            }
        }
        threadArchiveCoordinator.removeCachedTurns(for: id)
    }

    // MARK: - Actions - Meniscus

    func takeOver(_ id: UUID) {
        guard let thread = threadMetadata(id) else { return }
        leaseGates[id]?.userTakeOver()
        let backend = backend(for: thread.hostDeviceID)
        Task {
            await backend.revokeLease(
                threadID: id, tabID: thread.boundTabID, remoteSessionID: thread.remoteSessionID,
                hostDeviceID: thread.hostDeviceID)
        }
        stop(id)
        update(id, content: false) { $0.leaseHeldByUser = true }
        if thread.hostDeviceID != nil { openRemoteTakeover(forChat: thread, isManualTakeover: true) }
    }

    private func setRemoteTakeover(
        for thread: BrowserAskThread, target: AskTakeoverRequest.Target, title: String, siteHost: String,
        isManualTakeover: Bool, device: AskRemoteSurface? = nil
    ) {
        guard let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID,
            takeover.allowsRemoteTakeover(on: hostID)
        else { return }
        activeTakeover = AskTakeoverRequest(
            hostDeviceID: hostID, hostName: hostName(for: hostID), chatID: thread.id,
            remoteSessionID: sessionID, target: target, title: title, siteHost: siteHost,
            isManualTakeover: isManualTakeover, device: device)
    }

    func openRemoteTakeover(for approval: BrowserAskApproval, in thread: BrowserAskThread) {
        setRemoteTakeover(
            for: thread, target: .approval(approvalID: approval.id), title: approval.summary,
            siteHost: approval.site, isManualTakeover: false)
    }

    func openRemoteTakeover(for surface: AskRemoteSurface, in thread: BrowserAskThread) {
        setRemoteTakeover(
            for: thread, target: .surface(surfaceID: surface.id), title: surface.title,
            siteHost: surface.siteHost ?? surface.title, isManualTakeover: thread.leaseHeldByUser,
            device: surface.kind == .device ? surface : nil)
    }

    func openRemoteTakeover(forChat thread: BrowserAskThread, isManualTakeover: Bool) {
        setRemoteTakeover(
            for: thread, target: .chat, title: thread.title, siteHost: thread.title,
            isManualTakeover: isManualTakeover)
    }

    func dismissRemoteTakeover() { activeTakeover = nil }

    func hostName(for hostDeviceID: UUID?) -> String {
        guard let hostDeviceID else { return String(localized: "This Mac") }
        return deviceLink.pairedMacs.first { $0.id == hostDeviceID }?.name ?? String(localized: "Mac")
    }

    func handBack(_ id: UUID) {
        guard let thread = threadMetadata(id) else { return }
        beginLease(id)
        update(id, content: false) { $0.leaseHeldByUser = false }
        let backend = backend(for: thread.hostDeviceID)
        let generation = thread.hostDeviceID.map { macGenerations[$0, default: 0] }
        let wasStopped = (thread.activeColdSummary?.lastTurnState ?? thread.turns.last?.state) == .stopped
        Task { [weak self] in
            await backend.restoreLease(
                threadID: id, tabID: thread.boundTabID, remoteSessionID: thread.remoteSessionID,
                hostDeviceID: thread.hostDeviceID)
            guard wasStopped, let self, let current = self.threadMetadata(id), !current.isRunning,
                current.hostDeviceID == thread.hostDeviceID,
                !current.leaseHeldByUser
            else { return }
            if let mac = thread.hostDeviceID, let generation, !isCurrent(mac, generation) { return }
            send(
                String(localized: "I’m done with the page. Go on with the task from how it is now."), in: id,
                clearsPendingAttachments: false, continues: true)
        }
    }

    func revokeLeaseFromRemote(_ id: UUID) async -> Bool {
        guard let thread = threadMetadata(id), thread.hostDeviceID == nil else { return false }
        leaseGates[id]?.userTakeOver()
        await backend(for: nil).revokeLease(threadID: id, tabID: thread.boundTabID)
        stop(id)
        update(id, content: false) { $0.leaseHeldByUser = true }
        return true
    }

    func restoreLeaseFromRemote(_ id: UUID) async -> Bool {
        guard let thread = threadMetadata(id), thread.hostDeviceID == nil else { return false }
        beginLease(id)
        update(id, content: false) { $0.leaseHeldByUser = false }
        await backend(for: nil).restoreLease(threadID: id, tabID: thread.boundTabID)
        return true
    }

    func recordTakeoverReceipt(in threadID: UUID, summary: String, detail: String? = nil) {
        guard let turnID = thread(threadID)?.turns.last?.id else { return }
        let receipt = BrowserAskActionReceipt(
            outcome: .allowed, summary: ApprovalTextSanitizer.sanitize(summary),
            detail: detail.map(ApprovalTextSanitizer.sanitize))
        setTurn(turnID, in: threadID, syncsShell: false) { $0.actionReceipts.append(receipt) }
        save()
    }

    func togglePin(_ id: UUID) {
        update(id, touch: false, content: false) {
            $0.isPinned.toggle()
            if $0.isPinned { $0.settledAt = nil }
        }
        let isPinned = threadMetadata(id)?.isPinned
        tellMac(of: id) { $0.isPinned = isPinned }
    }

    func bindThread(_ id: UUID, toTab tabID: UUID?) {
        update(id, touch: false, content: false) { $0.boundTabID = tabID }
    }

    func place(_ id: UUID, in spaceID: UUID) {
        guard let chat = threadMetadata(id), chat.spaceID != spaceID else { return }
        shown = shown.filter { $0.value != .chat(id) }
        update(id, touch: false, content: false) {
            if let tabID = $0.boundTabID, spaceIDForTab?(tabID) != spaceID { $0.boundTabID = nil }
            $0.spaceID = spaceID
        }
    }

    /// General new chats start with no folder attached; folder-scoped chats pass their folder explicitly.
    func startingFolder(in _: UUID?) -> String? { nil }

    // MARK: - Actions - Hosting

    func hostTurn(
        sessionID: UUID?, prompt: String, steer: Bool, workspacePath: String?, clearWorkspace: Bool,
        page: BrowserAskPageContext?, turnID: UUID? = nil, providerID: String? = nil, modelID: String? = nil,
        effortID: String? = nil, spaceID: UUID? = nil, takenOutTabs: Set<UUID> = [], putBackTabs: Set<UUID> = [],
        attachments: [BrowserAskAttachment] = [], supportsHandwriting: Bool = false,
        trustDial: TrustDialMode? = nil, delegatedDepth: Int? = nil,
        delegation: RemoteChatDelegation? = nil, worktree: (path: String, branch: String)? = nil,
        isOffloaded: Bool = false, compactLimit: AskCompactionLimit? = nil,
        handoffContext: String? = nil, isEphemeralOffload: Bool = false
    ) -> BrowserAskThread? {
        guard runsLocally, sessionID.flatMap({ moves[$0] }) == nil else { return nil }
        #if os(macOS)
            if let delegatedDepth, delegatedDepth < 0 || delegatedDepth > AgentDelegationLimits.maxDepth {
                return nil
            }
        #else
            if let delegatedDepth, delegatedDepth < 0 { return nil }
        #endif
        if delegation != nil, let spaceID, isPrivateSpace?(spaceID) == true || isSpaceLocked?(spaceID) == true {
            return nil
        }
        if let delegation, delegation.usesWorktree, delegation.baseCommit != nil, worktree == nil,
            sessionID.flatMap(thread) == nil
        {
            return nil
        }
        if let workspacePath, workspacePath != sessionID.flatMap(threadMetadata)?.workspacePath,
            !Self.isFolder(workspacePath)
        {
            return nil
        }
        let legacy =
            handoffContext == nil
            ? BrowserAskTurn.splitLegacyHandoff(prompt)
            : (handoffContext: nil, cleanPrompt: prompt)
        let effectiveHandoffContext = handoffContext ?? legacy.handoffContext
        let cleanPrompt = legacy.cleanPrompt
        let incomingTrustCeiling = trustDial ?? (isOffloaded || delegation != nil ? .look : nil)
        let id: UUID
        if let sessionID, let existing = thread(sessionID) {
            if isEphemeralOffload && !existing.isEphemeralOffload { return nil }
            if let turnID, existing.turns.contains(where: { $0.id == turnID }) { return existing }
            id = sessionID
            if providerID != nil || modelID != nil || effortID != nil
                || incomingTrustCeiling != nil || delegatedDepth != nil
            {
                update(id, content: false) {
                    if let providerID { $0.providerID = providerID }
                    if let modelID { $0.modelID = modelID }
                    if let effortID { $0.effortID = effortID }
                    if let incomingTrustCeiling {
                        $0.delegatedTrustCeiling =
                            $0.delegatedTrustCeiling.map { .strictest($0, incomingTrustCeiling) }
                            ?? incomingTrustCeiling
                    }
                    if let delegatedDepth {
                        $0.delegatedDepth = max($0.delegatedDepth, delegatedDepth)
                    }
                }
            }
        } else {
            let defaults = defaultSelection(for: nil as UUID?)
            var thread = BrowserAskThread(
                id: sessionID ?? UUID(), title: ChatTitle.local(for: BrowserAskTurn.shown(of: cleanPrompt)),
                providerID: providerID ?? defaults.providerID, modelID: modelID ?? defaults.modelID,
                effortID: effortID
                    ?? effort(forModelID: modelID ?? defaults.modelID, of: providerID ?? defaults.providerID, on: nil)
                    ?? defaults.effortID)
            // What another chat gave its task works where that chat said, or nowhere, never in this Mac's own choice.
            let isGiven = isOffloaded || delegation != nil || delegatedDepth ?? 0 > 0
            thread.workspacePath = workspacePath ?? (isGiven ? nil : startingFolder(in: spaceID))
            thread.delegatedTrustCeiling = incomingTrustCeiling
            thread.delegatedDepth = delegatedDepth ?? 0
            thread.isEphemeralOffload = isEphemeralOffload
            if let delegation, delegation.parentThreadID != thread.id {
                (thread.title, thread.awaitsTitle) = (delegation.title, false)
                thread.parentThreadID = delegation.parentThreadID
                thread.delegatedFrom = delegation.delegatedFrom
                thread.delegatedTaskID = delegation.delegatedTaskID
                thread.delegatedRole = delegation.delegatedRole
                (thread.delegatedWorktreePath, thread.delegatedBranch) = (worktree?.path, worktree?.branch)
                thread.isFolderAgents = true
            }
            withMutation(keyPath: \.threads) {
                _threads.insert(thread, at: 0)
            }
            indexesDirty = true
            id = thread.id
            syncShellStatusIfChanged()
            markDirty(id, content: true)
            touchHydrated(id)
        }
        askedCompactLimits[id] = compactLimit
        if let spaceID, threadMetadata(id)?.spaceID == nil { place(id, in: spaceID) }
        if threadMetadata(id)?.delegatedFrom != nil {
            // It has its folder since it began, which may be a worktree the sender hasn't heard of yet.
        } else if clearWorkspace {
            setWorkspace(nil, for: id)
        } else if let workspacePath {
            setWorkspace(workspacePath, for: id)
        }
        changeTakenOut(of: id) { $0.tabIDs = $0.tabIDs.subtracting(putBackTabs).union(takenOutTabs) }
        if !steer, let turn = threadMetadata(id)?.runningTurn { stop(id, turn: turn.id) }
        send(
            cleanPrompt, in: id, page: page, attachments: attachments, turnID: turnID,
            supportsHandwriting: supportsHandwriting, allowOffload: false, handoffContext: effectiveHandoffContext)
        askedElsewhere.insert(id)
        return thread(id)
    }

    func adoptTitle(_ title: String, for id: UUID) {
        guard let thread = thread(id), thread.hostDeviceID == nil, let first = thread.turns.first,
            thread.title == ChatTitle.local(for: first.displayPrompt)
        else { return }
        update(id, touch: false, content: false) { $0.title = title }
    }

    // MARK: - Actions - Titles

    private func writeTitle(for id: UUID, after turnID: UUID) {
        guard let index = threadIndex(id), _threads[index].awaitsTitle,
            let turn = thread(id)?.turns.first(where: { $0.id == turnID })
        else { return }
        withMutation(keyPath: \.threads) {
            _threads[index].awaitsTitle = false
        }
        markIndexDirty()
        let thread = _threads[index]
        // Keep on-device conversations purely local; never send excerpts to a cloud/CLI title provider.
        guard !Self.isOnDeviceOnlyProvider(turn.providerID),
            !Self.isOnDeviceOnlyProvider(thread.providerID)
        else { return }
        guard settingsSnapshot(for: thread.hostDeviceID)?.titleChoice != .off, isVisible(thread),
            !thread.isEphemeralOffload
        else { return }
        let request = ChatTitleRequest(
            sessionID: thread.remoteSessionID, prompt: turn.displayPrompt, reply: turn.plainReply,
            providerID: turn.providerID)
        let backend = backend(for: thread.hostDeviceID)
        let generation = thread.hostDeviceID.map { macGenerations[$0, default: 0] }
        titleTasks[id] = Task { [weak self] in
            let answer = await backend.title(for: request, hostDeviceID: thread.hostDeviceID)
            guard let self, !Task.isCancelled else { return }
            if let mac = thread.hostDeviceID, let generation, !isCurrent(mac, generation) { return }
            guard self.titleTasks.removeValue(forKey: id) != nil,
                let title = answer.flatMap(ChatTitle.cleaned),
                let current = self.threadMetadata(id), self.isVisible(current)
            else { return }
            self.update(id, touch: false, content: false) { $0.title = title }
        }
    }

    // MARK: - Actions - Events

    private func applyBufferedDeltas(
        text: String, reasoning: String, output: [String: String], to turnID: UUID, in id: UUID
    ) {
        guard let index = threadIndex(id),
            _threads[index].turns.first(where: { $0.id == turnID })?.state.isRunning == true
        else { return }
        let isTextOnly = !text.isEmpty && reasoning.isEmpty && output.isEmpty
        setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false, textOnly: isTextOnly) { turn in
            if !reasoning.isEmpty { turn.reasoning += reasoning }
            if !text.isEmpty { turn.reply += text }
            for index in turn.steps.indices {
                guard let chunk = output[turn.steps[index].id] else { continue }
                turn.steps[index].work = turn.steps[index].work ?? AgentStepWork()
                turn.steps[index].work?.append(output: chunk)
            }
        }
        if !reasoning.isEmpty { onTurnEvent?(id, turnID, .reasoningDelta(reasoning)) }
        if !text.isEmpty { onTurnEvent?(id, turnID, .textDelta(text)) }
        for (step, chunk) in output { onTurnEvent?(id, turnID, .stepOutput(id: step, chunk)) }
    }

    private func apply(_ event: BrowserAskEvent, to turnID: UUID, in id: UUID) {
        guard let index = threadIndex(id),
            let state = _threads[index].turns.first(where: { $0.id == turnID })?.state
        else { return }
        let updatesSettled: Bool =
            switch event {
            case .pageRead: state == .done
            case .reply(_, nil): state == .done
            default: false
            }
        guard state.isRunning || updatesSettled else { return }
        switch event {
        case .textDelta(let text):
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false, textOnly: true) { $0.reply += text }
        case .reply(let text, let messageID):
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) {
                $0.reply = text
                $0.remoteMessageID = messageID ?? $0.remoteMessageID
            }
        case .reasoningDelta(let text):
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) { $0.reasoning += text }
        case .workSynced(let reasoning, let steps):
            guard let own = threadMetadataSnapshot(id)?.turns.first(where: { $0.id == turnID }),
                steps.count >= own.steps.count
            else { break }
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) {
                ($0.reasoning, $0.steps) = (reasoning, steps)
            }
            let kept = Set(steps.compactMap(\.workID))
            if own.steps.contains(where: { $0.workID.map { !kept.contains($0) } == true }) { forgetWorks(of: [own]) }
        case .modelResolved(let title):
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) { turn in
                // A model known only to the live catalog can arrive here as its raw ID.
                let models = provider(turn.providerID, for: turn.host?.deviceID)?.models
                turn.modelTitle = models?.first { $0.id == title }?.title ?? title
            }
        case .stepStarted(let callID, let toolName):
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) { turn in
                if let index = turn.steps.firstIndex(where: { $0.id == callID }) {
                    turn.steps[index].toolName = toolName
                    return
                }
                let narration = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if !narration.isEmpty {
                    let hasOffset = turn.steps.contains { ($0.reasoningOffset ?? 0) > 0 }
                    if turn.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        turn.reasoning = hasOffset ? turn.reasoning + narration : narration
                    } else {
                        let sep =
                            turn.reasoning.hasSuffix("\n\n") ? "" : (turn.reasoning.hasSuffix("\n") ? "\n" : "\n\n")
                        turn.reasoning += sep + narration
                    }
                    turn.reply = ""
                }
                let offset = turn.reasoning.count
                turn.steps.append(
                    BrowserAskStep(
                        id: callID, toolName: toolName, reasoningOffset: offset,
                        narrationStart: narration.isEmpty ? nil : offset - narration.count, startedAt: .now))
            }
        case .stepDetail(let callID, let detail, let kind, let intent):
            let targetTurnID = stepOwnerTurnID(for: callID, currentTurnID: turnID, in: id) ?? turnID
            setTurn(targetTurnID, in: id, syncsShell: false, notifiesThreads: false) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                if let detail, !detail.isEmpty,
                    turn.steps[index].work?.command == nil || (kind ?? turn.steps[index].kind) != .command
                {
                    turn.steps[index].detail = detail
                }
                if let kind { turn.steps[index].kind = kind }
                if let intent { turn.steps[index].intent = intent }
            }
        case .stepWork(let callID, let work):
            let targetTurnID = stepOwnerTurnID(for: callID, currentTurnID: turnID, in: id) ?? turnID
            setTurn(targetTurnID, in: id, syncsShell: false, notifiesThreads: false) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                turn.steps[index].add(work)
                if turn.steps[index].isFinished { keepWork(of: &turn.steps[index]) }
            }
        case .stepOutput(let callID, let chunk):
            let targetTurnID = stepOwnerTurnID(for: callID, currentTurnID: turnID, in: id) ?? turnID
            applyBufferedDeltas(text: "", reasoning: "", output: [callID: chunk], to: targetTurnID, in: id)
            return
        case .leftToPerson(let step):
            setTurn(turnID, in: id) { $0.leftToPerson = step }
        case .previewTabs(let ids):
            let previous = previewTabIDs[id, default: []].filter { !ids.contains($0) }
            previewTabIDs[id] = Array((ids.sorted { $0.uuidString < $1.uuidString } + previous).prefix(6))
        case .stepFinished(let callID, let isError, let failure):
            var pictureToMeasure: String?
            var keptPictureToShrink: String?
            var finished: ProblemReportEvent?
            let workspacePath = threadMetadataSnapshot(id)?.workspacePath
            let isLocalThread = threadMetadataSnapshot(id)?.hostDeviceID == nil
            let picturesRoot = picturesRootURL
            let chatPicturesFolder = picturesDirectory(for: id)
            let targetTurnID = stepOwnerTurnID(for: callID, currentTurnID: turnID, in: id) ?? turnID
            setTurn(targetTurnID, in: id, syncsShell: false, notifiesThreads: false) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                turn.steps[index].isFinished = true
                turn.steps[index].isError = isError
                turn.steps[index].failure = failure
                turn.steps[index].finishedAt = .now
                keepWork(of: &turn.steps[index])
                if isLocalThread, !isError {
                    if let picturePath = turn.steps[index].originalPicture(in: workspacePath),
                        turn.steps[index].keptPicture == nil
                    {
                        if Self.shouldKeepCopy(of: picturePath, excludingRoot: picturesRoot),
                            let copied = Self.snapshotTemporaryPicture(
                                at: picturePath, callID: callID, into: chatPicturesFolder)
                        {
                            turn.steps[index].keptPicture = copied
                            keptPictureToShrink = copied
                        } else if turn.steps[index].pictureSize == nil {
                            pictureToMeasure = picturePath
                        }
                    } else if turn.steps[index].pictureSize == nil {
                        pictureToMeasure = turn.steps[index].picture(in: workspacePath)
                    }
                }
                finished = ProblemReportEvent(step: turn.steps[index])
            }
            if let finished { noteForReport(finished, in: id) }
            if let snapshotPath = keptPictureToShrink {
                Task { [weak self] in
                    let result = await Self.compactKeptPicture(at: snapshotPath, in: chatPicturesFolder)
                    guard let self else { return }
                    let stillExists =
                        self.threadMetadata(id)?.turns.first(where: { $0.id == targetTurnID })?
                        .steps.contains(where: { $0.id == callID }) == true
                    guard stillExists else {
                        if let compacted = result.path, compacted != snapshotPath {
                            try? FileManager.default.removeItem(atPath: compacted)
                        }
                        return
                    }
                    var oldToRemove: String?
                    self.setTurn(targetTurnID, in: id, syncsShell: false, notifiesThreads: false) { turn in
                        guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                        if let compacted = result.path, turn.steps[index].keptPicture == snapshotPath,
                            compacted == snapshotPath || FileManager.default.fileExists(atPath: compacted)
                        {
                            if compacted != snapshotPath { oldToRemove = snapshotPath }
                            turn.steps[index].keptPicture = compacted
                        }
                        if let measured = result.size, turn.steps[index].pictureSize == nil {
                            turn.steps[index].pictureSize = measured
                        }
                    }
                    if let oldToRemove { try? FileManager.default.removeItem(atPath: oldToRemove) }
                    self.save()
                }
            } else if let picturePath = pictureToMeasure {
                Task { [weak self] in
                    guard let measured = await Self.measureImageDimensions(at: picturePath) else { return }
                    self?.setTurn(targetTurnID, in: id, syncsShell: false, notifiesThreads: false) { turn in
                        guard let index = turn.steps.firstIndex(where: { $0.id == callID }),
                            turn.steps[index].pictureSize == nil
                        else { return }
                        turn.steps[index].pictureSize = measured
                    }
                }
            }
            guard stepsSave == nil else { break }
            stepsSave = Task { [weak self] in
                try? await Task.sleep(for: Self.stepsSaveDelay)
                self?.stepsSave = nil
                self?.save()
            }
        case .signInUsed(let use):
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) {
                $0.steps.append(
                    BrowserAskStep(
                        id: UUID().uuidString, toolName: "vault_used", detail: use.sentence, isFinished: true,
                        startedAt: .now))
            }
        case .approval(let approval):
            setTurn(turnID, in: id) {
                if !$0.pendingApprovals.contains(where: { $0.id == approval.id }) {
                    $0.pendingApprovals.append(approval)
                }
            }
            syncDelegatedTask(of: id)
        case .approvalResolved(let approvalID):
            answerDeliveries[approvalID] = nil
            setTurn(turnID, in: id) { $0.pendingApprovals.removeAll { $0.id == approvalID } }
        case .approvalExpired(let approvalID):
            let receipt = threadMetadata(id)?.turns.first(where: { $0.id == turnID })?
                .pendingApprovals.first(where: { $0.id == approvalID })
                .map { approval in
                    BrowserAskActionReceipt(
                        id: approvalID, outcome: .skipped,
                        summary: String(localized: "Timed out: \(approval.summary)"),
                        detail: approval.site.isEmpty
                            ? approval.candidatePath.map { ApprovalTextSanitizer.sanitize(Self.abbreviateHome($0)) }
                            : approval.site)
                }
            commitApprovalRemoval(approvalID, turnID: turnID, threadID: id, receipt: receipt)
        case .approvalsSynced(let approvals):
            let activeIDs = Set(approvals.map(\.id))
            setTurn(turnID, in: id) { turn in
                for old in turn.pendingApprovals where !activeIDs.contains(old.id) { answerDeliveries[old.id] = nil }
                turn.pendingApprovals = approvals
            }
        case .questionSynced(let request): setPendingQuestion(request, for: id)
        case .actionReceiptsSynced(let receipts):
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) { $0.actionReceipts = receipts }
        case .spaceSynced(let spaceID): if threadMetadata(id)?.spaceID == nil { place(id, in: spaceID) }
        case .workspacePathSynced(let path):
            guard threadMetadata(id)?.turns.first(where: { $0.id == turnID })?.host?.isOffloaded != true else {
                break
            }
            update(id, touch: false, content: false) { $0.workspacePath = path }
        case .workspaceBound(let path, let created):
            update(id, touch: false, content: false) {
                if $0.workspacePath != path { $0.isFolderAgents = true }
                $0.workspacePath = path
            }
            let abbreviated = Self.abbreviateHome(path)
            let receipt = BrowserAskActionReceipt(
                outcome: created ? .createdWorkspace : .boundWorkspace,
                summary: created
                    ? String(localized: "Created \(abbreviated)") : String(localized: "Using \(abbreviated)"),
                folderPath: path)
            setTurn(turnID, in: id, syncsShell: false) {
                guard !$0.actionReceipts.contains(where: { $0.folderPath == path }) else { return }
                $0.actionReceipts.append(receipt)
            }
            save()
        case .memoryUsed(let spaceID, let receipts):
            setTurn(turnID, in: id) {
                $0.spaceID = spaceID
                $0.memoryReceipts = receipts
            }
        case .pageRead(let page):
            setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) { $0.readPage = page }
        case .remoteSession(let sessionID):
            update(id, content: false) { $0.remoteSessionID = sessionID }
            if viewedThreadBySurface.values.contains(id) { deviceLink.bridge.publishPresence() }
        case .completed(let text):
            if let text, !text.isEmpty {
                setTurn(turnID, in: id, syncsShell: false, notifiesThreads: false) { $0.reply = text }
            }
            let suppressUnread = shouldSuppressUnreadOnCompletion(turnID: turnID, in: id)
            endTurn(turnID, in: id, as: .done, steps: .completed)
            syncDelegatedTask(of: id)
            if !suppressUnread { markUnreadIfUnseen(id) }
        case .failed(let message):
            let failure = AskFailure(message)
            if let chat = threadMetadata(id), canReport(chat) {
                OhmDiagnosticJournal.shared.recordAskFailure(
                    category: failure.category.rawValue,
                    summary: message,
                    isPrivateSpace: false
                )
            }
            endTurn(turnID, in: id, as: .failed(message), steps: .failed)
            noteForReport(.askFailed(failure.category), in: id)
            syncDelegatedTask(of: id)
            if threadMetadata(id)?.turns.last?.id == turnID { pauseQueue(in: id) }
            markUnreadIfUnseen(id)
        case .stopped:
            endTurn(turnID, in: id, as: .stopped, steps: .interrupted)
            syncDelegatedTask(of: id)
            if threadMetadata(id)?.turns.last?.id == turnID { pauseQueue(in: id) }
        case .steeredLive:
            guard let previousTurnID = previousRedirectedTurnID(before: turnID, in: id) else { break }
            setTurn(previousTurnID, in: id, syncsShell: false) { turn in
                for index in turn.steps.indices where turn.steps[index].wasInterrupted == true {
                    turn.steps[index].isFinished = false
                    turn.steps[index].wasInterrupted = nil
                    turn.steps[index].finishedAt = nil
                }
            }
        case .offloadUnavailable:
            break
        case .lost:
            running[turnID] = nil
            setTurn(turnID, in: id) { $0.isReconnecting = true }
            rejoin(id)
        }
        onTurnEvent?(id, turnID, event)
    }

    /// Keeps `event` for a problem report made in the next moments, unless the chat touched a private or locked Space.
    private func noteForReport(_ event: ProblemReportEvent, in id: UUID) {
        guard let chat = threadMetadata(id), canReport(chat) else { return }
        let spaces = chat.touchedSpaceIDs(spaceIDForTab: spaceIDForTab ?? { _ in nil }).union([spaceID(of: chat)])
        ProblemReportRecorder.shared.record(event, in: Set(spaces.compactMap(\.self)))
    }

    private func finish(_ turnID: UUID, in id: UUID, generation: UInt64? = nil) {
        running[turnID] = nil
        if let generation, generation != currentCancellationGeneration(for: id) { return }
        guard let initial = threadMetadata(id),
            let initialTurn = initial.turns.first(where: { $0.id == turnID })
        else { return }
        // What its Mac began meanwhile, such as a turn the chat woke itself for, waited for this one.
        if let mac = initial.hostDeviceID {
            Task {
                guard await !syncChats(with: mac), threadMetadata(id)?.isRunning == false else { return }
                // The Mac can't say whether the chat waits for more, so what it said last stands.
                update(id, touch: false, content: false) { $0.remoteIsWorking = false }
                syncDelegatedTask(of: id)
            }
        }
        closeTabsWhenIdle(of: id)
        let completedImplicitly = initialTurn.state.isRunning
        let suppressUnread = completedImplicitly && shouldSuppressUnreadOnCompletion(turnID: turnID, in: id)
        if completedImplicitly { endTurn(turnID, in: id, as: .done, steps: .completed) }
        let turnState = threadMetadata(id)?.turns.first { $0.id == turnID }?.state
        if turnState == .done { writeTitle(for: id, after: turnID) }
        forgetPictures(of: id)
        defer { syncDelegatedTask(of: id) }
        if let current = threadMetadata(id), current.turns.last?.id == turnID, !current.isRunning {
            if turnState != .done {
                pauseQueue(in: id)
            } else if completedImplicitly, !suppressUnread {
                markUnreadIfUnseen(id)
            }
            // A result that is there wakes the chat after a turn that failed as well.
            if turnState?.endedEarly == false { flushPendingWakes(in: id) }
            if threadMetadata(id)?.isRunning == true { return }
            if turnState == .done, !current.queue.isEmpty, runNextQueued(in: id) { return }
        }
        if completedImplicitly, !suppressUnread, markUnreadIfUnseen(id) { return }
        save()
        let activeReplies = _threads.lazy.filter(\.isRunning).compactMap { $0.turns.last?.reply }.filter { !$0.isEmpty }
        OrbitAskMarkdown.pruneFrozenEntries(keeping: Array(activeReplies))
        evictColdThreadsIfNeeded()
    }

    private func closeTabsWhenIdle(of id: UUID) {
        Task { [weak self] in
            let last = self?.threadMetadata(id)?.turns.last?.id
            try? await Task.sleep(for: Self.agentTabLife)
            guard let self, let thread = threadMetadata(id), !thread.isRunning, thread.turns.last?.id == last else {
                return
            }
            onThreadOver?(id)
        }
    }

    private struct UnfinishedStepOutcome {
        static let completed = Self(isError: false, wasInterrupted: nil)
        static let failed = Self(isError: true, wasInterrupted: nil)
        static let interrupted = Self(isError: false, wasInterrupted: true)
        let isError: Bool
        let wasInterrupted: Bool?
    }

    private static func settleUnfinishedSteps(of turn: inout BrowserAskTurn, as outcome: UnfinishedStepOutcome) {
        for index in turn.steps.indices where !turn.steps[index].isFinished {
            turn.steps[index].isFinished = true
            turn.steps[index].finishedAt = .now
            if outcome.isError { turn.steps[index].isError = true }
            if let wasInterrupted = outcome.wasInterrupted { turn.steps[index].wasInterrupted = wasInterrupted }
        }
    }

    private func previousRedirectedTurnID(before turnID: UUID, in id: UUID) -> UUID? {
        guard let turns = threadMetadata(id)?.turns,
            let index = turns.firstIndex(where: { $0.id == turnID }), index > 0,
            turns[index - 1].state == .redirected
        else { return nil }
        return turns[index - 1].id
    }

    private func stepOwnerTurnID(for callID: String, currentTurnID: UUID, in id: UUID) -> UUID? {
        guard let turns = threadMetadata(id)?.turns,
            let index = turns.firstIndex(where: { $0.id == currentTurnID })
        else { return nil }
        if turns[index].steps.contains(where: { $0.id == callID }) { return currentTurnID }
        // A live steer lets earlier redirected turns' unfinished steps keep running and finish on this stream.
        var cursor = index - 1
        while cursor >= 0, turns[cursor].state == .redirected {
            if turns[cursor].steps.contains(where: { $0.id == callID && !$0.isFinished }) {
                return turns[cursor].id
            }
            cursor -= 1
        }
        return nil
    }

    private func endTurn(
        _ turnID: UUID, in id: UUID, as state: BrowserAskTurnState, steps outcome: UnfinishedStepOutcome
    ) {
        if threadMetadata(id)?.runningTurn?.id == turnID { setPendingQuestion(nil, for: id) }
        setTurn(turnID, in: id) {
            $0.state = state
            $0.finishedAt = .now
            for approval in $0.pendingApprovals { answerDeliveries[approval.id] = nil }
            $0.approval = nil
            Self.settleUnfinishedSteps(of: &$0, as: outcome)
            for index in $0.steps.indices where $0.steps[index].workID == nil { keepWork(of: &$0.steps[index]) }
        }
        guard state != .redirected, outcome.wasInterrupted != nil || outcome.isError,
            let turns = threadMetadata(id)?.turns,
            let index = turns.firstIndex(where: { $0.id == turnID })
        else { return }
        // Settle unfinished steps carried forward across earlier live-steered redirects when the turn finally stops.
        var cursor = index - 1
        while cursor >= 0, turns[cursor].state == .redirected {
            let redirectedID = turns[cursor].id
            if turns[cursor].steps.contains(where: { !$0.isFinished }) {
                setTurn(redirectedID, in: id, syncsShell: false) {
                    Self.settleUnfinishedSteps(of: &$0, as: outcome)
                    for stepIndex in $0.steps.indices where $0.steps[stepIndex].workID == nil {
                        keepWork(of: &$0.steps[stepIndex])
                    }
                }
            }
            cursor -= 1
        }
    }

    private func shouldSuppressUnreadOnCompletion(turnID: UUID, in id: UUID) -> Bool {
        guard let thread = threadMetadata(id),
            let turn = thread.turns.first(where: { $0.id == turnID }),
            turn.wakeNotification?.source == .scheduledTask,
            turn.wakeNotification?.notifyOnlyIfActionNeeded == true,
            turn.state == .running || turn.state == .done,
            turn.pendingApprovals.isEmpty,
            !thread.hasPendingPrompt,
            turn.leftToPerson == nil
        else { return false }
        return AskWakeNotification.isQuietNoActionReply(turn.reply)
    }

    @discardableResult
    private func markUnreadIfUnseen(_ id: UUID) -> Bool {
        // The chat that gave a subagent its task hears of its end, so the person needn't.
        guard !isViewedOnScreen(id), threadMetadata(id)?.isDelegatedChild != true else { return false }
        update(id, touch: false, content: false) {
            $0.hasUnread = true
            $0.settledAt = nil
        }
        return true
    }

    // MARK: - Actions - State

    private func cancelStreamingTurn(_ turnID: UUID, in threadID: UUID, flush: Bool) {
        running.removeValue(forKey: turnID)?.cancel()
        guard let batcher = activeDeltaBatchers.removeValue(forKey: threadID) else { return }
        if flush { batcher.flushNow() } else { batcher.cancel() }
    }

    private func backend(for hostDeviceID: UUID?) -> any BrowserAskBackend {
        hostDeviceID == nil ? local ?? remote : remote
    }

    func beginLease(_ id: UUID) {
        var gate = OhmHandLeaseGate()
        gate.beginRun(isPrivateSpace: false, targetResolved: true)
        gate.acquireLease()
        leaseGates[id] = gate
    }

    func threadIndex(_ id: UUID) -> Int? {
        ensureThreadIndexes()
        guard let index = threadIndexByID[id], _threads.indices.contains(index), _threads[index].id == id else {
            return _threads.firstIndex { $0.id == id }
        }
        return index
    }

    func childThreadIndices(of parentID: UUID) -> [Int] {
        ensureThreadIndexes()
        return childrenByParentID[parentID] ?? []
    }

    func threadSnapshot(at index: Int) -> BrowserAskThread {
        _threads[index]
    }

    func threadMetadata(_ id: UUID) -> BrowserAskThread? {
        access(keyPath: \.threads)
        return threadIndex(id).map { _threads[$0] }
    }

    /// Reads thread metadata without registering a SwiftUI observation dependency on `\.threads`.
    func threadMetadataSnapshot(_ id: UUID) -> BrowserAskThread? {
        threadIndex(id).map { _threads[$0] }
    }

    /// Whether thread `id` is currently hydrated in memory (not a cold summary stub).
    func isThreadHydrated(_ id: UUID) -> Bool {
        guard let meta = threadMetadataSnapshot(id) else { return false }
        return !meta.isCold
    }

    /// Whether thread `id` is currently hydrating from disk off the main actor.
    /// Observes `threadArchiveCoordinator.hydratingThreadIDs` so views update when hydration completes.
    func isThreadHydrating(_ id: UUID) -> Bool {
        hydratingThreadIDs.contains(id)
    }

    /// Returns the thread only if already hydrated in memory or present in the cold read cache.
    /// Never decodes the archive synchronously on the main actor.
    func hydratedThreadSnapshot(_ id: UUID) -> BrowserAskThread? {
        guard let index = threadIndex(id) else { return nil }
        let current = _threads[index]
        guard current.isCold else {
            touchHydrated(id)
            return current
        }
        guard let cached = threadArchiveCoordinator.cachedTurns(for: id) else { return nil }
        var hydrated = current
        hydrated.turns = cached
        hydrated.coldSummary = nil
        return hydrated
    }

    /// Clears any prior hydration failure for cold thread `id` and starts async hydration again.
    func retryAsyncHydration(_ id: UUID) {
        clearHydrationFailure(id)
        requestAsyncHydration(id)
    }

    /// Requests off-main hydration for cold thread `id` and suspends until it finishes.
    func ensureHydratedAsync(_ id: UUID) async {
        guard let current = threadMetadataSnapshot(id), current.isCold,
            !dirtyThreadIDs.contains(id), !threadArchiveCoordinator.hasFailed(id)
        else { return }
        if threadArchiveCoordinator.hasCachedTurns(id) {
            hydrateInPlace(id, evict: false)
            return
        }
        requestAsyncHydration(id)
        while !Task.isCancelled, isThreadHydrating(id) {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Reads the thread (hydrating cold turns without mutating `\.threads`) without registering `\.threads`.
    func threadContentSnapshot(_ id: UUID) -> BrowserAskThread? {
        guard let index = threadIndex(id) else { return nil }
        let current = _threads[index]
        guard current.isCold else {
            touchHydrated(id)
            return current
        }
        guard let turns = loadColdTurns(for: id) else { return current }
        var hydrated = current
        hydrated.turns = turns
        hydrated.coldSummary = nil
        return hydrated
    }

    func threadArchive(for id: UUID) -> OhmLocalArchive<BrowserAskThread> {
        OhmLocalArchive(url: threadsDirectory.appending(path: "\(id.uuidString).json"))
    }

    private func markIndexDirty() {
        indexDirty = true
        indexEditVersion &+= 1
    }

    func markDirty(_ id: UUID, content: Bool = true) {
        markIndexDirty()
        if content {
            dirtyThreadIDs.insert(id)
            threadEditVersion[id, default: 0] &+= 1
            threadArchiveCoordinator.invalidate(id)
        }
    }

    func markDeleted(_ id: UUID) {
        dirtyThreadIDs.remove(id)
        persistedThreadIDs.remove(id)
        hydratedOrder.removeAll { $0 == id }
        threadArchiveCoordinator.forget(id)
        staleRemoteVersions.removeValue(forKey: id)
        remoteTurnFetchGenerations.removeValue(forKey: id)
        contentSignals.removeValue(forKey: id)
        textSignals.removeValue(forKey: id)
        deletedThreadIDs.insert(id)
        threadEditVersion[id, default: 0] &+= 1
        markIndexDirty()
    }

    func hasHydrationFailure(_ id: UUID) -> Bool {
        threadArchiveCoordinator.hasFailed(id)
    }

    /// Lets chat `id` be saved again once its Mac gave the turns its file here couldn't.
    func clearHydrationFailure(_ id: UUID) {
        threadArchiveCoordinator.clearFailure(id)
    }

    func hasCachedColdTurns(_ id: UUID) -> Bool {
        threadArchiveCoordinator.hasCachedTurns(id)
    }

    func isDirty(_ id: UUID) -> Bool {
        dirtyThreadIDs.contains(id)
    }

    /// Schedules non-blocking single-flight hydration of cold thread `id` off the main actor.
    func requestAsyncHydration(_ id: UUID) {
        guard let current = threadMetadataSnapshot(id), current.isCold,
            !dirtyThreadIDs.contains(id), !threadArchiveCoordinator.hasFailed(id)
        else { return }
        if threadArchiveCoordinator.hasCachedTurns(id) {
            hydrateInPlace(id, evict: false)
            return
        }
        scheduleAsyncHydration(for: id, from: threadArchive(for: id).url, hydrate: true)
    }

    /// Debounces hover prefetches by 80 ms, then decodes a cold thread's turn archive off the main thread.
    /// Also triggers an incremental remote fetch when an inactive remote chat has newer changes waiting.
    func prefetchThread(_ id: UUID) {
        threadArchiveCoordinator.cancelHoverPrefetch()
        let hasStaleRemote = staleRemoteVersions[id] != nil
        guard let current = threadMetadata(id),
            hasStaleRemote
                || (current.isCold && !threadArchiveCoordinator.hasCachedTurns(id)
                    && !threadArchiveCoordinator.hasFailed(id) && !threadArchiveCoordinator.isHydrating(id))
        else { return }
        threadArchiveCoordinator.scheduleHoverPrefetch(for: id) { [weak self] in
            guard let self, let latest = self.threadMetadata(id) else { return }
            if latest.isCold, !self.threadArchiveCoordinator.hasCachedTurns(id),
                !self.threadArchiveCoordinator.hasFailed(id), !self.threadArchiveCoordinator.isHydrating(id)
            {
                self.scheduleAsyncHydration(for: id, from: self.threadArchive(for: id).url, hydrate: false)
            }
            if self.staleRemoteVersions[id] != nil {
                Task { @MainActor [weak self] in await self?.loadTurns(of: id) }
            }
        }
    }

    private func scheduleAsyncHydration(for id: UUID, from url: URL, hydrate: Bool) {
        threadArchiveCoordinator.requestHydration(
            for: id,
            from: url,
            hydrateInPlace: hydrate,
            isStillEligible: { [weak self] in
                guard let self, let latest = self.threadMetadataSnapshot(id) else { return false }
                return latest.isCold && !self.dirtyThreadIDs.contains(id) && !self.deletedThreadIDs.contains(id)
            },
            onLoaded: { [weak self] turns, shouldHydrate in
                guard let self else { return }
                self.touchHydrated(id)
                self.evictColdThreadsIfNeeded()
                if shouldHydrate {
                    self.hydrateInPlace(id, evict: false)
                }
            })
    }

    func touchHydrated(_ id: UUID) {
        if hydratedOrder.last == id { return }
        hydratedOrder.removeAll { $0 == id }
        hydratedOrder.append(id)
    }

    private func loadColdTurns(for id: UUID, waitForPendingWrite: Bool = false) -> [BrowserAskTurn]? {
        let url = threadArchive(for: id).url
        switch threadArchiveCoordinator.readTurnsSync(from: url, id: id, waitForPendingWrite: waitForPendingWrite) {
        case .loaded(let turns):
            touchHydrated(id)
            evictColdThreadsIfNeeded()
            return turns
        case .deferredToAsync:
            scheduleAsyncHydration(for: id, from: url, hydrate: true)
            return nil
        case .failed:
            return nil
        }
    }

    func hydrateInPlace(_ id: UUID, evict: Bool = true, waitForPendingWrite: Bool = false) {
        guard let index = threadIndex(id) else { return }
        guard _threads[index].isCold else {
            touchHydrated(id)
            return
        }
        guard let turns = loadColdTurns(for: id, waitForPendingWrite: waitForPendingWrite) else { return }
        withMutation(keyPath: \.threads) {
            _threads[index].turns = turns
            _threads[index].coldSummary = nil
        }
        signalContentChanged(for: id)
        threadArchiveCoordinator.removeCachedTurns(for: id)
        touchHydrated(id)
        syncShellStatusIfChanged()
        if evict { evictColdThreadsIfNeeded() }
    }

    /// Releases cached turns, non-pinned hydrated threads, and Ask rendering caches under memory pressure.
    func relieveMemoryPressure(_ level: MemoryPressureLevel) {
        threadArchiveCoordinator.cancelHoverPrefetch()
        threadArchiveCoordinator.removeAllCachedTurns()
        evictColdThreadsIfNeeded(limit: 0)
        OrbitAskPictureView.relieveMemoryPressure()
        OrbitCodeText.relieveMemoryPressure()
        OrbitAskProse.relieveMemoryPressure()
        OrbitAskMarkdown.relieveMemoryPressure()
        sites?.relieveMemoryPressure()
        Task { await files.relieveMemoryPressure() }
    }

    private func evictColdThreadsIfNeeded(limit: Int = AskSessionStore.maxHydratedThreads) {
        let pinned = Set(viewedThreadBySurface.values).union(
            viewedThreadsByDevice.values.filter { $0.expires > .now }.flatMap(\.sessions))
        var nonPinnedResident = 0
        var evicted = false
        for id in hydratedOrder.reversed() {
            guard let index = threadIndex(id) else { continue }
            let thread = _threads[index]
            let isHydrated = !thread.isCold
            let hasColdCache = threadArchiveCoordinator.hasCachedTurns(id)
            guard isHydrated || hasColdCache else { continue }
            let isProtected =
                pinned.contains(id) || thread.isRunning || thread.pendingApproval != nil || dirtyThreadIDs.contains(id)
            if isProtected { continue }
            nonPinnedResident += 1
            if nonPinnedResident <= limit { continue }
            if hasColdCache { threadArchiveCoordinator.removeCachedTurns(for: id) }
            if isHydrated, persistedThreadIDs.contains(id) {
                withMutation(keyPath: \.threads) {
                    _threads[index] = AskThreadSummary(of: thread).stub
                }
                evicted = true
            }
        }
        hydratedOrder.removeAll { id in
            guard let index = threadIndex(id) else { return true }
            return _threads[index].isCold && !threadArchiveCoordinator.hasCachedTurns(id)
        }
        if evicted { syncShellStatusIfChanged() }
    }

    func update(_ id: UUID, touch: Bool = true, content: Bool = true, _ change: (inout BrowserAskThread) -> Void) {
        if content { hydrateInPlace(id, evict: false, waitForPendingWrite: true) }
        guard let index = threadIndex(id) else { return }
        if content && _threads[index].isCold { return }
        let wasArchived = _threads[index].isArchived
        withMutation(keyPath: \.threads) {
            change(&_threads[index])
            if !wasArchived, _threads[index].isArchived { memoryLearner?.flushLearning(in: id) }
            if touch {
                _threads[index].updatedAt = Date()
                if index != 0 {
                    _threads.insert(_threads.remove(at: index), at: 0)
                    indexesDirty = true
                }
            }
        }
        indexesDirty = true
        if content {
            signalContentChanged(for: id)
            threadArchiveCoordinator.removeCachedTurns(for: id)
        }
        markDirty(id, content: content)
        syncShellStatusIfChanged()
        save()
    }

    func rememberVisual(_ state: OrbitAskVisualState, key: String, turnID: UUID, threadID: UUID) {
        setTurn(turnID, in: threadID, syncsShell: false, notifiesThreads: false) { turn in
            turn.visualStates = turn.visualStates ?? [:]
            turn.visualStates?[key] = state
        }
        save()
    }

    func setTurn(
        _ turnID: UUID, in id: UUID, syncsShell: Bool = true, notifiesThreads: Bool = true, textOnly: Bool = false,
        _ change: (inout BrowserAskTurn) -> Void
    ) {
        hydrateInPlace(id, evict: false, waitForPendingWrite: true)
        guard let index = threadIndex(id), !_threads[index].isCold,
            let turn = _threads[index].turns.firstIndex(where: { $0.id == turnID })
        else { return }
        let wasState = _threads[index].turns[turn].state
        let wasRunning = wasState.isRunning
        let wasAsking = !_threads[index].turns[turn].pendingApprovals.isEmpty
        let wasReconnecting = _threads[index].turns[turn].isReconnecting
        let wasReplyCount = _threads[index].turns[turn].reply.utf8.count
        let notifiesStructure: Bool
        if notifiesThreads || syncsShell {
            withMutation(keyPath: \.threads) {
                change(&_threads[index].turns[turn])
            }
            notifiesStructure = true
        } else {
            change(&_threads[index].turns[turn])
            let isSame =
                _threads[index].turns[turn].state == wasState
                && _threads[index].turns[turn].pendingApprovals.isEmpty != wasAsking
                && _threads[index].turns[turn].isReconnecting == wasReconnecting
            if isSame {
                tellThreadsSoon()
            } else {
                withMutation(keyPath: \.threads) {}
                syncShellStatusIfChanged()
            }
            notifiesStructure = !textOnly || !isSame
        }
        let updated = _threads[index].turns[turn]
        if textOnly || updated.reply.utf8.count != wasReplyCount || updated.state.isRunning != wasRunning {
            signalTextChanged(for: id)
        }
        if notifiesStructure { signalContentChanged(for: id) }
        let isAsking = !updated.pendingApprovals.isEmpty
        if wasRunning, !updated.state.isRunning {
            if updated.state == .done {
                memoryLearner?.completedTurn(at: turn, in: _threads[index])
            }
            turnEnded(turnID, in: id)
        } else if wasRunning, isAsking != wasAsking {
            restartLedger?.note(id, isAwaitingApproval: isAsking)
        }
        threadArchiveCoordinator.removeCachedTurns(for: id)
        markDirty(id, content: true)
        if syncsShell { syncShellStatusIfChanged() }
    }

    private func keepWork(of step: inout BrowserAskStep) {
        guard let work = step.work, !work.isEmpty else { return }
        let id = step.workID ?? UUID()
        step.workID = id
        Task { await works.write(work, as: id) }
    }

    func work(of step: BrowserAskStep, in threadID: UUID) async -> AgentStepWork? {
        guard step.work == nil, let id = step.workID else { return step.work }
        if let kept = await works.read(id) { return kept }
        guard let thread = threadMetadata(threadID), let mac = thread.hostDeviceID,
            let session = thread.remoteSessionID
        else { return nil }
        let generation = macGenerations[mac, default: 0]
        guard isCurrent(mac, generation), let work = await remote.work(id, of: session, on: mac),
            isCurrent(mac, generation), threadMetadata(threadID) != nil
        else { return nil }
        await works.write(work, as: id)
        return isCurrent(mac, generation) ? work : nil
    }

    private var picturesRootURL: URL {
        archive.url.deletingLastPathComponent().appending(path: "Pictures", directoryHint: .isDirectory)
    }

    func picturesDirectory(for id: UUID) -> URL {
        picturesRootURL.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func forgetPictures(of id: UUID) {
        let fm = FileManager.default
        func contents(_ folder: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
        let folders = contents(picturesRootURL).filter { folder in
            UUID(uuidString: folder.lastPathComponent).map { $0 == id || threadMetadata($0) == nil } ?? false
        }
        guard !folders.isEmpty else { return }
        let shown = Set(
            _threads.flatMap { thread -> [String] in
                let turns = thread.isCold ? (threadArchive(for: thread.id).read()?.turns ?? []) : thread.turns
                var copy = thread
                copy.turns = turns
                return copy.shownFiles + copy.turns.flatMap { OrbitAskMarkdown.linkedImageFiles(in: $0.reply) }
            }.map { ($0 as NSString).lastPathComponent })
        for folder in folders {
            let pictures = contents(folder)
            let gone = pictures.filter { !shown.contains($0.lastPathComponent) }
            for picture in gone { try? fm.removeItem(at: picture) }
            if gone.count == pictures.count { try? fm.removeItem(at: folder) }
        }
    }

    func forgetWorks(of turns: [BrowserAskTurn]) {
        let chats = Set(_threads.compactMap(AskFileCache.Chat.init))
        Task { [files] in await files.keep(only: chats) }
        let removed = Set(turns.flatMap(\.steps).compactMap(\.workID))
        guard !removed.isEmpty else { return }
        let resident = Set(_threads.filter { !$0.isCold }.flatMap(\.turns).flatMap(\.steps).compactMap(\.workID))
        let coldIDs = _threads.filter(\.isCold).map(\.id)
        let dir = threadsDirectory
        Task.detached(priority: .utility) { [works] in
            var kept = resident
            for id in coldIDs {
                let archive = OhmLocalArchive<BrowserAskThread>(url: dir.appending(path: "\(id.uuidString).json"))
                if let loaded = archive.read() {
                    kept.formUnion(loaded.turns.flatMap(\.steps).compactMap(\.workID))
                }
            }
            let gone = removed.subtracting(kept)
            if !gone.isEmpty { await works.remove(gone) }
        }
    }

    private struct SaveBatch: Sendable {
        var writes: [(id: UUID, url: URL, version: UInt64, turn: Int, thread: BrowserAskThread)]
        var deletes: [(id: UUID, url: URL, version: UInt64, turn: Int)]
        var index: (url: URL, version: UInt64, turn: Int, threads: [BrowserAskThread])?
    }

    private struct SaveOutcome: Sendable {
        var written: [(id: UUID, version: UInt64)] = []
        var failedWrites: [(id: UUID, version: UInt64, error: String)] = []
        var deleted: [(id: UUID, version: UInt64)] = []
        var failedDeletes: [(id: UUID, version: UInt64, error: String)] = []
        var indexSavedVersion: UInt64?
        var indexAttemptedVersion: UInt64?
        var indexError: String?
    }

    nonisolated private static func writeChecked<Value: Encodable>(_ value: Value, to url: URL) throws {
        let encoded = try OhmLocalArchiveQueue.encoder.encode(value)
        let data = OhmLocalArchiveQueue.redactJSONStrings(encoded)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    nonisolated private static func readChecked<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value {
        let data = try Data(contentsOf: url)
        return try OhmLocalArchiveQueue.decoder.decode(type, from: data)
    }

    private func makeSaveBatch(forceAllDirty: Bool) -> SaveBatch? {
        let wantsIndex = indexDirty && (forceAllDirty || queuedIndexVersion != indexEditVersion)
        var writes: [(id: UUID, url: URL, version: UInt64, turn: Int, thread: BrowserAskThread)] = []
        for id in dirtyThreadIDs {
            guard let index = threadIndex(id), !_threads[index].isCold,
                !threadArchiveCoordinator.hasFailed(id)
            else {
                continue
            }
            let version = threadEditVersion[id, default: 0]
            if !forceAllDirty, !wantsIndex, queuedThreadVersion[id] == version { continue }
            let url = threadArchive(for: id).url
            writes.append(
                (
                    id: id, url: url, version: version, turn: OhmLocalArchiveQueue.nextTurn(for: url),
                    thread: _threads[index]
                ))
        }
        var deletes: [(id: UUID, url: URL, version: UInt64, turn: Int)] = []
        for id in deletedThreadIDs {
            let version = threadEditVersion[id, default: 0]
            if !forceAllDirty, queuedThreadVersion[id] == version { continue }
            let url = threadArchive(for: id).url
            deletes.append((id: id, url: url, version: version, turn: OhmLocalArchiveQueue.nextTurn(for: url)))
        }
        let allDirtyIncluded = dirtyThreadIDs.allSatisfy { id in writes.contains { $0.id == id } }
        let index: (url: URL, version: UInt64, turn: Int, threads: [BrowserAskThread])?
        if wantsIndex, allDirtyIncluded {
            index = (
                url: indexArchive.url, version: indexEditVersion,
                turn: OhmLocalArchiveQueue.nextTurn(for: indexArchive.url),
                threads: _threads
            )
        } else {
            index = nil
        }
        guard !writes.isEmpty || !deletes.isEmpty || index != nil else { return nil }
        return SaveBatch(writes: writes, deletes: deletes, index: index)
    }

    nonisolated private static func executeSaveBatch(_ batch: SaveBatch) -> SaveOutcome {
        var outcome = SaveOutcome()
        let fm = FileManager.default
        for item in batch.deletes {
            defer { OhmLocalArchiveQueue.markCompleted(item.url, turn: item.turn) }
            do {
                if fm.fileExists(atPath: item.url.path) {
                    try fm.removeItem(at: item.url)
                }
                outcome.deleted.append((id: item.id, version: item.version))
            } catch {
                outcome.failedDeletes.append((id: item.id, version: item.version, error: error.localizedDescription))
            }
        }
        for item in batch.writes {
            defer { OhmLocalArchiveQueue.markCompleted(item.url, turn: item.turn) }
            do {
                try writeChecked(item.thread.archived, to: item.url)
                outcome.written.append((id: item.id, version: item.version))
            } catch {
                outcome.failedWrites.append((id: item.id, version: item.version, error: error.localizedDescription))
            }
        }
        if let index = batch.index {
            defer { OhmLocalArchiveQueue.markCompleted(index.url, turn: index.turn) }
            outcome.indexAttemptedVersion = index.version
            if !outcome.failedWrites.isEmpty {
                outcome.indexError = "Skipped index commit after thread write failure"
            } else {
                do {
                    let snapshot = AskThreadIndex(threads: index.threads.map(AskThreadSummary.init(of:)))
                    try writeChecked(snapshot, to: index.url)
                    outcome.indexSavedVersion = index.version
                } catch {
                    outcome.indexError = error.localizedDescription
                }
            }
        }
        return outcome
    }

    private func applySaveOutcome(_ outcome: SaveOutcome) {
        var firstError: String?
        for item in outcome.deleted {
            if queuedThreadVersion[item.id] == item.version { queuedThreadVersion.removeValue(forKey: item.id) }
            if threadEditVersion[item.id, default: 0] == item.version {
                deletedThreadIDs.remove(item.id)
            }
        }
        for item in outcome.failedDeletes {
            if queuedThreadVersion[item.id] == item.version { queuedThreadVersion.removeValue(forKey: item.id) }
            if deletedThreadIDs.contains(item.id), threadEditVersion[item.id, default: 0] == item.version {
                firstError = firstError ?? item.error
            }
        }
        for item in outcome.written {
            if queuedThreadVersion[item.id] == item.version { queuedThreadVersion.removeValue(forKey: item.id) }
            let isNewer = persistedThreadVersion[item.id].map { item.version >= $0 } ?? true
            if isNewer {
                persistedThreadVersion[item.id] = item.version
                persistedThreadIDs.insert(item.id)
            }
            if threadEditVersion[item.id, default: 0] == item.version {
                dirtyThreadIDs.remove(item.id)
            }
        }
        for item in outcome.failedWrites {
            if queuedThreadVersion[item.id] == item.version { queuedThreadVersion.removeValue(forKey: item.id) }
            let alreadyPersisted = persistedThreadVersion[item.id].map { $0 >= item.version } ?? false
            guard !alreadyPersisted, threadEditVersion[item.id, default: 0] == item.version else { continue }
            dirtyThreadIDs.insert(item.id)
            firstError = firstError ?? item.error
        }
        if let savedIndexVersion = outcome.indexSavedVersion {
            if queuedIndexVersion == savedIndexVersion { queuedIndexVersion = nil }
            let isNewer = persistedIndexVersion.map { savedIndexVersion >= $0 } ?? true
            if isNewer { persistedIndexVersion = savedIndexVersion }
            if indexEditVersion == savedIndexVersion { indexDirty = false }
        } else if let attempted = outcome.indexAttemptedVersion, let indexError = outcome.indexError {
            if queuedIndexVersion == attempted { queuedIndexVersion = nil }
            let alreadyPersisted = persistedIndexVersion.map { $0 >= attempted } ?? false
            if !alreadyPersisted, indexEditVersion == attempted {
                indexDirty = true
                firstError = firstError ?? indexError
            }
        }
        lastArchiveError = firstError
        if indexDirty, outcome.failedWrites.isEmpty, outcome.indexError == nil,
            queuedIndexVersion == nil, dirtyThreadIDs.isEmpty
        {
            save()
        }
    }

    /// Writes only dirty per-thread files and the lightweight `index.json` asynchronously off the main thread.
    /// Retains dirty state until the write callback confirms success so failures retry on the next save.
    func save() {
        guard let batch = makeSaveBatch(forceAllDirty: false) else { return }
        for item in batch.writes { queuedThreadVersion[item.id] = item.version }
        for item in batch.deletes { queuedThreadVersion[item.id] = item.version }
        if let index = batch.index { queuedIndexVersion = index.version }
        archiveQueue.async { [weak self] in
            let outcome = Self.executeSaveBatch(batch)
            Task { @MainActor [weak self] in
                self?.applySaveOutcome(outcome)
            }
        }
    }

    func saveNow() {
        if let batch = makeSaveBatch(forceAllDirty: true) {
            let outcome = archiveQueue.sync { Self.executeSaveBatch(batch) }
            applySaveOutcome(outcome)
        } else {
            archiveQueue.sync {}
        }
        indexArchive.flush()
        flushDrafts()
        draftsArchive.flush()
        draftAttachmentsArchive.flush()
    }

    /// Incrementally updates only the changed composer key in persisted drafts and enqueues a write only on change.
    private func persistDraft(for id: UUID?) {
        persistDrafts(for: [id])
    }

    private func persistDrafts(for ids: [UUID?]) {
        var textChanged = false
        var attachmentsChanged = false
        for id in ids {
            if syncPersistedDraft(for: id) { textChanged = true }
            if syncPersistedDraftAttachments(for: id) { attachmentsChanged = true }
        }
        if textChanged {
            draftsDirty = false
            draftsArchive.writeSoon(persistedDrafts)
        }
        if attachmentsChanged {
            draftAttachmentsDirty = false
            draftAttachmentsArchive.writeSoon(persistedDraftAttachments)
        }
    }

    @discardableResult
    private func syncPersistedDraft(for id: UUID?) -> Bool {
        let key = id?.uuidString ?? Self.newDraftKey
        let raw = composers[id]?.draft ?? ""
        let value = Self.hasDraftText(raw) ? raw : nil
        guard persistedDrafts[key] != value else { return false }
        persistedDrafts[key] = value
        draftsDirty = true
        return true
    }

    @discardableResult
    private func syncPersistedDraftAttachments(for id: UUID?) -> Bool {
        let key = id?.uuidString ?? Self.newDraftKey
        let files = composers[id]?.files ?? []
        let value = files.isEmpty ? nil : files
        guard persistedDraftAttachments[key] != value else { return false }
        persistedDraftAttachments[key] = value
        draftAttachmentsDirty = true
        return true
    }

    private func flushDrafts() {
        if draftsDirty {
            draftsDirty = false
            draftsArchive.writeSoon(persistedDrafts)
        }
        if draftAttachmentsDirty {
            draftAttachmentsDirty = false
            draftAttachmentsArchive.writeSoon(persistedDraftAttachments)
        }
    }

    /// Reconciles persisted drafts and attachments with all composers after direct dictionary mutations in extensions.
    func saveDrafts() {
        var seen = Set<String>(minimumCapacity: composers.count)
        var seenAttachments = Set<String>(minimumCapacity: composers.count)
        var changed = false
        var attachmentsChanged = false
        for (id, composer) in composers {
            let key = id?.uuidString ?? Self.newDraftKey
            if Self.hasDraftText(composer.draft) {
                seen.insert(key)
                if persistedDrafts[key] != composer.draft {
                    persistedDrafts[key] = composer.draft
                    changed = true
                }
            }
            if !composer.files.isEmpty {
                seenAttachments.insert(key)
                if persistedDraftAttachments[key] != composer.files {
                    persistedDraftAttachments[key] = composer.files
                    attachmentsChanged = true
                }
            }
        }
        if seen.count != persistedDrafts.count {
            for key in Array(persistedDrafts.keys) where !seen.contains(key) {
                persistedDrafts.removeValue(forKey: key)
                changed = true
            }
        }
        if seenAttachments.count != persistedDraftAttachments.count {
            for key in Array(persistedDraftAttachments.keys) where !seenAttachments.contains(key) {
                persistedDraftAttachments.removeValue(forKey: key)
                attachmentsChanged = true
            }
        }
        if changed || draftsDirty {
            draftsDirty = false
            draftsArchive.writeSoon(persistedDrafts)
        }
        if attachmentsChanged || draftAttachmentsDirty {
            draftAttachmentsDirty = false
            draftAttachmentsArchive.writeSoon(persistedDraftAttachments)
        }
    }

    private static func hasDraftText(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) { return true }
        }
        return false
    }

    private func initialModelTitle(providerID: String?, modelID: String?, hostDeviceID: UUID? = nil) -> String? {
        let provider = provider(providerID, for: hostDeviceID)
        return (provider?.models.first { $0.id == modelID } ?? provider?.defaultModel)?.title
    }

    func scheduleFolderRefresh(for paths: [String]) {
        let missing = paths.filter { path in
            !pendingFolderChecks.contains(path)
                && (resolvedPaths[path] == nil || folderAvailability[path] == nil)
        }
        guard !missing.isEmpty else { return }
        pendingFolderChecks.formUnion(missing)
        Task { @MainActor [weak self] in
            let (resolved, available) = await AskThreadArchive.resolveFolders(missing)
            guard let self else { return }
            self.pendingFolderChecks.subtract(missing)
            for (raw, whole) in resolved where self.resolvedPaths[raw] != whole {
                self.resolvedPaths[raw] = whole
            }
            for (path, exists) in available where self.folderAvailability[path] != exists {
                self.folderAvailability[path] = exists
            }
            await self.readFolderFacts(at: Set(resolved.values))
        }
    }

    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    nonisolated static func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + String(path.dropFirst(home.count)) : path
    }

    nonisolated private static let maximumKeptPictureBytes = 50 * 1024 * 1024
    nonisolated private static let maximumKeptPicturePixels = 1_600

    nonisolated private static func shouldKeepCopy(of path: String, excludingRoot root: URL) -> Bool {
        let rootPath = root.resolvingSymlinksInPath().path(percentEncoded: false)
        let candidatePath = URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
        if candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/") { return false }
        return BrowserAskStep.isTemporaryPath(path)
    }

    /// Snapshots a temporary image immediately via APFS copy before the agent can remove it in the next command.
    nonisolated private static func snapshotTemporaryPicture(
        at path: String, callID: String, into folder: URL
    ) -> String? {
        let fm = FileManager.default
        let source = URL(filePath: path)
        guard let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true,
            let size = values.fileSize, size > 0, size <= maximumKeptPictureBytes
        else { return nil }
        let ext = (path as NSString).pathExtension.lowercased()
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            .replacing(/[^A-Za-z0-9._-]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
        let safeStem = stem.isEmpty ? "image" : String(stem.prefix(48))
        let digest = String(BrowserAskPageContext.fingerprint(of: "\(callID)|\(path)").prefix(12))
        let targetName = ext.isEmpty ? "\(digest)-\(safeStem)" : "\(digest)-\(safeStem).\(ext)"
        let target = folder.appending(path: targetName)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path(percentEncoded: false)) {
                try? fm.removeItem(at: target)
            }
            try fm.copyItem(at: source, to: target)
            return target.path(percentEncoded: false)
        } catch {
            return nil
        }
    }

    /// Measures and shrinks a snapshotted temporary image to a compact HEIC/JPEG/PNG copy when smaller.
    nonisolated static func compactKeptPicture(
        at path: String, in folder: URL
    ) async -> (path: String?, size: BrowserAskStep.PictureSize?) {
        await Task.detached(priority: .utility) {
            let sourceURL = URL(filePath: path)
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
                let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int,
                rawWidth > 0, rawHeight > 0
            else { return (nil, nil) }
            let swapsAxes = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
            let width = swapsAxes ? rawHeight : rawWidth
            let height = swapsAxes ? rawWidth : rawHeight
            let measured = BrowserAskStep.PictureSize(width: width, height: height)
            let sourceSize =
                (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? Int.max
            let isTall = Double(height) > 2.6 * Double(width)
            let maxSide =
                isTall
                ? min(Int((Double(maximumKeptPicturePixels) * Double(height) / Double(width) / 2).rounded(.up)), 8_000)
                : maximumKeptPicturePixels
            let targetMax = min(max(width, height), maxSide)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, targetMax),
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return (nil, measured)
            }
            let hasAlpha = properties[kCGImagePropertyHasAlpha] as? Bool == true
            let formats: [(UTType, String, Double?)] =
                hasAlpha
                ? [(.heic, "heic", 0.78), (.png, "png", nil)]
                : [(.heic, "heic", 0.78), (.jpeg, "jpg", 0.78)]
            var best: (data: Data, ext: String)?
            for (type, ext, quality) in formats {
                let data = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
                    continue
                }
                let destProps: CFDictionary? = quality.map {
                    [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary
                }
                CGImageDestinationAddImage(dest, thumbnail, destProps)
                if CGImageDestinationFinalize(dest), data.length < sourceSize,
                    best.map({ data.length < $0.data.count }) ?? true
                {
                    best = (data as Data, ext)
                }
            }
            guard let best else { return (nil, measured) }
            let stem = (sourceURL.deletingPathExtension().lastPathComponent)
            let target = folder.appending(path: "\(stem).\(best.ext)")
            if target.path(percentEncoded: false) == path {
                do {
                    try best.data.write(to: target, options: .atomic)
                    return (path, measured)
                } catch {
                    return (nil, measured)
                }
            }
            do {
                try best.data.write(to: target, options: .atomic)
                return (target.path(percentEncoded: false), measured)
            } catch {
                try? FileManager.default.removeItem(at: target)
                return (nil, measured)
            }
        }.value
    }

    nonisolated static func measureImageDimensions(at path: String) async -> BrowserAskStep.PictureSize? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
                let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int,
                rawWidth > 0, rawHeight > 0
            else { return nil }
            let swapsAxes = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
            return BrowserAskStep.PictureSize(
                width: swapsAxes ? rawHeight : rawWidth, height: swapsAxes ? rawWidth : rawHeight)
        }.value
    }
}
