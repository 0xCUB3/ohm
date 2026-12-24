import Foundation
import ImageIO
import Observation
import OhmCore

// MARK: - Types

/// What a paired Mac last offered, the model last chosen there, so its models show at once next time, and what it
/// still has to hear.
struct AskMacModels: Codable, Sendable {
    var snapshot: RemoteProviderSettingsSnapshot?
    var providerID: String?
    var modelID: String?
    var effortID: String?
    /// What the person did here to the Mac's chats and it hasn't heard yet, by the Mac's ID for each.
    var changes: [UUID: ChatChange]?
    /// The Spaces a chat may start in on the Mac.
    var spaceIDs: [UUID]?
    /// The folders its chats use and when each last was, for a device that doesn't have those chats itself.
    var folders: [String: Date]?
    /// What the Mac says of those folders and what the person chose for each.
    var entries: [ChatFolder]?
}

/// How far an answer to a paired Mac got. One that arrived is forgotten.
enum AskAnswerDelivery {
    case sending
    case failed
}

/// What a chat's next prompt carries, the same in every field that shows the chat. Never saved.
struct AskComposer {
    var draft = ""
    var page: BrowserAskPageContext?
    /// The open tabs it carries beside its page.
    var tabs: [UUID] = []
    var quotes: [ChatQuote] = []
    var files: [BrowserAskAttachment] = []
    /// What the person took out before there was a chat to keep it.
    var omitsPage = false
    var takenOut = BrowserAskTakenOut()
}

/// What a chat's agent offers whoever writes there, as it last said.
struct AskOffer {
    var suggestion: String?
    var commands: [HarnessCommand] = []
}

/// Ohm's Ask: its threads and their turns, the agents and models it can ask,
/// and the Macs that run it. A thread runs on this Mac's agents or, over
/// Device Link, on a paired Mac, in the project folder the thread names. The
/// store exists only once the person opens Ask, and reads its threads from
/// disk then.
@Observable
@MainActor
final class AskSessionStore {
    // MARK: - Static Variables

    static let fullAccessKey = "ohm.ask.fullAccess"
    private static let deltaBatchInterval: Duration = .milliseconds(100)
    /// How long the tabs a finished chat opened stay before they close by themselves.
    private static let agentTabLife: Duration = .seconds(15 * 60)
    private static let stepsSaveDelay: Duration = .seconds(1)
    private static let prewarmDebounce: Duration = .milliseconds(150)
    /// How often, and how many times, to ask a Mac still checking its agents what it found.
    private static let remoteProgressInterval: Duration = .seconds(1)
    private static let remoteProgressLimit = 12
    /// How long to wait before each new try at a Mac that didn't answer; the last repeats.
    static let remoteRetryDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(30), .seconds(60)]
    /// How long a turn waits before each new try during a short outage.
    static let reconnectDelays: [Duration] = [.seconds(1), .seconds(4), .seconds(10)]

    // MARK: - Variables

    /// Optional observer invoked for live local-thread turn events (used by `OhmMacDeviceLinkHost` for direct streaming).
    /// Sends one of this Mac's own chats to another, where it can.
    @ObservationIgnored var sendChat: ((ChatMoveRequest) async -> ChatMoveAnswer)?
    /// The chats on their way to another Mac, and those that went.
    var moves: [UUID: Move] = [:]
    @ObservationIgnored var onTurnEvent: ((UUID, UUID, BrowserAskEvent) -> Void)?
    /// Whether a Space is locked, which keeps every chat of it out of sight. Without it, every Space is.
    @ObservationIgnored var isSpaceLocked: ((UUID) -> Bool)?
    @ObservationIgnored var spaceIDForTab: ((UUID) -> UUID?)?
    /// The Space given while it is there, or else the default one.
    @ObservationIgnored var homeSpaceID: ((UUID?) -> UUID?)?
    /// The linked Macs whose chats are kept up to date, on a Mac.
    @ObservationIgnored var followed: (macs: [UUID], task: Task<Void, Never>)?
    /// Opens a link in a reply about the page given, where every window shares
    /// one way to; false for one only the system opens.
    @ObservationIgnored var openLink: ((URL, BrowserAskReadPage?) -> Bool)?
    /// Told when a chat is over for good, deleted or settled past its Undo, so the tabs it opened close.
    @ObservationIgnored var onThreadOver: ((UUID) -> Void)?

    /// Every thread, most recently used first.
    var threads: [BrowserAskThread]
    private(set) var previewTabIDs: [UUID: [UUID]] = [:]
    /// What each Space shows, once someone looked there.
    var shown: [UUID: Shown] = [:]
    /// The chat last beside each tab.
    @ObservationIgnored var chatsBesideTabs: [UUID: UUID] = [:]
    /// What each thread's next prompt carries, under nil before a thread exists.
    var composers: [UUID?: AskComposer] = [:]
    private var offers: [UUID: AskOffer] = [:]
    /// The agents this Mac can run, empty on a device that only asks Macs.
    private(set) var providers: [BrowserAskProvider] = []
    /// What each paired Mac last said it offers, this launch or an earlier one, and what was chosen of it.
    var macModels: [UUID: AskMacModels] = [:]
    /// The one refresh running for each paired Mac, which every caller shares.
    private var remoteRefreshes: [UUID: (task: Task<Void, Never>, isForced: Bool)] = [:]
    var refreshingRemoteHosts: Set<UUID> { Set(remoteRefreshes.keys) }
    /// The paired Macs whose last refresh got no answer.
    private(set) var silentRemoteHosts: Set<UUID> = []
    private(set) var requestingAccessHostIDs: Set<UUID> = []
    private(set) var isRefreshingProviders = false
    /// Whether this Mac has looked for its agents since Ask opened.
    private(set) var hasFoundProviders = false

    /// The provider, model and effort a new thread starts with.
    var defaultProviderID: String?
    var defaultModelID: String?
    var defaultEffortID: String?

    /// What this Mac last said it offers, once Settings asked.
    private(set) var localSnapshot: RemoteProviderSettingsSnapshot?

    /// Whether this Mac's agents edit files and run commands in a chat's folder without asking in Ask. Kept for next
    /// launch.
    var grantsFullAccess = UserDefaults.standard.bool(forKey: AskSessionStore.fullAccessKey) {
        didSet {
            UserDefaults.standard.set(grantsFullAccess, forKey: Self.fullAccessKey)
            stopFreeAgents()
        }
    }

    /// How far this Mac's agents act without asking. Kept for next launch.
    var trust = OhmAskTrust.saved {
        didSet {
            trust.save()
            guard trust.dial != oldValue.dial else { return }
            trustDialChanged?(!isTakingPermissions)
            stopFreeAgents()
        }
    }

    /// Stops the agents that began to work in their folder without asking and may no longer: one already running so
    /// can't be held to less.
    func stopFreeAgents() {
        for thread in threads
        where thread.isRunning && workingFreely.contains(thread.id) && !permissions(of: thread.id).worksFreely {
            stop(thread.id)
        }
    }

    /// How far agents go in chat `id`, whose folder may have a permission level of its own.
    private func permissions(of id: UUID) -> AskPermissions {
        AskPermissions(dial: dial(of: id), editsFiles: grantsFullAccess)
    }

    /// How far this Mac's agents go, as a linked device sees and changes it.
    var permissions: AskPermissions {
        get { AskPermissions(dial: trust.dial, editsFiles: grantsFullAccess) }
        set {
            if trust.dial != newValue.dial { trust.dial = newValue.dial }
            if grantsFullAccess != newValue.editsFiles { grantsFullAccess = newValue.editsFiles }
        }
    }
    /// The receipts of notes the person forgot since launch, by turn and place, which taking it back shows again.
    @ObservationIgnored private var concealed: [UUID: [Int: BrowserAskMemoryReceipt]] = [:]
    /// Whether another device is changing the permissions now.
    @ObservationIgnored private var isTakingPermissions = false
    /// This Mac's chats whose running agent works in their folder without asking.
    @ObservationIgnored private var workingFreely: Set<UUID> = []
    /// The chats whose last message came from another device, where the person is.
    @ObservationIgnored private var askedElsewhere: Set<UUID> = []

    /// The one Mac whose chats the list shows, or nil for every Mac's. Kept for next launch.
    var shownMacID = UserDefaults.standard.string(forKey: "ohm.ask.shownMac").flatMap(UUID.init(uuidString:)) {
        didSet { UserDefaults.standard.set(shownMacID?.uuidString, forKey: "ohm.ask.shownMac") }
    }
    /// The one folder whose chats the list shows, by its group's key, where a Space has it. Kept for next launch.
    var shownFolder = UserDefaults.standard.string(forKey: "ohm.ask.shownFolder") {
        didSet { UserDefaults.standard.set(shownFolder, forKey: "ohm.ask.shownFolder") }
    }
    /// Told once the person chose another mode for Ask, which is saved by then, and whether they did here rather than
    /// on a linked device.
    @ObservationIgnored var trustDialChanged: ((_ isHere: Bool) -> Void)?

    /// Whether this device runs Ask itself, which only a Mac does.
    var runsLocally: Bool { local != nil }

    /// This device's name in the commands a person runs on another Mac.
    var localHostDisplayName: String { Self.hostName() }

    /// The same in the lists views draw again and again. Asking the system waits for another process.
    private static let listedHostName = hostName()

    private static func hostName() -> String {
        #if os(macOS)
            let rawName = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (rawName?.isEmpty == false ? rawName : nil) ?? String(localized: "This Mac")
        #else
            return String(localized: "This Device")
        #endif
    }

    /// Shell-safe command to grant this device `Run Ask & Tabs` access on a host Mac.
    var hostAccessGrantCommand: String {
        let escaped = localHostDisplayName.replacingOccurrences(of: "'", with: "'\\''")
        return "ohm devices access '\(escaped)' ask"
    }

    /// This Mac, when it runs Ask, then the paired Macs.
    var hosts: [BrowserAskHost] {
        let localName: String
        let localSymbol: String
        #if os(macOS)
            localName = Self.listedHostName
            localSymbol = localName.localizedCaseInsensitiveContains("book") ? "laptopcomputer" : "desktopcomputer"
        #else
            localName = String(localized: "This Mac")
            localSymbol = "desktopcomputer"
        #endif
        let thisMac = BrowserAskHost(
            id: nil, name: localName, symbol: localSymbol, isReachable: true)
        let local = runsLocally ? [thisMac] : []
        return local
            + deviceLink.pairedMacs.map {
                BrowserAskHost(id: $0.id, name: $0.name, symbol: $0.symbol, isReachable: $0.isReachable)
            }
    }

    @ObservationIgnored private let local: (any BrowserAskBackend)?
    @ObservationIgnored let remote: any BrowserAskBackend
    @ObservationIgnored let deviceLink: DeviceLinkSessionStore
    @ObservationIgnored private let archive: OhmLocalArchive<[BrowserAskThread]>
    @ObservationIgnored private let draftsArchive: OhmLocalArchive<[String: String]>
    @ObservationIgnored private let works: AskStepWorkArchive
    /// What chats that run on paired Macs show.
    @ObservationIgnored let files: AskFileCache
    /// What Ohm knows of the sites replies link to.
    @ObservationIgnored var sites: OrbitAskSites?
    @ObservationIgnored private let macArchive: OhmLocalArchive<[UUID: AskMacModels]>
    @ObservationIgnored let lastFolders: AskLastFolders
    /// What this Mac's folders say of themselves and what the person chose for each, by path. Only the choices are kept.
    var folders: [String: ChatFolder] = [:]
    /// Where each path chats use really leads, looked up once.
    @ObservationIgnored var resolvedPaths: [String: String] = [:]
    /// Reads what a folder of this Mac says of itself. Nil on a device that runs no agents.
    @ObservationIgnored var readFolder: ((String) async -> ChatFolder)?
    @ObservationIgnored let folderArchive: OhmLocalArchive<[String: ChatFolderSettings]>
    /// The title being written for each thread. A title lands only while its entry is here.
    @ObservationIgnored private var titleTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var stepsSave: Task<Void, Never>?
    @ObservationIgnored private let reconnectDelays: [Duration]
    /// The task streaming each running turn, by turn ID.
    @ObservationIgnored var running: [UUID: Task<Void, Never>] = [:]
    /// Live cross-provider delegated subagent tasks and waiter continuations.
    @ObservationIgnored var orchestration = OrchestrationState()
    /// The last sync with each paired Mac, which the next one waits for.
    @ObservationIgnored var macSyncs: [UUID: Task<Void, Never>] = [:]
    /// Monotonic counter guarding local provider-default sync against out-of-order apply completions.
    @ObservationIgnored private var providerSettingsSyncGeneration = 0
    /// Monotonic counter ensuring concurrent provider scans never commit stale snapshots.
    @ObservationIgnored private var providerRefreshGeneration = 0
    @ObservationIgnored private var providerRefreshTask: Task<Void, Never>?
    /// Active delta batchers keyed by thread ID so stop/redirect flushes
    /// buffered text and reasoning synchronously before changing turn state.
    @ObservationIgnored private var activeDeltaBatchers: [UUID: AskDeltaBatcher] = [:]
    /// Threads whose folder the person cleared since their last turn, which
    /// the next turn tells a paired Mac.
    @ObservationIgnored private var clearedWorkspaces: Set<UUID> = []
    /// Who holds the page each thread's hand works on, by thread ID.
    @ObservationIgnored private var leaseGates: [UUID: OhmHandLeaseGate] = [:]
    /// Threads currently visible on screen per Ask surface (full tab, drawer), so
    /// completions mark unread iff no surface is showing the thread.
    @ObservationIgnored private var viewedThreadBySurface: [UUID: UUID] = [:]
    /// The thread each linked device has on its screen, which is read there as it would be here.
    @ObservationIgnored private var viewedThreadByDevice: [UUID: UUID] = [:]
    /// Whether the person can see this device's windows. What they show isn't read while Ohm is behind another app or
    /// the screen is off, and is once they are back.
    var isPersonHere = true {
        didSet { if isPersonHere { for id in Set(viewedThreadBySurface.values) { markRead(id) } } }
    }
    /// The paired Macs whose chats are here as they are now, rather than as they last were.
    var heardMacs: Set<UUID> = []
    /// The chat a notification or a link asks for, by its Mac's ID, until a window shows it.
    var requestedChatID: UUID?
    /// Pending thread UUID reserved by an unsaved draft composer pre-warm so
    /// `startThread` adopts the exact pre-warmed socket and harness session.
    @ObservationIgnored private var reservedDraft: (threadID: UUID, spaceID: UUID?)?
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?
    /// The answers still on their way to the paired Mac that asked, by approval ID.
    private(set) var answerDeliveries: [UUID: AskAnswerDelivery] = [:]
    /// Active remote Live Page takeover presentation shown over Ask (never a new window on Mac).
    var activeTakeover: AskTakeoverRequest?
    /// Client coordinator for remote Live Page sessions, 2FA code handoff, and remote agent surfaces.
    @ObservationIgnored let takeover: AskTakeoverController

    // MARK: - Initializers

    init(
        local: (any BrowserAskBackend)?, remote: any BrowserAskBackend, deviceLink: DeviceLinkSessionStore,
        archive: OhmLocalArchive<[BrowserAskThread]> = OhmLocalArchive("Ask", "threads.json"),
        lastFolders: AskLastFolders = .shared,
        reconnectDelays: [Duration] = AskSessionStore.reconnectDelays
    ) {
        self.local = local
        self.remote = remote
        self.deviceLink = deviceLink
        self.takeover = AskTakeoverController(bridge: deviceLink.bridge)
        self.archive = archive
        self.lastFolders = lastFolders
        let folder = archive.url.deletingLastPathComponent()
        draftsArchive = OhmLocalArchive(url: folder.appending(path: "drafts.json"))
        macArchive = OhmLocalArchive(
            url: folder.appending(path: "mac-models.json"))
        works = AskStepWorkArchive(folder: folder.appending(path: "Work"))
        files = AskFileCache(folder: OhmLocalArchive<Data>(url: folder.appending(path: "Files")).cachesURL)
        folderArchive = OhmLocalArchive(url: folder.appending(path: "folders.json"))
        self.reconnectDelays = reconnectDelays
        _ = OrbitGeneralSettingsPane.migrateWorkingShelfPreference()
        // A turn that was running when Ohm last quit didn't finish. Also scrub
        // any remote memory receipts and legacy forgotten local receipts left
        // in an older archive so note identifiers, titles, scopes, paths, or
        // excerpts cannot linger after forgetting.
        var scrubbedLegacyExcerpts = false
        threads = (archive.read() ?? []).map { loaded in
            var thread = loaded
            if thread.hostDeviceID != nil {
                let scrubbed = thread.archived
                if scrubbed != thread {
                    thread = scrubbed
                    scrubbedLegacyExcerpts = true
                }
            } else {
                for turn in thread.turns.indices {
                    for receipt in thread.turns[turn].memoryReceipts.indices
                    where thread.turns[turn].memoryReceipts[receipt].excerpt == "" {
                        let before = thread.turns[turn].memoryReceipts[receipt]
                        thread.turns[turn].memoryReceipts[receipt].concealContent(remotePlaceholder: false)
                        if thread.turns[turn].memoryReceipts[receipt] != before {
                            scrubbedLegacyExcerpts = true
                        }
                    }
                }
            }
            if thread.remoteSessionID != nil, thread.isRunning {
                // Its Mac went on with it, and says how it went once it is reached.
                thread.turns[thread.turns.count - 1].isReconnecting = true
            } else if let index = thread.turns.indices.last, thread.turns[index].state.isRunning {
                thread.turns[index].state = .stopped
                thread.turns[index].endedByQuit = true
                thread.turns[index].approval = nil
                Self.settleUnfinishedSteps(of: &thread.turns[index], as: .interrupted)
            }
            thread.isQueuePaused = !thread.queue.isEmpty
            // One from before chats had a Space is in the one it was last used in.
            thread.spaceID =
                thread.spaceID
                ?? thread.turns.reversed().lazy.compactMap { $0.spaceID ?? $0.attachedPage?.spaceID }.first
            return thread
        }.sorted { $0.updatedAt > $1.updatedAt }
        // A chat nobody wrote in goes when it closes, and one still here comes from before that. Drafts aren't kept.
        let count = threads.count
        threads.removeAll(where: isBlank)
        if threads.count != count { scrubbedLegacyExcerpts = true }
        macModels = macArchive.read() ?? [:]
        folders = (folderArchive.read() ?? [:]).reduce(into: [:]) {
            $0[$1.key] = ChatFolder(path: $1.key, settings: $1.value)
        }
        for (rawKey, text) in draftsArchive.read() ?? [:]
        where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let key: UUID? = rawKey == Self.newDraftKey ? nil : UUID(uuidString: rawKey)
            guard rawKey == Self.newDraftKey || key != nil else { continue }
            composers[key] = AskComposer(draft: text)
        }
        if scrubbedLegacyExcerpts { save() }
        for thread in threads where thread.lifecycleState == .unreachable { rejoin(thread.id) }
        local?.listenForOffers { [weak self] id, offer in
            switch offer {
            case .suggestion(let text): self?.offers[id, default: .init()].suggestion = text
            case .commands(let commands): self?.offers[id, default: .init()].commands = commands
            }
        }
    }

    // MARK: - Actions - Providers

    /// Asks this Mac which agents are installed and what they offer.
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
                let refreshed = await local.providers()
                guard scannedGeneration == self.providerRefreshGeneration else { continue }
                self.providers = refreshed
                self.hasFoundProviders = true
                if self.defaultProviderID == nil
                    || !self.providers.contains(where: { $0.id == self.defaultProviderID })
                {
                    let provider = self.providers.first(where: \.isReady) ?? self.providers.first
                    self.defaultProviderID = provider?.id
                    self.defaultModelID = provider?.defaultModel?.id
                    self.defaultEffortID = provider?.defaultModel?.defaultEffortID
                }
            }
        }
        providerRefreshTask = task
        await task.value
    }

    /// Reads the CLI provider status/configuration snapshot for `scope` (This Mac, a linked Mac, or All Macs).
    func fetchProviderSettings(
        scope: ProviderSettingsScope = .thisMac,
        forceRefresh: Bool = false
    ) async -> (snapshot: RemoteProviderSettingsSnapshot?, warning: String?) {
        switch scope {
        case .thisMac, .allMacs:
            guard let local else { return (nil, nil) }
            let snapshot = await local.providerSettingsSnapshot(forceRefresh: forceRefresh)
            localSnapshot = snapshot
            if forceRefresh {
                await refreshProviders()
            }
            if scope == .allMacs { refreshHosts() }
            return (snapshot, nil)

        case .linkedMac(let macID):
            await refreshRemoteProviders(for: macID, forceRefresh: forceRefresh)
            return (settingsSnapshot(for: macID), silence(of: macID))
        }
    }

    /// Whether the person who last wrote in chat `id` is at this Mac, so a question only this Mac can ask reaches them.
    func isPersonHere(for id: UUID) -> Bool { !askedElsewhere.contains(id) }

    /// Sets the permissions a linked device chose, without asking for anything here, where nobody may be.
    func takePermissions(_ permissions: AskPermissions) {
        isTakingPermissions = true
        defer { isTakingPermissions = false }
        self.permissions = permissions
    }

    /// Applies a provider settings patch to This Mac, a linked Mac, or fans out to All Macs.
    func applyProviderSettings(
        _ patch: RemoteProviderSettingsPatch,
        scope: ProviderSettingsScope
    ) async -> ProviderSettingsApplyOutcome {
        let affectsLocalDefaults = scope == .thisMac || scope == .allMacs
        var syncGeneration: Int?
        if affectsLocalDefaults {
            providerSettingsSyncGeneration += 1
            syncGeneration = providerSettingsSyncGeneration
        }
        let linkedMacs = deviceLink.pairedMacs.map { (id: $0.id, name: $0.name) }
        let outcome = await ProviderSettingsCoordinator.apply(
            patch,
            scope: scope,
            linkedMacs: linkedMacs,
            applyLocal: { patch in
                guard let local = self.local,
                    let snapshot = await local.applyProviderSettingsPatch(patch.withoutPermissions)
                else { return nil }
                self.permissions = patch.permissions(from: self.permissions)
                self.localSnapshot = snapshot
                return snapshot
            },
            applyRemote: { [weak self] macID, patch in
                guard let self else { throw OhmDeviceLinkBridge.Failure.unknownDevice }
                let snapshot: RemoteProviderSettingsSnapshot
                do {
                    snapshot = try await self.deviceLink.bridge.updateProviderSettings(on: macID, patch: patch)
                } catch  where OhmDeviceLinkBridge.wasRefused(error) {
                    throw ProviderSettingsCoordinator.Refused()
                }
                self.cacheRemoteProviders(from: snapshot, for: macID)
                return snapshot
            }
        )
        if affectsLocalDefaults, syncGeneration == providerSettingsSyncGeneration {
            await refreshProviders()
            if syncGeneration == providerSettingsSyncGeneration, let snapshot = outcome.primarySnapshot {
                syncDefaults(from: snapshot)
            }
        }
        return outcome
    }

    private func syncDefaults(from snapshot: RemoteProviderSettingsSnapshot) {
        if let chosenID = snapshot.defaultProviderID,
            let provider = providers.first(where: { $0.id == chosenID })
        {
            defaultProviderID = provider.id
            let status = snapshot.providers.first(where: { $0.id == chosenID })
            let model = provider.models.first(where: { $0.id == status?.defaultModelID }) ?? provider.defaultModel
            defaultModelID = model?.id
            defaultEffortID = status?.defaultEffortID ?? model?.defaultEffortID
        } else if let currentID = defaultProviderID,
            let provider = providers.first(where: { $0.id == currentID }),
            let status = snapshot.providers.first(where: { $0.id == currentID })
        {
            let model = provider.models.first(where: { $0.id == status.defaultModelID }) ?? provider.defaultModel
            defaultModelID = model?.id
            defaultEffortID = status.defaultEffortID ?? model?.defaultEffortID
        }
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
        guard let hostDeviceID else {
            return (defaultProviderID, defaultModelID, defaultEffortID)
        }
        if let mac = macModels[hostDeviceID] { return (mac.providerID, mac.modelID, mac.effortID) }
        let list = providers(for: hostDeviceID)
        let chosen = list.first(where: \.isReady) ?? list.first
        return (chosen?.id, chosen?.defaultModel?.id, chosen?.defaultModel?.defaultEffortID)
    }

    /// What a chat started in `folder` runs on: what the person chose for the folder, or else its Mac's last.
    func defaultSelection(for folder: AskFolder) -> (providerID: String?, modelID: String?, effortID: String?) {
        let settings = entry(of: folder).settings
        guard let id = settings.providerID, mayRun(id, on: folder.hostID) else {
            return defaultSelection(for: folder.hostID)
        }
        return (id, settings.modelID, settings.effortID)
    }

    /// What `thread` runs on: the agent chosen for it, which it goes back to if that is ever gone, or else its Mac's
    /// last.
    func selection(of thread: BrowserAskThread) -> (providerID: String?, modelID: String?, effortID: String?) {
        let defaults = defaultSelection(for: thread.hostDeviceID)
        guard let id = thread.providerID else {
            return (defaults.providerID, thread.modelID ?? defaults.modelID, thread.effortID ?? defaults.effortID)
        }
        guard mayRun(id, on: thread.hostDeviceID) else { return defaults }
        return (id, thread.modelID ?? defaults.modelID, thread.effortID ?? defaults.effortID)
    }

    /// Whether a Mac has agent `id`, or hasn't said yet which it has.
    private func mayRun(_ id: String, on hostDeviceID: UUID?) -> Bool {
        let isChecking = hostDeviceID.map { macModels[$0]?.snapshot?.isRefreshing == true } ?? false
        return isChecking || providers(for: hostDeviceID).isEmpty || provider(id, for: hostDeviceID) != nil
    }

    /// Loads the installed agents, models, and effort levels offered by paired Mac `hostID`, joining a refresh
    /// already running. What the Mac last offered stays on screen meanwhile, and after it doesn't answer.
    func refreshRemoteProviders(for hostID: UUID, forceRefresh: Bool = false) async {
        while let running = remoteRefreshes[hostID] {
            await running.task.value
            if running.isForced || !forceRefresh { return }
        }
        let task = Task { await loadRemoteProviders(for: hostID, forceRefresh: forceRefresh) }
        remoteRefreshes[hostID] = (task, forceRefresh)
        await task.value
    }

    /// Asks the Mac once, and again while it says it is still checking its agents, showing each as it is found.
    private func loadRemoteProviders(for hostID: UUID, forceRefresh: Bool) async {
        defer { remoteRefreshes[hostID] = nil }
        for attempt in 0..<Self.remoteProgressLimit {
            if attempt > 0 { try? await Task.sleep(for: Self.remoteProgressInterval) }
            guard
                let snapshot = try? await deviceLink.bridge.providerSettings(
                    on: hostID, forceRefresh: forceRefresh && attempt == 0)
            else {
                silentRemoteHosts.insert(hostID)
                return
            }
            silentRemoteHosts.remove(hostID)
            cacheRemoteProviders(from: snapshot, for: hostID)
            guard snapshot.isRefreshing == true else { return }
        }
    }

    /// Refreshes paired Mac `hostID` for a composer that shows its models, and until the caller is cancelled keeps
    /// trying, less and less often, while the Mac doesn't answer.
    func keepRemoteProvidersFresh(for hostID: UUID) async {
        for attempt in 0... {
            await refreshRemoteProviders(for: hostID)
            guard silentRemoteHosts.contains(hostID), deviceLink.pairedMacs.contains(where: { $0.id == hostID })
            else { return }
            let delay = Self.remoteRetryDelays[min(attempt, Self.remoteRetryDelays.count - 1)]
            do { try await Task.sleep(for: delay) } catch { return }
        }
    }

    /// Says that paired Mac `hostID` hasn't answered, or nil when it has or may still.
    func silence(of hostID: UUID) -> String? {
        guard silentRemoteHosts.contains(hostID), let host = hosts.first(where: { $0.id == hostID }) else { return nil }
        return host.isReachable
            ? String(localized: "\(host.name) isn’t responding.") : String(localized: "\(host.name) can’t be reached.")
    }

    /// What `hostDeviceID`, or this Mac, last said it offers and how it is set up.
    func settingsSnapshot(for hostDeviceID: UUID?) -> RemoteProviderSettingsSnapshot? {
        hostDeviceID.map { macModels[$0]?.snapshot } ?? localSnapshot?.with(permissions)
    }

    /// Asks each paired Mac what it offers, which also finds out whether it is online.
    func refreshHosts() {
        for mac in deviceLink.pairedMacs {
            Task { await refreshRemoteProviders(for: mac.id) }
        }
    }

    /// Sends a live `Run Ask & Tabs` access request to paired Mac `hostID`, which asks that Mac's owner to approve.
    func requestRemoteAskAccess(for hostID: UUID) async -> (approved: Bool, message: String?) {
        guard !requestingAccessHostIDs.contains(hostID) else {
            return (false, String(localized: "Already waiting for approval on the host Mac."))
        }
        requestingAccessHostIDs.insert(hostID)
        defer { requestingAccessHostIDs.remove(hostID) }
        do {
            let response = try await deviceLink.bridge.requestAskAccess(on: hostID)
            return (response.approved, response.message)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func cacheRemoteProviders(from answer: RemoteProviderSettingsSnapshot, for hostID: UUID) {
        var mac = macModels[hostID] ?? AskMacModels()
        let snapshot = answer.filled(from: mac.snapshot)
        mac.snapshot = snapshot
        let mapped = Self.browserProviders(from: snapshot)
        if !mapped.contains(where: { $0.id == mac.providerID }) {
            let chosen =
                snapshot.defaultProviderID.flatMap { id in mapped.first { $0.id == id } }
                ?? mapped.first(where: \.isReady)
                ?? mapped.first
            let status = chosen.flatMap { provider in snapshot.providers.first { $0.id == provider.id } }
            let model = chosen?.models.first { $0.id == status?.defaultModelID } ?? chosen?.defaultModel
            mac.providerID = chosen?.id
            mac.modelID = model?.id
            mac.effortID = status?.defaultEffortID ?? model?.defaultEffortID
        }
        macModels[hostID] = mac
        saveMacModels()
        // A Mac still checking its agents may yet find the one a thread uses.
        guard snapshot.isRefreshing != true else { return }

        for index in threads.indices where threads[index].hostDeviceID == hostID && !threads[index].isRunning {
            if !mapped.contains(where: { $0.id == threads[index].providerID }) {
                threads[index].providerID = mac.providerID
                threads[index].modelID = mac.modelID
                threads[index].effortID = mac.effortID
            }
        }
    }

    func saveMacModels() {
        let paired = Set(deviceLink.pairedMacs.map(\.id))
        macArchive.write(
            macModels.filter {
                paired.contains($0.key)
                    && ($0.value.snapshot != nil || $0.value.changes != nil || $0.value.spaceIDs != nil)
            })
    }

    static func browserProviders(from snapshot: RemoteProviderSettingsSnapshot) -> [BrowserAskProvider] {
        snapshot.providers.compactMap { status in
            guard status.isInstalled, status.isEnabled else { return nil }
            let models = status.models.map { model in
                let isDefault =
                    status.defaultModelID != nil
                    ? (model.id == status.defaultModelID)
                    : model.isDefault
                let effortID = (isDefault ? status.defaultEffortID : nil) ?? model.defaultEffortID
                return BrowserAskModel(
                    id: model.id,
                    title: model.title,
                    efforts: model.efforts.map { BrowserAskEffort(id: $0.id, title: $0.title) },
                    defaultEffortID: effortID,
                    isDefault: isDefault
                )
            }
            let title =
                status.displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? (status.displayNameOverride ?? status.title)
                : status.title
            return BrowserAskProvider(
                id: status.id,
                title: title,
                symbol: status.symbol,
                models: models,
                isReady: status.isReadyToRun,
                status: status.isReadyToRun ? nil : status.compactStatusLine
            )
        }
    }

    /// Whether this Mac's agent `providerID` can answer, or any of its agents
    /// when the person chose none.
    func readiness(of providerID: String? = nil) -> BrowserAskReadiness {
        guard !providers.isEmpty else {
            return isRefreshingProviders || !hasFoundProviders ? .checking : .noAgentsInstalled
        }
        if let provider = provider(providerID) { return provider.readiness }
        return providers.contains(where: \.isReady) ? .ready : .signInRequired
    }

    // MARK: - Actions - Readiness

    /// The Mac that runs `thread`, or the first Ask can use before a thread
    /// exists.
    func host(of thread: BrowserAskThread?) -> BrowserAskHost? {
        hosts.first { $0.id == thread?.hostDeviceID } ?? hosts.first
    }

    /// What keeps this Mac's agents from answering in `thread`, or nil when
    /// they can or a paired Mac answers instead.
    func blocker(in thread: BrowserAskThread?) -> BrowserAskReadiness? {
        guard host(of: thread)?.isLocal == true else { return nil }
        let readiness = readiness(of: thread?.providerID ?? defaultProviderID)
        return readiness.canSend ? nil : readiness
    }

    /// Why `thread` can't take a prompt now, or nil when it can. Send and
    /// Retry both wait on it.
    func sendBlocker(in thread: BrowserAskThread?) -> String? {
        if let id = thread?.id, case .underway(let mac) = moves[id] { return String(localized: "Moving to \(mac)…") }
        if let blocker = blocker(in: thread) { return blocker.guidance ?? blocker.title }
        if hasLockedAttachedPage(for: thread?.id) || thread.map(isVisible) == false {
            return String(localized: "Unlock the Space this chat uses to go on.")
        }
        guard let host = host(of: thread) else { return String(localized: "Pair a Mac to use Ask on this device.") }
        return host.isReachable ? nil : String(localized: "\(host.name) is offline.")
    }

    // MARK: - Actions - Threads

    func thread(_ id: UUID) -> BrowserAskThread? {
        threads.first { $0.id == id }
    }

    /// Starts a chat with what thread `id` holds up to its turn `turnID`, and
    /// shows it. The first one stays as it is, and its agent hears nothing.
    func branch(_ id: UUID, after turnID: UUID, quoting quote: ChatQuote? = nil) {
        guard let thread = thread(id), thread.hostDeviceID == nil,
            let end = thread.turns.firstIndex(where: { $0.id == turnID }), !thread.turns[end].state.isRunning
        else { return }
        var branch = BrowserAskThread(
            id: UUID(), title: thread.title, workspacePath: thread.workspacePath, providerID: thread.providerID,
            modelID: thread.modelID, effortID: thread.effortID, turns: thread.turns[...end].map { $0.copied() },
            spaceID: thread.spaceID)
        // What a prompt quotes is in the copy too.
        let copies = Dictionary(uniqueKeysWithValues: zip(thread.turns, branch.turns).map { ($0.id, $1.id) })
        func copied(_ quote: ChatQuote) -> ChatQuote {
            var quote = quote
            quote.turnID = copies[quote.turnID] ?? quote.turnID
            return quote
        }
        branch.turns = branch.turns.map {
            var turn = $0
            let quotes = turn.quotes.map(copied)
            if !quotes.isEmpty { turn.attachedPage?.quotes = quotes }
            return turn
        }
        if let quote { setQuotes([copied(quote)], for: branch.id) }
        branch.omitsPage = thread.omitsPage
        branch.takenOut = thread.takenOut
        threads.insert(branch, at: 0)
        show(branch.id)
        save()
    }

    /// Starts an empty chat in Space `spaceID`, on `hostDeviceID` or this Mac, working in `workspacePath` or, on
    /// this Mac, else the folder last used there.
    /// `select` makes it the one the Space shows, with what was already written for a new one there.
    @discardableResult
    func startThread(
        in spaceID: UUID?,
        on hostDeviceID: UUID? = nil,
        workspacePath: String? = nil,
        select: Bool = true,
        adoptsUnsavedComposer: Bool? = nil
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
            id: threadID, title: String(localized: "New Chat"),
            hostDeviceID: resolvedHostID,
            workspacePath: workspacePath,
            providerID: defaults.providerID, modelID: defaults.modelID,
            effortID: defaults.effortID, spaceID: spaceID, awaitsTitle: true)
        if shouldAdopt, let composer = composers.removeValue(forKey: spaceID) {
            thread.omitsPage = composer.omitsPage
            thread.takenOut = composer.takenOut
            composers[threadID] = composer
            saveDrafts()
        }
        threads.insert(thread, at: 0)
        if let resolvedHostID, macModels[resolvedHostID]?.snapshot == nil {
            Task { [weak self] in await self?.refreshRemoteProviders(for: resolvedHostID) }
        }
        if select, let spaceID { shown[spaceID] = .chat(threadID) }
        save()
        return thread
    }

    /// Schedules a debounced local pre-warm for `threadID` (or reserves a draft
    /// UUID when `threadID == nil`). Never runs for remote hosts, Private Spaces,
    /// or locked Spaces.
    func schedulePrewarm(
        threadID: UUID?,
        spaceID: UUID?,
        isPrivateSpace: Bool,
        isSpaceLocked: Bool
    ) {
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
            if let active = self.thread(resolvedThreadID), active.isRunning || active.hostDeviceID != nil {
                return
            }
            if let hook = self.isSpaceLocked, let effectiveSpaceID, hook(effectiveSpaceID) {
                if self.reservedDraft?.threadID == resolvedThreadID { self.reservedDraft = nil }
                return
            }
            await local.prewarm(
                threadID: resolvedThreadID,
                providerID: providerID,
                modelID: modelID,
                effortID: effortID,
                workspacePath: workspacePath,
                page: page,
                boundTabID: boundTabID,
                spaceID: effectiveSpaceID)
        }
    }

    func cancelScheduledPrewarm(clearDraftReservation: Bool = false) {
        prewarmTask?.cancel()
        prewarmTask = nil
        if clearDraftReservation { reservedDraft = nil }
    }

    // What is written for a chat is kept under its ID, and for a Space's new one under the Space's.

    func draft(for id: UUID?) -> String {
        composers[id]?.draft ?? ""
    }

    func setDraft(_ draft: String, for id: UUID?) {
        guard composers[id]?.draft ?? "" != draft else { return }
        composers[id, default: .init()].draft = draft
        saveDrafts()
    }

    /// What chat `id`'s agent offers, or before there is a chat, the one started ahead for it.
    func offer(for id: UUID?) -> AskOffer {
        let offers = offers
        return (id ?? reservedDraft?.threadID).flatMap { offers[$0] } ?? .init()
    }

    func dismissSuggestion(for id: UUID) { offers[id]?.suggestion = nil }

    func attachedPage(for id: UUID?) -> BrowserAskPageContext? {
        guard let page = composers[id]?.page, hasAuthorizedPage(page) else { return nil }
        return page
    }

    /// Returns whether `id` holds an attached page whose Space is currently locked or unauthorized,
    /// without exposing any metadata from the locked page.
    func hasLockedAttachedPage(for id: UUID?) -> Bool {
        guard let page = composers[id]?.page else { return false }
        return !hasAuthorizedPage(page)
    }

    /// Carries `page` into thread `id`'s next prompt, or stops carrying one.
    func setAttachedPage(_ page: BrowserAskPageContext?, for id: UUID?) {
        composers[id, default: .init()].page = page
        putBack(page, in: id)
    }

    func attachedTabs(for id: UUID?) -> [UUID] {
        composers[id]?.tabs ?? []
    }

    /// Sets the open tabs thread `id`'s next prompt carries beside its page.
    func setAttachedTabs(_ tabs: [UUID], for id: UUID?) {
        composers[id, default: .init()].tabs = tabs
        changeTakenOut(of: id) { $0.tabIDs.subtract(tabs) }
    }

    func quotes(for id: UUID?) -> [ChatQuote] { composers[id]?.quotes ?? [] }

    /// Sets what thread `id`'s next prompt quotes from the chat.
    func setQuotes(_ quotes: [ChatQuote], for id: UUID?) { composers[id, default: .init()].quotes = quotes }

    /// Whether the person took the page out of thread `id`, which then says nothing about it, its title and
    /// address included.
    func omitsPage(for id: UUID?) -> Bool {
        id.flatMap(thread)?.omitsPage ?? composers[id]?.omitsPage ?? false
    }

    /// Takes the page out of thread `id`, or puts it back: the tab `tabID` on this device, and at `address` for a
    /// paired Mac that runs the chat. Putting back no page in particular puts back every one.
    func setOmitsPage(_ omits: Bool, tabID: UUID? = nil, address: String? = nil, for id: UUID?) {
        if let id = id.flatMap(thread)?.id {
            update(id, touch: false) { $0.omitsPage = omits }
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

    /// The pages the person took out of thread `id`.
    func takenOut(of id: UUID?) -> BrowserAskTakenOut {
        id.flatMap(thread)?.takenOut ?? composers[id]?.takenOut ?? .init()
    }

    /// Lets thread `id` read `page` and the tabs with it again, now that the person attached them. A passage of a
    /// page brings its own words, not the page.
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
        if let id = id.flatMap(thread)?.id {
            update(id, touch: false) { $0.takenOut = takenOut }
        } else {
            composers[id, default: .init()].takenOut = takenOut
        }
    }

    /// The tab `thread` works in, unless the person took it out.
    private static func sharedTab(of thread: BrowserAskThread) -> UUID? {
        thread.omitsPage ? nil : thread.boundTabID.flatMap { thread.takenOut.tabIDs.contains($0) ? nil : $0 }
    }

    func attachments(for id: UUID?) -> [BrowserAskAttachment] {
        composers[id]?.files ?? []
    }

    /// Sets the files thread `id`'s next prompt carries.
    func setAttachments(_ attachments: [BrowserAskAttachment], for id: UUID?) {
        composers[id, default: .init()].files = attachments
    }

    /// Triage buckets for the Pinned / Active / Working / Settled flow.
    struct TriageBuckets: Sendable {
        var pinned: [BrowserAskThread] = []
        var active: [BrowserAskThread] = []
        var working: [BrowserAskThread] = []
        var settled: [BrowserAskThread] = []
        /// Other Spaces' chats that are running or need an answer.
        var elsewhere: [BrowserAskThread] = []

        /// The chats of each shelf in order, which change exactly when a row comes, goes or moves.
        var ids: [[UUID]] { [pinned, active, working, settled, elsewhere].map { $0.map(\.id) } }

        var isEmpty: Bool { ids.allSatisfy(\.isEmpty) }

        /// The chat to open once `id` is settled: the next one down the list, or from its top again.
        func next(after id: UUID) -> BrowserAskThread? {
            let open = pinned + active + working
            guard let index = open.firstIndex(where: { $0.id == id }) else { return open.first }
            return (open[(index + 1)...] + open[..<index]).first
        }
    }

    /// The chats of Space `spaceID` by shelf, or those of every Space that match `query`.
    func triageBuckets(in spaceID: UUID?, workingShelfEnabled: Bool, query: String = "") -> TriageBuckets {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hostNamesByID: [UUID?: String] =
            trimmed.isEmpty
            ? [:]
            : Dictionary(
                hosts.map { ($0.id, $0.name.lowercased()) },
                uniquingKeysWith: { first, _ in first }
            )
        let visible = visibleThreads.filter { thread in
            guard !trimmed.isEmpty else { return true }
            if thread.title.lowercased().contains(trimmed) { return true }
            if let context = thread.contextLabel?.lowercased(), context.contains(trimmed) { return true }
            if let host = hostNamesByID[thread.hostDeviceID], host.contains(trimmed) { return true }
            return thread.turns.contains { turn in
                turn.visualStates?.values.contains { $0.text?.localizedStandardContains(trimmed) == true } == true
                    || turn.prompt.localizedStandardContains(trimmed) || turn.reply.localizedStandardContains(trimmed)
            }
        }

        let own = Set(folderChoices(in: spaceID).map(\.id))
        let shownFolder = trimmed.isEmpty ? shownFolder.flatMap { own.contains($0) ? $0 : nil } : nil
        var buckets = TriageBuckets()
        for thread in visible {
            if trimmed.isEmpty, thread.isDelegatedChild { continue }
            if trimmed.isEmpty, self.spaceID(of: thread) != spaceID {
                // What calls the person, or is counted for them, is never out of reach.
                if thread.hasUnread || [.needsInput, .working].contains(thread.lifecycleState) {
                    buckets.elsewhere.append(thread)
                }
            } else if let shownFolder, folderKey(of: thread) != shownFolder {
                continue
            } else if thread.isSettled {
                buckets.settled.append(thread)
            } else if thread.isPinned {
                buckets.pinned.append(thread)
            } else if workingShelfEnabled && thread.isWorkingForShelf {
                buckets.working.append(thread)
            } else {
                buckets.active.append(thread)
            }
        }
        buckets.settled.sort { ($0.settledAt ?? $0.updatedAt) > ($1.settledAt ?? $1.updatedAt) }
        return buckets
    }

    /// Moves an idle thread into the calm Settled shelf, or drops a blank one, which has nothing to keep. Returns
    /// true if it did.
    @discardableResult
    func settleThread(_ id: UUID) -> Bool {
        guard let index = threads.firstIndex(where: { $0.id == id }), threads[index].canSettle else { return false }
        guard !isBlank(threads[index]) else {
            deleteThread(id)
            return true
        }
        settle(at: index, now: Date())
        save()
        return true
    }

    /// Settles all idle, unpinned threads currently surfacing as unread/done or failed.
    func settleAllDone(in spaceID: UUID? = nil) {
        var changed = false
        let now = Date()
        for index in threads.indices {
            let thread = threads[index]
            guard !thread.isArchived, !thread.isPinned, thread.canSettle else { continue }
            guard spaceID == nil || self.spaceID(of: thread) == spaceID else { continue }
            guard thread.lifecycleState == .unreadDone || thread.lifecycleState == .failed else { continue }
            settle(at: index, now: now)
            changed = true
        }
        if changed { save() }
    }

    /// Single-point settle mutation: marks settled, clears unread, and unpins consistently.
    private func settle(at index: Int, now: Date) {
        threads[index].settledAt = now
        let id = threads[index].id
        Task { [weak self] in
            // Undo shows for four seconds.
            try? await Task.sleep(for: .seconds(6))
            if let self, thread(id)?.settledAt == now { onThreadOver?(id) }
        }
        threads[index].hasUnread = false
        threads[index].isPinned = false
        shown = shown.filter { $0.value != .chat(id) }
        tellMac(of: id) { $0.isSettled = true }
    }

    /// Registers which thread an Ask surface (full tab or drawer) currently displays on screen,
    /// marking it read immediately so active viewers never see spurious unread badges.
    func setViewedThread(_ threadID: UUID?, forSurface surfaceID: UUID) {
        let left = viewedThreadBySurface.removeValue(forKey: surfaceID).flatMap(thread)
        if let threadID {
            viewedThreadBySurface[surfaceID] = threadID
            if isPersonHere { markRead(threadID) }
        }
        let shown = threadID.flatMap(thread)
        for mac in Set([left?.hostDeviceID, shown?.hostDeviceID].compactMap(\.self)) {
            let sessionID = shown?.hostDeviceID == mac ? shown?.remoteSessionID : nil
            Task { [remote] in await remote.view(sessionID, on: mac) }
        }
    }

    /// Notes the thread linked device `deviceID` has on screen, or that it has none.
    func setViewedThread(_ threadID: UUID?, onDevice deviceID: UUID) {
        viewedThreadByDevice[deviceID] = threadID
        if let threadID { markRead(threadID) }
    }

    /// Whether the person has thread `id` in front of them, here or on a linked device.
    func isViewedOnScreen(_ id: UUID) -> Bool {
        viewedThreadByDevice.values.contains(id) || isPersonHere && viewedThreadBySurface.values.contains(id)
    }

    /// Threads that should surface in the browser shell's compact status pill
    /// (`needsInput`, `working`, `failed`, or `unreadDone` — never settled or empty drafts).
    func shellStatusThreads(in spaceID: UUID? = nil) -> [BrowserAskThread] {
        threads
            .filter {
                $0.surfacesInShellStatus && isVisible($0) && (spaceID == nil || self.spaceID(of: $0) == spaceID)
            }
            .sorted { lhs, rhs in
                let lr = lhs.lifecycleState.shellStatusRank
                let rr = rhs.lifecycleState.shellStatusRank
                if lr != rr { return lr < rr }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    /// Brings a settled thread back into Active.
    func unsettleThread(_ id: UUID) {
        guard let thread = thread(id), thread.settledAt != nil else { return }
        update(id, touch: false) {
            $0.settledAt = nil
        }
        tellMac(of: id) { $0.isSettled = false }
    }

    /// Brings `chat` back as it was before it was settled.
    func undoSettle(of chat: BrowserAskThread) {
        update(chat.id, touch: false) {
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

    /// Marks an idle thread unread and returns it to Active so it surfaces for review.
    func markUnread(_ id: UUID) {
        guard let thread = thread(id), thread.hasCompletedRun else { return }
        update(id, touch: false) {
            $0.hasUnread = true
            $0.settledAt = nil
        }
        tellMac(of: id) { $0.isUnread = true }
    }

    func markRead(_ id: UUID) {
        guard let thread = thread(id), thread.hasUnread else { return }
        update(id, touch: false) {
            $0.hasUnread = false
        }
        tellMac(of: id) { $0.isUnread = false }
    }

    func renameThread(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        titleTasks.removeValue(forKey: id)?.cancel()
        update(id) {
            $0.title = title
            $0.awaitsTitle = false
        }
        tellMac(of: id) { $0.title = title }
    }

    func deleteThread(_ id: UUID) {
        let existing = thread(id)
        tellMac(of: id) { $0.isDeleted = true }
        let runningRemoteStop: (turnID: UUID, sessionID: UUID?, hostID: UUID)?
        if let existing {
            if let turn = existing.runningTurn {
                cancelStreamingTurn(turn.id, in: id, flush: false)
                runningRemoteStop = existing.hostDeviceID.map { (turn.id, existing.remoteSessionID, $0) }
            } else {
                runningRemoteStop = nil
            }
            for turn in existing.turns {
                for approval in turn.pendingApprovals {
                    answerDeliveries[approval.id] = nil
                }
            }
        } else {
            runningRemoteStop = nil
        }
        previewTabIDs[id] = nil
        onThreadOver?(id)
        let turns = thread(id)?.turns ?? []
        threads.removeAll { $0.id == id }
        forgetPictures(of: id)
        forgetWorks(of: turns)
        composers[id] = nil
        saveDrafts()
        offers[id] = nil
        clearedWorkspaces.remove(id)
        leaseGates.removeValue(forKey: id)
        titleTasks.removeValue(forKey: id)?.cancel()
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
        save()
    }

    /// Lets go of chat `id` when the person left it before putting anything in it. A chat another surface still
    /// shows stays.
    func discardIfBlank(_ id: UUID, leaving surfaceID: UUID) {
        guard let thread = thread(id), isBlank(thread),
            !viewedThreadBySurface.contains(where: { $0.key != surfaceID && $0.value == id })
        else { return }
        let space = shown.first { $0.value == .chat(id) }?.key
        deleteThread(id)
        showNew(in: space)
    }

    private func isBlank(_ thread: BrowserAskThread) -> Bool {
        thread.turns.isEmpty && !thread.isPinned && thread.remoteSessionID == nil
            && (thread.workspacePath == nil || thread.workspacePath == lastFolders[thread.spaceID])
            && draft(for: thread.id).allSatisfy(\.isWhitespace) && composers[thread.id]?.page == nil
            && attachedTabs(for: thread.id).isEmpty && attachments(for: thread.id).isEmpty
            && thread.queue.isEmpty
    }

    /// Points thread `id` at the project folder `path`, or at none. The next
    /// turn tells the host, which checks the folder before the agent works in
    /// it.
    func setWorkspace(_ path: String?, for id: UUID) {
        let path = path?.isEmpty == false ? path : nil
        if path == nil { clearedWorkspaces.insert(id) } else { clearedWorkspaces.remove(id) }
        update(id) {
            // A linked device sends back the folder it was told of, which chooses nothing.
            if $0.workspacePath != path { $0.isFolderAgents = false }
            $0.workspacePath = path
        }
    }

    /// Starts a task immediately from the unified Search/Ask bar or sidebar
    /// `New task`, bound to its originating Space and tab so switching tabs
    /// never drops the prompt.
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

    /// Moves thread `id` to `hostDeviceID`, or this Mac. Its session there
    /// starts afresh and any folder path from the previous Mac is cleared.
    func setHost(_ hostDeviceID: UUID?, for id: UUID) {
        guard thread(id)?.isRunning == false else { return }
        let changedHost = thread(id)?.hostDeviceID != hostDeviceID
        if changedHost { clearedWorkspaces.remove(id) }
        let defaults = defaultSelection(for: hostDeviceID)
        update(id) {
            if $0.hostDeviceID != nil, $0.hostDeviceID != hostDeviceID {
                $0 = $0.archived
            }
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
        let targetHostID = thread(id)?.hostDeviceID
        update(id) {
            $0.providerID = providerID
            $0.modelID = modelID
            $0.effortID = effortID
        }
        if let targetHostID {
            macModels[targetHostID, default: .init()].providerID = providerID
            macModels[targetHostID]?.modelID = modelID
            macModels[targetHostID]?.effortID = effortID
            saveMacModels()
        } else {
            defaultProviderID = providerID
            defaultModelID = modelID
            defaultEffortID = effortID
        }
    }

    // MARK: - Actions - Turns

    /// Sends `prompt` in thread `id`, about `page` when given. While a turn
    /// runs, the prompt redirects it: the running turn stops and the new one
    /// takes over. The page and files the thread carried go with this
    /// prompt only.
    func send(
        _ prompt: String, in id: UUID, page: BrowserAskPageContext? = nil, attachments: [BrowserAskAttachment] = [],
        turnID: UUID? = nil, clearsPendingAttachments: Bool = true, continues: Bool = false,
        supportsHandwriting: Bool = false
    ) {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.saysSomething(prompt, page), let thread = thread(id) else { return }
        askedElsewhere.remove(id)
        if clearsPendingAttachments {
            composers[id] = .init(draft: draft(for: id))
        }
        let replaced = thread.runningTurn
        if let replaced {
            if clearsPendingAttachments, draft(for: id).trimmingCharacters(in: .whitespacesAndNewlines) == prompt {
                composers[id] = nil
                saveDrafts()
            }
            cancelStreamingTurn(replaced.id, in: id, flush: true)
            endTurn(replaced.id, in: id, as: .redirected, steps: .interrupted)
        }
        dismissSuggestion(for: id)
        let priorTurns = thread.turns.filter { !$0.state.isRunning }
        let (turnProviderID, turnModelID, turnEffortID) = selection(of: thread)
        let turnModelTitle = initialModelTitle(
            providerID: turnProviderID, modelID: turnModelID, hostDeviceID: thread.hostDeviceID)
        let turn = BrowserAskTurn(
            id: turnID ?? UUID(), prompt: prompt, providerID: turnProviderID, modelID: turnModelID,
            modelTitle: turnModelTitle, host: .init(deviceID: thread.hostDeviceID), attachedPage: page,
            isSteered: replaced != nil, attachments: attachments)
        let clearsWorkspace = clearedWorkspaces.remove(id) != nil
        // A chat that goes on without a folder leaves the last one for new chats.
        if thread.hostDeviceID == nil, !thread.isFolderAgents,
            thread.workspacePath != nil || thread.turns.isEmpty || clearsWorkspace
        {
            lastFolders[thread.spaceID] = thread.workspacePath
        }
        // A folder taken off the list is back once a chat starts there.
        if thread.hostDeviceID == nil, thread.turns.isEmpty, let path = thread.workspacePath,
            case var settings = entry(of: AskFolder(path: path)).settings, settings.isRemoved == true
        {
            settings.isRemoved = nil
            keep(settings, for: path)
        }
        update(id) {
            if $0.turns.isEmpty, $0.awaitsTitle { $0.title = ChatTitle.local(for: prompt) }
            $0.turns.append(turn)
            // A new prompt brings the thread back and hands it the page again.
            $0.isArchived = false
            $0.settledAt = nil
            $0.hasUnread = false
            $0.leaseHeldByUser = false
        }
        beginLease(id)
        workingFreely.remove(id)
        if thread.hostDeviceID == nil, thread.workspacePath != nil, permissions(of: id).worksFreely {
            workingFreely.insert(id)
        }
        start(
            BrowserAskTurnRequest(
                threadID: id, turnID: turn.id,
                prompt: page?.modelPrompt(for: prompt, onThisMac: thread.hostDeviceID == nil) ?? prompt,
                steer: replaced != nil, providerID: turnProviderID,
                modelID: turnModelID, effortID: turnEffortID, workspacePath: thread.workspacePath,
                clearWorkspace: clearsWorkspace, hostDeviceID: thread.hostDeviceID,
                remoteSessionID: thread.remoteSessionID, page: page,
                boundTabID: Self.sharedTab(of: thread),
                spaceID: thread.spaceID, attachments: attachments, priorTurns: priorTurns,
                command: offer(for: id).commands.contains { $0.isRun(by: prompt) } ? prompt : nil,
                personWords: (priorTurns + [turn]).map(\.personWords).joined(separator: "\n"),
                // Going on with a task is still about what the person asked before.
                personRequest: ((continues ? priorTurns.suffix(1) : []) + [turn]).map(\.personWords)
                    .joined(separator: "\n"),
                takenOutPages: thread.takenOut.pages, supportsHandwriting: supportsHandwriting))
    }

    /// Whether there is anything to send: words, or a quote, which may say all there is to say.
    private static func saysSomething(_ prompt: String, _ page: BrowserAskPageContext?) -> Bool {
        !prompt.isEmpty || page?.quotes?.isEmpty == false
    }

    /// Runs `request`, waiting out short outages of this Mac's agents. A paired Mac waits out its own.
    func start(_ request: BrowserAskTurnRequest, tries: Int = 0) {
        let id = request.threadID
        let turnID = request.turnID
        let events = backend(for: request.hostDeviceID).run(request)
        let batcher = AskDeltaBatcher(interval: Self.deltaBatchInterval) { [weak self] text, reasoning, output in
            self?.applyBufferedDeltas(text: text, reasoning: reasoning, output: output, to: turnID, in: id)
        }
        activeDeltaBatchers[id] = batcher
        running[turnID] = Task { [weak self] in
            var delay: Duration?
            defer {
                batcher.cancel()
                if self?.activeDeltaBatchers[id] === batcher {
                    self?.activeDeltaBatchers.removeValue(forKey: id)
                }
            }
            for await event in events {
                guard !Task.isCancelled else { return }
                guard delay == nil else { continue }
                switch event {
                case .failed(let message)
                where request.hostDeviceID == nil && AskFailure(message).passesByItself:
                    batcher.flushNow()
                    delay = self?.reconnectDelays.dropFirst(tries).first
                    if delay == nil { self?.apply(event, to: turnID, in: id) }
                case .textDelta(let text):
                    batcher.appendText(text)
                case .reasoningDelta(let text):
                    batcher.appendReasoning(text)
                case .stepOutput(let step, let chunk):
                    batcher.appendOutput(chunk, of: step)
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
                self?.finish(turnID, in: id)
                return
            }
            self?.setTurn(turnID, in: id) {
                $0.isReconnecting = true
                Self.settleUnfinishedSteps(of: &$0, as: .interrupted)
            }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.reconnect(request, tries: tries + 1)
        }
    }

    /// Runs `request` again after an outage: from the start when its agent had done nothing yet, and otherwise from
    /// its finished steps, so nothing it did happens twice.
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
        start(request, tries: tries)
    }

    /// Sends failed or stopped turn `turnID` of thread `id` again, about the
    /// page it carried, once the thread can take a prompt.
    func retry(_ turnID: UUID, in id: UUID) {
        guard let thread = thread(id), sendBlocker(in: thread) == nil,
            let turn = thread.turns.last, turn.id == turnID,
            turn.state.failureMessage != nil || turn.state == .stopped
        else { return }
        // A failure held the queue back, which goes on after another try. Only Resume undoes a stop.
        if turn.state.failureMessage != nil { update(id, touch: false) { $0.isQueuePaused = false } }
        send(turn.prompt, in: id, page: resentPage(of: turn, in: thread), attachments: turn.attachments)
    }

    /// What an earlier prompt goes with when it is sent again: not the page, once the person took it out.
    private func resentPage(of turn: BrowserAskTurn, in thread: BrowserAskThread) -> BrowserAskPageContext? {
        guard thread.omitsPage, let page = turn.attachedPage, page.selection == nil else { return turn.attachedPage }
        var rest = BrowserAskPageContext(link: nil, title: "", sources: page.tabs)
        rest.quotes = page.quotes
        return page.tabs.isEmpty && turn.quotes.isEmpty ? nil : rest
    }

    /// Goes on with turn `turnID` of thread `id`, which was running when Ohm quit, once the thread can take a prompt.
    func continueTurn(_ turnID: UUID, in id: UUID) {
        guard let thread = thread(id), sendBlocker(in: thread) == nil,
            let turn = thread.turns.last, turn.id == turnID, turn.endedByQuit
        else { return }
        send(
            BrowserAskTurn.continuePrompt, in: id, page: resentPage(of: turn, in: thread),
            attachments: turn.attachments, clearsPendingAttachments: false, continues: true)
    }

    /// Returns queued follow-ups waiting for thread `threadID`'s active turn to finish.
    func queuedFollowUps(in threadID: UUID) -> [QueuedAskFollowUp] {
        thread(threadID)?.queue ?? []
    }

    /// Returns queued follow-ups waiting for thread `threadID` whose thread and
    /// attached page/sources are authorized under the installed Space-lock hooks.
    /// Fails closed when any referenced Space is locked or unresolved.
    func visibleQueuedFollowUps(in threadID: UUID) -> [QueuedAskFollowUp] {
        guard let thread = thread(threadID) else { return [] }
        return thread.queue.filter { mayRead($0.page, in: thread) }
    }

    /// Unified prompt submission used by both macOS and iOS composers.
    /// Queues follow-ups when a turn is already running unless `steer` is true.
    /// Returns `false` without mutating bindings, sending, or queueing when
    /// the prompt is empty or Space authorization fails closed.
    @discardableResult
    func submit(
        prompt: String,
        steer: Bool = false,
        in threadID: UUID,
        page: BrowserAskPageContext? = nil,
        attachments: [BrowserAskAttachment] = [],
        boundTabID: UUID? = nil,
        supportsHandwriting: Bool = false
    ) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.saysSomething(trimmed, page),
            let existing = thread(threadID),
            canSubmit(in: existing, page: page, boundTabID: boundTabID)
        else { return false }
        // One whose Space is gone goes on in the one it is shown in.
        if let home = spaceID(of: existing), home != existing.spaceID { place(threadID, in: home) }
        if let boundTabID { bindThread(threadID, toTab: boundTabID) }
        putBack(page, in: threadID)
        if existing.isRunning && !steer {
            return enqueue(trimmed, in: threadID, page: page, attachments: attachments)
        }
        send(trimmed, in: threadID, page: page, attachments: attachments, supportsHandwriting: supportsHandwriting)
        return true
    }

    /// Whether a prompt may go to `thread` with `page`, about tab `boundTabID`. Not when any Space is locked, or the
    /// page's is unknown.
    func canSubmit(
        in thread: BrowserAskThread, page: BrowserAskPageContext? = nil, boundTabID: UUID? = nil
    ) -> Bool {
        mayRead(page ?? composers[thread.id]?.page, in: thread)
            && areUnlocked([boundTabID.flatMap { spaceIDForTab?($0) }])
    }

    private func mayRead(_ page: BrowserAskPageContext?, in thread: BrowserAskThread) -> Bool {
        isVisible(thread) && page.map(hasAuthorizedPage) != false
    }

    /// Queues `prompt` while `threadID` is running, or sends it immediately when idle.
    @discardableResult
    func enqueue(
        _ prompt: String,
        in threadID: UUID,
        page: BrowserAskPageContext? = nil,
        attachments: [BrowserAskAttachment] = []
    ) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.saysSomething(trimmed, page), let thread = thread(threadID) else { return false }
        if let waiting = thread.runningTurn?.pendingApprovals, !waiting.isEmpty {
            // Writing something else instead of answering says no, and what to do instead.
            for approval in waiting { answer(approval.id, allowed: false) }
            send(trimmed, in: threadID, page: page, attachments: attachments)
            return true
        }
        if thread.isRunning {
            composers[threadID] = .init(draft: draft(for: threadID))
            changeQueue(of: threadID) {
                $0.append(QueuedAskFollowUp(prompt: trimmed, page: page, attachments: attachments))
            }
            return true
        }
        send(trimmed, in: threadID, page: page, attachments: attachments)
        return true
    }

    /// Edit in place so the page, attachments and queue position stay with this message.
    @discardableResult
    func editQueuedFollowUp(_ itemID: UUID, in threadID: UUID, prompt: String) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let thread = thread(threadID),
            let index = thread.queue.firstIndex(where: { $0.id == itemID }),
            Self.saysSomething(text, thread.queue[index].page),
            canSubmit(in: thread, page: thread.queue[index].page)
        else { return false }
        changeQueue(of: threadID) { $0[index].prompt = text }
        return true
    }

    /// Sends one queued message now, redirecting the turn that runs. Rechecks access before removing
    /// anything, leaving the composer draft and all other queued messages intact.
    @discardableResult
    func sendQueuedFollowUp(_ itemID: UUID, in threadID: UUID) -> Bool {
        guard let thread = thread(threadID),
            let item = queuedFollowUps(in: threadID).first(where: { $0.id == itemID }),
            canAutoDispatchQueued(item, in: thread), canSubmit(in: thread, page: item.page)
        else { return false }
        removeQueuedFollowUp(item.id, in: threadID)
        send(
            item.prompt, in: threadID, page: item.page, attachments: item.attachments,
            clearsPendingAttachments: false)
        return true
    }

    /// Removes a queued follow-up item before it runs.
    func removeQueuedFollowUp(_ itemID: UUID, in threadID: UUID) {
        changeQueue(of: threadID) { $0.removeAll { $0.id == itemID } }
    }

    /// Puts a queued message in the place of another, which makes room for it.
    func moveQueuedFollowUp(_ itemID: UUID, to targetID: UUID, in threadID: UUID) {
        let queue = queuedFollowUps(in: threadID)
        guard itemID != targetID, let from = queue.firstIndex(where: { $0.id == itemID }),
            let to = queue.firstIndex(where: { $0.id == targetID })
        else { return }
        changeQueue(of: threadID) { $0.insert($0.remove(at: from), at: to) }
    }

    /// Lets a paused queue go on, starting with its first message unless a turn still runs.
    func resumeQueue(in threadID: UUID) {
        guard thread(threadID)?.isQueuePaused == true else { return }
        update(threadID, touch: false) { $0.isQueuePaused = false }
        runNextQueued(in: threadID)
    }

    /// Returns whether a queued follow-up may auto-dispatch when the active turn completes.
    func canAutoDispatchQueued(_ queued: QueuedAskFollowUp, in thread: BrowserAskThread) -> Bool {
        sendBlocker(in: thread) == nil && mayRead(queued.page, in: thread)
    }

    private func hasAuthorizedPage(_ page: BrowserAskPageContext) -> Bool {
        let spaceIDs = page.spaceIDs(spaceIDForTab: spaceIDForTab ?? { _ in nil })
        return !spaceIDs.contains(nil) && areUnlocked(spaceIDs)
    }

    /// Sends the queue's first message once nothing runs, or pauses the queue when that message can't go now.
    @discardableResult
    private func runNextQueued(in id: UUID) -> Bool {
        guard let thread = thread(id), !thread.isRunning, !thread.isQueuePaused, let next = thread.queue.first else {
            return false
        }
        guard canAutoDispatchQueued(next, in: thread) else {
            pauseQueue(in: id)
            return false
        }
        changeQueue(of: id) { $0.removeFirst() }
        send(next.prompt, in: id, page: next.page, attachments: next.attachments, clearsPendingAttachments: false)
        return true
    }

    private func pauseQueue(in id: UUID) {
        guard let thread = thread(id), !thread.queue.isEmpty, !thread.isQueuePaused else { return }
        update(id, touch: false) { $0.isQueuePaused = true }
    }

    private func changeQueue(of id: UUID, _ change: (inout [QueuedAskFollowUp]) -> Void) {
        update(id, touch: false) {
            change(&$0.queue)
            if $0.queue.isEmpty { $0.isQueuePaused = false }
        }
    }

    /// Stops thread `id`'s running turn, or turn `turnID` when given and
    /// still running. A stop that arrives after a redirect never reaches the
    /// turn that replaced it.
    func stop(_ id: UUID, turn turnID: UUID? = nil) {
        guard let thread = thread(id), let turn = thread.runningTurn, turnID == nil || turn.id == turnID else {
            return
        }
        pauseQueue(in: id)
        cancelStreamingTurn(turn.id, in: id, flush: true)
        endTurn(turn.id, in: id, as: .stopped, steps: .interrupted)
        save()
        let backend = backend(for: thread.hostDeviceID)
        Task {
            await backend.stop(
                threadID: id, turnID: turn.id, remoteSessionID: thread.remoteSessionID,
                hostDeviceID: thread.hostDeviceID)
        }
    }

    /// Allows the approval `approvalID` and every later one like it on its
    /// site, which the person now trusts, or in its app. The Mac that asked
    /// keeps the answer, and takes one only where it offered to.
    func allowAlways(_ approvalID: UUID) {
        guard let context = approvalContext(for: approvalID), context.approval.alwaysTitle != nil else { return }
        if context.thread.hostDeviceID == nil {
            if context.approval.app == nil {
                trust.trust(context.approval.site)
            } else {
                keepAppAnswer(approvalID, always: true)
            }
        }
        answer(approvalID, allowed: true, always: true)
    }

    /// Declines the app the approval `approvalID` asks for, now and in every
    /// later chat.
    func neverAllow(_ approvalID: UUID) {
        keepAppAnswer(approvalID, always: false)
        answer(approvalID, allowed: false)
    }

    private func keepAppAnswer(_ approvalID: UUID, always: Bool) {
        guard let context = approvalContext(for: approvalID) else { return }
        backend(for: context.thread.hostDeviceID).keepAnswer(approvalID: approvalID, always: always)
    }

    /// Allows or denies the approval `approvalID` a turn waits on. An allow
    /// spends one grant of the thread's lease, so a page the person took
    /// over denies it. Browser action decisions and workspace skips record a
    /// factual receipt correlated by `approvalID`; workspace allows wait for
    /// the host's confirmed `.workspaceBound` event so no false or duplicate
    /// receipt is recorded before the host validates and binds the folder.
    func answer(_ approvalID: UUID, allowed: Bool, always: Bool = false, chosenWorkspacePath: String? = nil) {
        guard answerDeliveries[approvalID] != .sending, let context = approvalContext(for: approvalID) else { return }
        let threadID = context.thread.id
        let hostDeviceID = context.thread.hostDeviceID
        let isWorkspaceApproval = context.approval.kind != .action
        let backend = backend(for: hostDeviceID)
        var allowed = allowed
        if allowed, !isWorkspaceApproval {
            leaseGates[threadID]?.issueGrant()
            allowed = leaseGates[threadID]?.executeIrreversibleWrite() == true
        }
        let deliver = { [allowed] in
            if isWorkspaceApproval {
                return await backend.answerWorkspace(
                    approvalID: approvalID, allowed: allowed, chosenWorkspacePath: chosenWorkspacePath,
                    hostDeviceID: hostDeviceID)
            }
            return await backend.answer(
                approvalID: approvalID, allowed: allowed, always: always, hostDeviceID: hostDeviceID)
        }
        let receipt = makeApprovalReceipt(
            id: approvalID, approval: context.approval, allowed: allowed, isWorkspaceApproval: isWorkspaceApproval)

        if hostDeviceID == nil {
            // Local hosts settle optimistically.
            commitApprovalRemoval(approvalID, turnID: context.turn.id, threadID: threadID, receipt: receipt)
            Task { _ = await deliver() }
            return
        }

        // Remote hosts keep the pending approval visible, to answer again when the answer couldn't be delivered,
        // without failing the running turn.
        answerDeliveries[approvalID] = .sending
        Task {
            if await deliver() {
                commitApprovalRemoval(approvalID, turnID: context.turn.id, threadID: threadID, receipt: receipt)
            } else {
                answerDeliveries[approvalID] = .failed
            }
        }
    }

    private func approvalContext(for approvalID: UUID) -> (
        thread: BrowserAskThread, turn: BrowserAskTurn, approval: BrowserAskApproval
    )? {
        guard
            let thread = threads.first(where: {
                $0.turns.last?.pendingApprovals.contains { $0.id == approvalID } == true
            }),
            let turn = thread.turns.last,
            let approval = turn.pendingApprovals.first(where: { $0.id == approvalID })
        else { return nil }
        return (thread, turn, approval)
    }

    private func makeApprovalReceipt(
        id approvalID: UUID,
        approval: BrowserAskApproval,
        allowed: Bool,
        isWorkspaceApproval: Bool
    ) -> BrowserAskActionReceipt? {
        if isWorkspaceApproval {
            if allowed {
                // Wait for the host's confirmed `.workspaceBound` event to emit
                // the authoritative receipt with the canonicalized folder path.
                return nil
            }
            return BrowserAskActionReceipt(
                id: approvalID,
                outcome: .skipped,
                summary: String(localized: "Skipped folder access"),
                detail: approval.candidatePath.map { ApprovalTextSanitizer.sanitize(Self.abbreviateHome($0)) }
            )
        }
        let summary =
            allowed
            ? String(localized: "Allowed: \(approval.summary)")
            : String(localized: "Skipped: \(approval.summary)")
        return BrowserAskActionReceipt(
            id: approvalID,
            outcome: allowed ? .allowed : .skipped,
            summary: summary,
            detail: approval.site.isEmpty ? nil : approval.site
        )
    }

    private func commitApprovalRemoval(
        _ approvalID: UUID,
        turnID: UUID,
        threadID: UUID,
        receipt: BrowserAskActionReceipt?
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

    /// Stops every turn and lets each backend go, as the app quits.
    func shutdown() async {
        cancelScheduledPrewarm(clearDraftReservation: true)
        for task in titleTasks.values { task.cancel() }
        titleTasks.removeAll()
        for thread in threads {
            guard let turn = thread.runningTurn else { continue }
            setTurn(turn.id, in: thread.id) { $0.endedByQuit = true }
            stop(thread.id)
        }
        await local?.shutdown()
        await remote.shutdown()
        archive.flush()
        saveDrafts()
        draftsArchive.flush()
    }

    // MARK: - Actions - Memory

    /// Finished turns of Space `spaceID`'s chats whose prompt or reply holds
    /// words of `query`, those holding the most first, then the newest.
    func finishedTurns(in spaceID: UUID, matching query: String, limit: Int) -> [BrowserAskTurn] {
        let words = Set(query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        guard !words.isEmpty, limit > 0 else { return [] }
        let scored = chats(in: spaceID).flatMap(\.turns).compactMap { turn -> (turn: BrowserAskTurn, score: Int)? in
            guard turn.state == .done else { return nil }
            let text = (turn.prompt + " " + turn.reply).lowercased()
            let score = words.count { text.contains($0) }
            return score > 0 ? (turn, score) : nil
        }
        return scored.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.turn.startedAt > $1.turn.startedAt
        }.prefix(limit).map(\.turn)
    }

    /// Hides note `blockID`'s text, title, and vault path on every turn that
    /// used it, as forgetting the note asks; the receipt keeps that it was used.
    func concealMemory(_ blockID: String) {
        var changed = false
        for thread in threads.indices {
            for turn in threads[thread].turns.indices {
                for receipt in threads[thread].turns[turn].memoryReceipts.indices
                where threads[thread].turns[turn].memoryReceipts[receipt].id == blockID {
                    concealed[threads[thread].turns[turn].id, default: [:]][receipt] =
                        threads[thread].turns[turn].memoryReceipts[receipt]
                    threads[thread].turns[turn].memoryReceipts[receipt].concealContent(remotePlaceholder: false)
                    changed = true
                }
            }
        }
        if changed { save() }
    }

    /// Shows the text of note `blockID` again in the turns that used it, once the person took forgetting it back.
    func revealMemory(_ blockID: String) {
        for thread in threads.indices {
            for turn in threads[thread].turns.indices {
                for (index, receipt) in concealed[threads[thread].turns[turn].id] ?? [:] where receipt.id == blockID {
                    threads[thread].turns[turn].memoryReceipts[index] = receipt
                }
            }
        }
        concealed = concealed.mapValues { $0.filter { $0.value.id != blockID } }
        save()
    }

    /// Brings paired-Mac thread `id`'s memory receipts up to date with that
    /// Mac, where forgetting a note clears its text, as the thread opens.
    /// If the Mac can't be reached, clears any cached remote excerpts so a
    /// note forgotten on the Mac never stays visible stale in memory.
    func refreshMemoryReceipts(in id: UUID) async {
        guard let thread = thread(id), let host = thread.hostDeviceID,
            thread.turns.contains(where: { !$0.memoryReceipts.isEmpty })
        else { return }
        let session = thread.remoteSessionID
        let latest: [UUID: [BrowserAskMemoryReceipt]]?
        if let session {
            latest = await backend(for: host).memoryReceipts(sessionID: session, hostDeviceID: host)
        } else {
            latest = nil
        }
        guard let index = threads.firstIndex(where: { $0.id == id }),
            threads[index].hostDeviceID == host,
            threads[index].remoteSessionID == session
        else { return }
        guard let latest else {
            for turn in threads[index].turns.indices where !threads[index].turns[turn].state.isRunning {
                for receipt in threads[index].turns[turn].memoryReceipts.indices {
                    threads[index].turns[turn].memoryReceipts[receipt].concealContent(remotePlaceholder: true)
                }
            }
            return
        }
        for turn in threads[index].turns.indices where !threads[index].turns[turn].state.isRunning {
            guard let message = threads[index].turns[turn].remoteMessageID, let receipts = latest[message] else {
                threads[index].turns[turn].memoryReceipts = []
                continue
            }
            threads[index].turns[turn].memoryReceipts = receipts
        }
    }

    // MARK: - Actions - Meniscus

    /// The person takes the page back from thread `id`'s hand: its running
    /// turn stops and nothing it asked to do stays allowed, as
    /// `OhmHandLeaseGate.userTakeOver()` proves, and the backend revokes
    /// the hand's grants before its next browser action.
    func takeOver(_ id: UUID) {
        guard let thread = thread(id) else { return }
        leaseGates[id]?.userTakeOver()
        let backend = backend(for: thread.hostDeviceID)
        Task {
            await backend.revokeLease(
                threadID: id, tabID: thread.boundTabID,
                remoteSessionID: thread.remoteSessionID, hostDeviceID: thread.hostDeviceID)
        }
        stop(id)
        update(id) { $0.leaseHeldByUser = true }
        if thread.hostDeviceID != nil {
            openRemoteTakeover(forChat: thread, isManualTakeover: true)
        }
    }

    /// Opens interactive Live Page for a waiting remote approval without stopping the turn.
    func openRemoteTakeover(for approval: BrowserAskApproval, in thread: BrowserAskThread) {
        guard let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID else { return }
        activeTakeover = AskTakeoverRequest(
            hostDeviceID: hostID,
            hostName: hostName(for: hostID),
            chatID: thread.id,
            remoteSessionID: sessionID,
            target: .approval(approvalID: approval.id),
            title: approval.summary,
            siteHost: approval.site,
            isManualTakeover: false
        )
    }

    /// Opens interactive Live Page for a specific remote agent tab or app card.
    func openRemoteTakeover(for surface: AskRemoteSurface, in thread: BrowserAskThread) {
        guard let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID else { return }
        activeTakeover = AskTakeoverRequest(
            hostDeviceID: hostID,
            hostName: hostName(for: hostID),
            chatID: thread.id,
            remoteSessionID: sessionID,
            target: .surface(surfaceID: surface.id),
            title: surface.title,
            siteHost: surface.siteHost ?? surface.title,
            isManualTakeover: thread.leaseHeldByUser
        )
    }

    /// Opens interactive Live Page for a remote chat's active target (e.g., manual Take Over).
    func openRemoteTakeover(forChat thread: BrowserAskThread, isManualTakeover: Bool) {
        guard let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID else { return }
        activeTakeover = AskTakeoverRequest(
            hostDeviceID: hostID,
            hostName: hostName(for: hostID),
            chatID: thread.id,
            remoteSessionID: sessionID,
            target: .chat,
            title: thread.title,
            siteHost: thread.title,
            isManualTakeover: isManualTakeover
        )
    }

    func dismissRemoteTakeover() {
        activeTakeover = nil
    }

    func hostName(for hostDeviceID: UUID?) -> String {
        guard let hostDeviceID else { return String(localized: "This Mac") }
        return deviceLink.pairedMacs.first { $0.id == hostDeviceID }?.name ?? String(localized: "Mac")
    }

    /// The person hands the page back to thread `id`'s hand, which goes on with the task it was stopped in, from the
    /// page as they left it.
    func handBack(_ id: UUID) {
        guard let thread = thread(id) else { return }
        beginLease(id)
        update(id) { $0.leaseHeldByUser = false }
        let backend = backend(for: thread.hostDeviceID)
        let wasStopped = thread.turns.last?.state == .stopped
        Task { [weak self] in
            await backend.restoreLease(
                threadID: id, tabID: thread.boundTabID,
                remoteSessionID: thread.remoteSessionID, hostDeviceID: thread.hostDeviceID)
            guard wasStopped, let self, let current = self.thread(id), !current.isRunning, !current.leaseHeldByUser
            else {
                return
            }
            send(
                String(localized: "I’m done with the page. Go on with the task from how it is now."), in: id,
                clearsPendingAttachments: false, continues: true)
        }
    }

    /// Applies a remote peer's Take Over lease revocation on this host Mac.
    func revokeLeaseFromRemote(_ id: UUID) async -> Bool {
        guard let thread = thread(id), thread.hostDeviceID == nil else { return false }
        leaseGates[id]?.userTakeOver()
        await backend(for: nil).revokeLease(threadID: id, tabID: thread.boundTabID)
        stop(id)
        update(id) { $0.leaseHeldByUser = true }
        return true
    }

    /// Applies a remote peer's Hand Back lease restoration on this host Mac.
    func restoreLeaseFromRemote(_ id: UUID) async -> Bool {
        guard let thread = thread(id), thread.hostDeviceID == nil else { return false }
        beginLease(id)
        update(id) { $0.leaseHeldByUser = false }
        await backend(for: nil).restoreLease(threadID: id, tabID: thread.boundTabID)
        return true
    }

    /// Appends a secret-free receipt to the latest turn of `threadID` after a remote Live Page handoff.
    func recordTakeoverReceipt(in threadID: UUID, summary: String, detail: String? = nil) {
        guard let turnID = thread(threadID)?.turns.last?.id else { return }
        let receipt = BrowserAskActionReceipt(
            outcome: .allowed,
            summary: ApprovalTextSanitizer.sanitize(summary),
            detail: detail.map(ApprovalTextSanitizer.sanitize)
        )
        setTurn(turnID, in: threadID) { $0.actionReceipts.append(receipt) }
        save()
    }

    func togglePin(_ id: UUID) {
        update(id, touch: false) {
            $0.isPinned.toggle()
            if $0.isPinned { $0.settledAt = nil }
        }
        let isPinned = thread(id)?.isPinned
        tellMac(of: id) { $0.isPinned = isPinned }
    }

    /// Has chat `id` work in tab `tabID`, or in none.
    func bindThread(_ id: UUID, toTab tabID: UUID?) {
        update(id, touch: false) { $0.boundTabID = tabID }
    }

    /// Makes Space `spaceID` the one chat `id` lives in. It leaves behind a tab of another.
    func place(_ id: UUID, in spaceID: UUID) {
        guard let chat = thread(id), chat.spaceID != spaceID else { return }
        shown = shown.filter { $0.value != .chat(id) }
        update(id, touch: false) {
            if let tabID = $0.boundTabID, spaceIDForTab?(tabID) != spaceID { $0.boundTabID = nil }
            $0.spaceID = spaceID
        }
    }

    /// The folder a chat started now in Space `spaceID` works in.
    func startingFolder(in spaceID: UUID?) -> String? { runsLocally ? lastFolders[spaceID] : nil }

    // MARK: - Actions - Hosting

    /// Runs `prompt` from a paired device in this Mac's thread `sessionID`,
    /// starting it when new. Nil when this Mac doesn't run Ask or the folder
    /// the device named isn't one.
    func hostTurn(
        sessionID: UUID?, prompt: String, steer: Bool, workspacePath: String?, clearWorkspace: Bool,
        page: BrowserAskPageContext?, turnID: UUID? = nil,
        providerID: String? = nil, modelID: String? = nil, effortID: String? = nil,
        spaceID: UUID? = nil, takenOutTabs: Set<UUID> = [], putBackTabs: Set<UUID> = [],
        attachments: [BrowserAskAttachment] = [], supportsHandwriting: Bool = false
    ) -> BrowserAskThread? {
        guard runsLocally, sessionID.flatMap({ moves[$0] }) == nil else { return nil }
        // A chat's own folder may have gone since: its agent is told, and the chat goes on.
        if let workspacePath, workspacePath != sessionID.flatMap(thread)?.workspacePath, !Self.isFolder(workspacePath) {
            return nil
        }
        let id: UUID
        if let sessionID, let existing = thread(sessionID) {
            if let turnID, existing.turns.contains(where: { $0.id == turnID }) {
                return existing
            }
            id = sessionID
            if providerID != nil || modelID != nil || effortID != nil {
                update(id) {
                    if let providerID { $0.providerID = providerID }
                    if let modelID { $0.modelID = modelID }
                    if let effortID { $0.effortID = effortID }
                }
            }
        } else {
            var thread = BrowserAskThread(
                id: sessionID ?? UUID(), title: ChatTitle.local(for: prompt),
                providerID: providerID ?? defaultProviderID,
                modelID: modelID ?? defaultModelID,
                effortID: effortID ?? defaultEffortID)
            thread.workspacePath = workspacePath ?? startingFolder(in: spaceID)
            threads.insert(thread, at: 0)
            id = thread.id
        }
        if let spaceID, thread(id)?.spaceID == nil { place(id, in: spaceID) }
        if clearWorkspace {
            setWorkspace(nil, for: id)
        } else if let workspacePath {
            setWorkspace(workspacePath, for: id)
        }
        changeTakenOut(of: id) { $0.tabIDs = $0.tabIDs.subtracting(putBackTabs).union(takenOutTabs) }
        if !steer, let turn = thread(id)?.runningTurn { stop(id, turn: turn.id) }
        send(
            prompt, in: id, page: page, attachments: attachments, turnID: turnID,
            supportsHandwriting: supportsHandwriting)
        askedElsewhere.insert(id)
        return thread(id)
    }

    /// Gives this Mac's own copy of a paired device's chat the title that device asked for, unless the person
    /// already renamed it here.
    func adoptTitle(_ title: String, for id: UUID) {
        guard let thread = thread(id), thread.hostDeviceID == nil, let first = thread.turns.first,
            thread.title == ChatTitle.local(for: first.prompt)
        else { return }
        update(id, touch: false) { $0.title = title }
    }

    // MARK: - Actions - Titles

    /// Has a small model name thread `id` once, from its first finished exchange. The local title stays until then,
    /// and for good when the model fails, the person types a title, or a Space the thread touches is locked.
    private func writeTitle(for id: UUID, after turnID: UUID) {
        guard let index = threads.firstIndex(where: { $0.id == id }), threads[index].awaitsTitle,
            let turn = threads[index].turns.first(where: { $0.id == turnID })
        else { return }
        threads[index].awaitsTitle = false
        let thread = threads[index]
        guard settingsSnapshot(for: thread.hostDeviceID)?.titleChoice != .off,
            isVisible(thread)
        else { return }
        let request = ChatTitleRequest(
            sessionID: thread.remoteSessionID, prompt: turn.displayPrompt, reply: turn.plainReply,
            providerID: turn.providerID)
        let backend = backend(for: thread.hostDeviceID)
        titleTasks[id] = Task { [weak self] in
            let answer = await backend.title(for: request, hostDeviceID: thread.hostDeviceID)
            guard let self, self.titleTasks.removeValue(forKey: id) != nil,
                let title = answer.flatMap(ChatTitle.cleaned),
                let current = self.thread(id), self.isVisible(current)
            else { return }
            self.update(id, touch: false) { $0.title = title }
        }
    }

    // MARK: - Actions - Events

    private func applyBufferedDeltas(
        text: String, reasoning: String, output: [String: String], to turnID: UUID, in id: UUID
    ) {
        guard thread(id)?.turns.first(where: { $0.id == turnID })?.state.isRunning == true else { return }
        setTurn(turnID, in: id) { turn in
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
        guard thread(id)?.turns.first(where: { $0.id == turnID })?.state.isRunning == true else { return }
        switch event {
        case .textDelta(let text):
            setTurn(turnID, in: id) { $0.reply += text }
        case .reply(let text, let messageID):
            setTurn(turnID, in: id) {
                $0.reply = text
                $0.remoteMessageID = messageID ?? $0.remoteMessageID
            }
        case .reasoningDelta(let text):
            setTurn(turnID, in: id) { $0.reasoning += text }
        case .modelResolved(let title):
            setTurn(turnID, in: id) { $0.modelTitle = title }
        case .stepStarted(let callID, let toolName):
            setTurn(turnID, in: id) { turn in
                if let index = turn.steps.firstIndex(where: { $0.id == callID }) {
                    turn.steps[index].toolName = toolName
                    return
                }
                let narration = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if !narration.isEmpty {
                    let hasRecordedOffset = turn.steps.contains { ($0.reasoningOffset ?? 0) > 0 }
                    if turn.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if hasRecordedOffset {
                            turn.reasoning += narration
                        } else {
                            turn.reasoning = narration
                        }
                    } else {
                        let separator =
                            turn.reasoning.hasSuffix("\n\n") ? "" : (turn.reasoning.hasSuffix("\n") ? "\n" : "\n\n")
                        turn.reasoning += separator + narration
                    }
                    turn.reply = ""
                }
                let offset = turn.reasoning.count
                turn.steps.append(
                    BrowserAskStep(
                        id: callID, toolName: toolName, reasoningOffset: offset,
                        narrationStart: narration.isEmpty ? nil : offset - narration.count, startedAt: .now)
                )
            }
        case .stepDetail(let callID, let detail, let kind, let intent):
            setTurn(turnID, in: id) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                if let detail, !detail.isEmpty,
                    turn.steps[index].work?.command == nil || (kind ?? turn.steps[index].kind) != .command
                {
                    turn.steps[index].detail = detail
                }
                if let kind {
                    turn.steps[index].kind = kind
                }
                if let intent { turn.steps[index].intent = intent }
            }
        case .stepWork(let callID, let work):
            setTurn(turnID, in: id) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                turn.steps[index].add(work)
                if turn.steps[index].isFinished { keepWork(of: &turn.steps[index]) }
            }
        case .delegatedTaskUpdated(let summary):
            setTurn(turnID, in: id) { turn in
                let stepID = "delegated-\(summary.taskID.uuidString.lowercased())"
                let done = summary.status == "done" || summary.status == "failed" || summary.status == "cancelled"
                if let idx = turn.steps.firstIndex(where: { $0.id == stepID }) {
                    turn.steps[idx].delegated = summary
                    turn.steps[idx].isFinished = done
                    turn.steps[idx].isError = summary.status == "failed"
                    if done { turn.steps[idx].finishedAt = .now }
                } else {
                    var step = BrowserAskStep(
                        id: stepID, toolName: "delegate_task", detail: summary.title, kind: .agent,
                        isFinished: done, isError: summary.status == "failed",
                        reasoningOffset: turn.reasoning.count, startedAt: .now,
                        finishedAt: done ? .now : nil)
                    step.delegated = summary
                    turn.steps.append(step)
                }
            }
        case .stepOutput(let callID, let chunk):
            applyBufferedDeltas(text: "", reasoning: "", output: [callID: chunk], to: turnID, in: id)
            return
        case .previewTabs(let ids):
            let previous = previewTabIDs[id, default: []].filter { !ids.contains($0) }
            previewTabIDs[id] = Array((ids.sorted { $0.uuidString < $1.uuidString } + previous).prefix(6))
        case .stepFinished(let callID, let isError, let failure):
            var pictureToMeasure: String?
            let workspacePath = thread(id)?.workspacePath
            let isLocalThread = thread(id)?.hostDeviceID == nil
            setTurn(turnID, in: id) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                turn.steps[index].isFinished = true
                turn.steps[index].isError = isError
                turn.steps[index].failure = failure
                turn.steps[index].finishedAt = .now
                keepWork(of: &turn.steps[index])
                if isLocalThread, !isError, turn.steps[index].pictureSize == nil {
                    pictureToMeasure = turn.steps[index].picture(in: workspacePath)
                }
            }
            if let picturePath = pictureToMeasure {
                Task { [weak self] in
                    guard let measured = await Self.measureImageDimensions(at: picturePath) else { return }
                    self?.setTurn(turnID, in: id) { turn in
                        guard let index = turn.steps.firstIndex(where: { $0.id == callID }),
                            turn.steps[index].pictureSize == nil
                        else { return }
                        turn.steps[index].pictureSize = measured
                    }
                }
            }
            // A crash loses what isn't saved, and the turn goes on from its finished steps. Quick ones share a save.
            guard stepsSave == nil else { break }
            stepsSave = Task { [weak self] in
                try? await Task.sleep(for: Self.stepsSaveDelay)
                self?.stepsSave = nil
                self?.save()
            }
        case .signInUsed(let use):
            setTurn(turnID, in: id) { turn in
                turn.steps.append(
                    BrowserAskStep(
                        id: UUID().uuidString, toolName: "vault_used", detail: use.sentence, isFinished: true,
                        startedAt: .now))
            }
        case .approval(let approval):
            setTurn(turnID, in: id) { turn in
                if !turn.pendingApprovals.contains(where: { $0.id == approval.id }) {
                    turn.pendingApprovals.append(approval)
                }
            }
            notifyParentOfDelegatedChange(childThreadID: id, pausedForApproval: true)
        case .approvalResolved(let approvalID):
            answerDeliveries[approvalID] = nil
            setTurn(turnID, in: id) { turn in
                turn.pendingApprovals.removeAll { $0.id == approvalID }
            }
        case .approvalExpired(let approvalID):
            let receipt = thread(id)?.turns.first(where: { $0.id == turnID })?
                .pendingApprovals.first(where: { $0.id == approvalID })
                .map { approval in
                    BrowserAskActionReceipt(
                        id: approvalID,
                        outcome: .skipped,
                        summary: String(localized: "Timed out: \(approval.summary)"),
                        detail: approval.site.isEmpty
                            ? approval.candidatePath.map { ApprovalTextSanitizer.sanitize(Self.abbreviateHome($0)) }
                            : approval.site
                    )
                }
            commitApprovalRemoval(approvalID, turnID: turnID, threadID: id, receipt: receipt)
        case .approvalsSynced(let approvals):
            let activeIDs = Set(approvals.map(\.id))
            setTurn(turnID, in: id) { turn in
                for old in turn.pendingApprovals where !activeIDs.contains(old.id) {
                    answerDeliveries[old.id] = nil
                }
                turn.pendingApprovals = approvals
            }
        case .actionReceiptsSynced(let receipts):
            setTurn(turnID, in: id) { $0.actionReceipts = receipts }
        case .spaceSynced(let spaceID):
            if thread(id)?.spaceID == nil { place(id, in: spaceID) }
        case .workspacePathSynced(let path):
            update(id, touch: false) { $0.workspacePath = path }
        case .workspaceBound(let path, let created):
            update(id, touch: false) {
                if $0.workspacePath != path { $0.isFolderAgents = true }
                $0.workspacePath = path
            }
            let abbreviated = Self.abbreviateHome(path)
            let summary =
                created
                ? String(localized: "Created \(abbreviated)")
                : String(localized: "Using \(abbreviated)")
            let receipt = BrowserAskActionReceipt(
                outcome: created ? .createdWorkspace : .boundWorkspace,
                summary: summary,
                folderPath: path
            )
            setTurn(turnID, in: id) { turn in
                guard !turn.actionReceipts.contains(where: { $0.folderPath == path })
                else { return }
                turn.actionReceipts.append(receipt)
            }
            save()
        case .paidUnasked(let summary, let site):
            setTurn(turnID, in: id) {
                $0.actionReceipts.append(
                    BrowserAskActionReceipt(
                        outcome: .allowed, summary: String(localized: "Paid without asking: \(summary)"),
                        detail: site.isEmpty ? nil : site))
            }
            save()
        case .memoryUsed(let spaceID, let receipts):
            setTurn(turnID, in: id) {
                $0.spaceID = spaceID
                $0.memoryReceipts = receipts
            }
        case .pageRead(let page):
            setTurn(turnID, in: id) { $0.readPage = page }
        case .remoteSession(let sessionID):
            update(id) { $0.remoteSessionID = sessionID }
        case .completed(let text):
            if let text, !text.isEmpty { setTurn(turnID, in: id) { $0.reply = text } }
            endTurn(turnID, in: id, as: .done, steps: .completed)
            notifyParentOfDelegatedChange(childThreadID: id)
            markUnreadIfUnseen(id)
        case .failed(let message):
            endTurn(turnID, in: id, as: .failed(message), steps: .failed)
            notifyParentOfDelegatedChange(childThreadID: id)
            if thread(id)?.turns.last?.id == turnID { pauseQueue(in: id) }
            markUnreadIfUnseen(id)
        case .stopped:
            endTurn(turnID, in: id, as: .stopped, steps: .interrupted)
            notifyParentOfDelegatedChange(childThreadID: id)
            if thread(id)?.turns.last?.id == turnID { pauseQueue(in: id) }
        case .lost:
            running[turnID] = nil
            setTurn(turnID, in: id) { $0.isReconnecting = true }
            rejoin(id)
        }
        onTurnEvent?(id, turnID, event)
    }

    /// Closes a turn whose events ended without saying how it went.
    private func finish(_ turnID: UUID, in id: UUID) {
        running[turnID] = nil
        closeTabsWhenIdle(of: id)
        let completedImplicitly = thread(id)?.turns.first { $0.id == turnID }?.state.isRunning == true
        if completedImplicitly { endTurn(turnID, in: id, as: .done, steps: .completed) }
        let turnState = thread(id)?.turns.first { $0.id == turnID }?.state
        if turnState == .done { writeTitle(for: id, after: turnID) }
        notifyParentOfDelegatedChange(childThreadID: id)
        forgetPictures(of: id)
        if let currentThread = thread(id), currentThread.turns.last?.id == turnID, !currentThread.isRunning {
            if turnState != .done {
                pauseQueue(in: id)
            } else if !currentThread.queue.isEmpty {
                if completedImplicitly { markUnreadIfUnseen(id) }
                if runNextQueued(in: id) { return }
            }
        }
        if completedImplicitly, markUnreadIfUnseen(id) {
            return
        }
        save()
    }

    /// Lets go of the tabs chat `id` opened once nothing happened in it for `agentTabLife`.
    private func closeTabsWhenIdle(of id: UUID) {
        Task { [weak self] in
            let last = self?.thread(id)?.turns.last?.id
            try? await Task.sleep(for: Self.agentTabLife)
            guard let self, let thread = thread(id), !thread.isRunning, thread.turns.last?.id == last else { return }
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
            if outcome.isError {
                turn.steps[index].isError = true
            }
            if let wasInterrupted = outcome.wasInterrupted {
                turn.steps[index].wasInterrupted = wasInterrupted
            }
        }
    }

    /// Leaves nothing of turn `turnID` waiting, and says how it went.
    private func endTurn(
        _ turnID: UUID, in id: UUID, as state: BrowserAskTurnState, steps outcome: UnfinishedStepOutcome
    ) {
        setTurn(turnID, in: id) {
            $0.state = state
            // One the person stopped or redirected ends here too, or its time would go on.
            $0.finishedAt = .now
            for approval in $0.pendingApprovals { answerDeliveries[approval.id] = nil }
            $0.approval = nil
            Self.settleUnfinishedSteps(of: &$0, as: outcome)
            for index in $0.steps.indices where $0.steps[index].workID == nil { keepWork(of: &$0.steps[index]) }
        }
    }

    @discardableResult
    private func markUnreadIfUnseen(_ id: UUID) -> Bool {
        guard !isViewedOnScreen(id) else { return false }
        update(id, touch: false) {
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

    /// Starts a run of thread `id`'s lease, handing its page to the hand.
    private func beginLease(_ id: UUID) {
        var gate = OhmHandLeaseGate()
        gate.beginRun(isPrivateSpace: false, targetResolved: true)
        gate.acquireLease()
        leaseGates[id] = gate
    }

    /// Changes thread `id` and saves. A touching change also makes the
    /// thread the most recent.
    func update(_ id: UUID, touch: Bool = true, _ change: (inout BrowserAskThread) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[index])
        if touch {
            threads[index].updatedAt = Date()
            if index != 0 { threads.insert(threads.remove(at: index), at: 0) }
        }
        save()
    }

    /// Keep controls with their reply, subject to the chat's own retention and deletion.
    func rememberVisual(_ state: OrbitAskVisualState, key: String, turnID: UUID, threadID: UUID) {
        setTurn(turnID, in: threadID) { turn in
            if turn.visualStates == nil { turn.visualStates = [:] }
            turn.visualStates?[key] = state
        }
        save()
    }

    func setTurn(_ turnID: UUID, in id: UUID, _ change: (inout BrowserAskTurn) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }),
            let turn = threads[index].turns.firstIndex(where: { $0.id == turnID })
        else { return }
        change(&threads[index].turns[turn])
    }

    /// Saves what a finished step ran and changed, under one name however often its agent adds to it.
    private func keepWork(of step: inout BrowserAskStep) {
        guard let work = step.work, !work.isEmpty else { return }
        let id = step.workID ?? UUID()
        step.workID = id
        Task { await works.write(work, as: id) }
    }

    /// What `step` of chat `threadID` ran and changed: from its file once Ohm no longer has it at hand, or from the Mac
    /// that ran it, which it is then kept from too.
    func work(of step: BrowserAskStep, in threadID: UUID) async -> AgentStepWork? {
        guard step.work == nil, let id = step.workID else { return step.work }
        if let kept = await works.read(id) { return kept }
        guard let thread = thread(threadID), let mac = thread.hostDeviceID, let session = thread.remoteSessionID,
            let work = await remote.work(id, of: session, on: mac)
        else { return nil }
        // The chat may have gone while the Mac answered.
        if self.thread(threadID) != nil { await works.write(work, as: id) }
        return work
    }

    /// Removes the pictures of pages that no reply shows any more: those taken in chat `id`, such as an agent's second
    /// tries, and those of chats that are gone. A chat that branched off one of them may still show some.
    private func forgetPictures(of id: UUID) {
        let files = FileManager.default
        func contents(_ folder: URL) -> [URL] {
            (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
        let folders = contents(archive.url.deletingLastPathComponent().appending(path: "Pictures")).filter { folder in
            UUID(uuidString: folder.lastPathComponent).map { $0 == id || thread($0) == nil } ?? false
        }
        guard !folders.isEmpty else { return }
        let shown = Set(threads.flatMap(\.shownFiles).map { ($0 as NSString).lastPathComponent })
        for folder in folders {
            let pictures = contents(folder)
            let gone = pictures.filter { !shown.contains($0.lastPathComponent) }
            for picture in gone { try? files.removeItem(at: picture) }
            if gone.count == pictures.count { try? files.removeItem(at: folder) }
        }
    }

    /// Removes what the steps of `turns`, which are gone, ran and changed, but what another chat still shows, and the
    /// files kept of chats that are gone.
    func forgetWorks(of turns: [BrowserAskTurn]) {
        let chats = Set(threads.compactMap(AskFileCache.Chat.init))
        Task { [files] in await files.keep(only: chats) }
        let kept = Set(threads.flatMap(\.turns).flatMap(\.steps).compactMap(\.workID))
        let gone = Set(turns.flatMap(\.steps).compactMap(\.workID)).subtracting(kept)
        guard !gone.isEmpty else { return }
        Task { await works.remove(gone) }
    }

    func save() {
        archive.writeSoon(threads.map(\.archived))
    }

    /// Writes the chats down before anything else happens.
    func saveNow() {
        save()
        archive.flush()
        saveDrafts()
        draftsArchive.flush()
    }

    private static let newDraftKey = "new"

    /// Writes unsent composer drafts to disk so typed prompts survive restarts.
    func saveDrafts() {
        var persisted: [String: String] = [:]
        for (id, composer) in composers {
            guard !composer.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let key = id?.uuidString ?? Self.newDraftKey
            persisted[key] = composer.draft
        }
        draftsArchive.writeSoon(persisted)
    }

    private func initialModelTitle(providerID: String?, modelID: String?, hostDeviceID: UUID? = nil) -> String? {
        let provider = provider(providerID, for: hostDeviceID)
        let model = provider?.models.first { $0.id == modelID } ?? provider?.defaultModel
        return model?.title
    }

    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    nonisolated static func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    /// Reads header-only pixel dimensions of an image file off the main thread, respecting EXIF orientation.
    nonisolated static func measureImageDimensions(at path: String) async -> BrowserAskStep.PictureSize? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
                let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int,
                rawWidth > 0, rawHeight > 0
            else { return nil }
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            let swapsAxes = (5...8).contains(orientation)
            return BrowserAskStep.PictureSize(
                width: swapsAxes ? rawHeight : rawWidth,
                height: swapsAxes ? rawWidth : rawHeight
            )
        }.value
    }
}
