import Foundation
import Observation
import OhmCore

// MARK: - Types

/// What a paired Mac last offered and the model last chosen there, kept so its models show at once next time.
private struct AskMacModels: Codable, Sendable {
    let snapshot: RemoteProviderSettingsSnapshot
    let providerID: String?
    let modelID: String?
    let effortID: String?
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
    private static let deltaBatchInterval: Duration = .milliseconds(50)
    /// How long the tabs a finished chat opened stay before they close by themselves.
    private static let agentTabLife: Duration = .seconds(15 * 60)
    private static let stepsSaveDelay: Duration = .seconds(1)
    private static let prewarmDebounce: Duration = .milliseconds(150)
    /// How often, and how many times, to ask a Mac still checking its agents what it found.
    private static let remoteProgressInterval: Duration = .seconds(1)
    private static let remoteProgressLimit = 12
    /// How long to wait before each new try at a Mac that didn't answer; the last repeats.
    private static let remoteRetryDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(30), .seconds(60)]
    /// How long a turn waits before each new try during a short outage.
    static let reconnectDelays: [Duration] = [.seconds(1), .seconds(4), .seconds(10)]

    // MARK: - Variables

    /// Optional observer invoked for live local-thread turn events (used by `OhmMacDeviceLinkHost` for direct streaming).
    @ObservationIgnored var onTurnEvent: ((UUID, UUID, BrowserAskEvent) -> Void)?
    /// Optional Space lock-state hooks consulted before auto-dispatching queued follow-ups.
    @ObservationIgnored var isSpaceLocked: ((UUID) -> Bool)?
    @ObservationIgnored var spaceIDForTab: ((UUID) -> UUID?)?
    /// Opens a link in a reply about the page given, where every window shares
    /// one way to; false for one only the system opens.
    @ObservationIgnored var openLink: ((URL, BrowserAskReadPage?) -> Bool)?
    /// Told when a chat is over for good, deleted or settled past its Undo, so the tabs it opened close.
    @ObservationIgnored var onThreadOver: ((UUID) -> Void)?

    /// Every thread, most recently used first.
    private(set) var threads: [BrowserAskThread]
    private(set) var previewTabIDs: [UUID: [UUID]] = [:]
    var selectedThreadID: UUID?
    /// Each thread's unsent prompt, under nil before a thread exists, so
    /// every composer showing a thread edits the same words. Never saved.
    private(set) var draftsByThreadID: [UUID?: String] = [:]
    /// The page each thread's next prompt carries, which Open in Tab took
    /// from the docked panel, under nil before a thread exists. Never saved.
    private(set) var attachedPagesByThreadID: [UUID?: BrowserAskPageContext] = [:]
    /// The open tabs each thread's next prompt carries beside its page, under nil before a thread exists. Never saved.
    private(set) var attachedTabsByThreadID: [UUID?: [UUID]] = [:]
    /// Whether the person took the page out of a chat that doesn't exist yet. Never saved.
    private var draftOmitsPage = false
    private var draftTakenOut = BrowserAskTakenOut()
    /// The files each thread's next prompt carries, under nil before a
    /// thread exists. Never saved.
    private(set) var attachmentsByThreadID: [UUID?: [BrowserAskAttachment]] = [:]
    /// The agents this Mac can run, empty on a device that only asks Macs.
    private(set) var providers: [BrowserAskProvider] = []
    /// Cached agents/models discovered on each paired Mac over Device Link.
    private(set) var remoteProvidersByHost: [UUID: [BrowserAskProvider]] = [:]
    private(set) var remoteDefaultsByHost: [UUID: (providerID: String?, modelID: String?, effortID: String?)] = [:]
    /// What each paired Mac last said it offers, this launch or an earlier one.
    private(set) var remoteSnapshotsByHost: [UUID: RemoteProviderSettingsSnapshot] = [:]
    private(set) var refreshingRemoteHosts: Set<UUID> = []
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

    /// Whether this Mac's agents may edit files and run commands in a
    /// thread's project folder, rather than only browse. Kept for next launch.
    var grantsFullAccess = UserDefaults.standard.bool(forKey: AskSessionStore.fullAccessKey) {
        didSet { UserDefaults.standard.set(grantsFullAccess, forKey: Self.fullAccessKey) }
    }

    /// How far this Mac's agents act without asking. Kept for next launch.
    var trust = OhmAskTrust.saved {
        didSet {
            trust.save()
            guard trust.dial != oldValue.dial else { return }
            trustDialChanged?()
            guard Self.stopsAgents(for: trust.dial, grantsFullAccess: grantsFullAccess) else { return }
            for thread in threads where thread.isRunning && thread.hostDeviceID == nil { stop(thread.id) }
        }
    }

    /// An agent already running with tools of its own for files and commands can't be held to Read only, so it stops.
    static func stopsAgents(for dial: TrustDialMode, grantsFullAccess: Bool) -> Bool {
        dial == .look && grantsFullAccess
    }

    /// How far this Mac's agents go, as a linked device sees and changes it.
    var permissions: AskPermissions {
        get { AskPermissions(dial: trust.dial, editsFiles: grantsFullAccess) }
        set {
            if trust.dial != newValue.dial { trust.dial = newValue.dial }
            if grantsFullAccess != newValue.editsFiles { grantsFullAccess = newValue.editsFiles }
        }
    }
    /// Told once the person chose another mode for Ask, which is saved by then.
    @ObservationIgnored var trustDialChanged: (() -> Void)?

    /// Whether this device runs Ask itself, which only a Mac does.
    var runsLocally: Bool { local != nil }

    /// Local device display name used in host menus and host-side CLI commands.
    var localHostDisplayName: String {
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
            localName = localHostDisplayName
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

    var selectedThread: BrowserAskThread? { selectedThreadID.flatMap { thread($0) } }

    @ObservationIgnored private let local: (any BrowserAskBackend)?
    @ObservationIgnored private let remote: any BrowserAskBackend
    @ObservationIgnored private let deviceLink: DeviceLinkSessionStore
    @ObservationIgnored private let archive: OhmLocalArchive<[BrowserAskThread]>
    @ObservationIgnored private let macArchive: OhmLocalArchive<[UUID: AskMacModels]>
    /// The one refresh running for each paired Mac, which every caller shares.
    @ObservationIgnored private var remoteRefreshes: [UUID: (task: Task<Void, Never>, isForced: Bool)] = [:]
    /// The title being written for each thread. A title lands only while its entry is here.
    @ObservationIgnored private var titleTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var stepsSave: Task<Void, Never>?
    @ObservationIgnored private let reconnectDelays: [Duration]
    /// The task streaming each running turn, by turn ID.
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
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
    /// Pending thread UUID reserved by an unsaved draft composer pre-warm so
    /// `startThread` adopts the exact pre-warmed socket and harness session.
    @ObservationIgnored private var reservedDraftThreadID: UUID?
    @ObservationIgnored private var reservedDraftSpaceID: UUID?
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?
    /// Approval IDs currently awaiting remote host confirmation.
    private(set) var resolvingApprovalIDs: Set<UUID> = []
    /// Concise inline delivery error messages for failed remote approval responses, by approval ID.
    private(set) var approvalErrorsByID: [UUID: String] = [:]

    // MARK: - Initializers

    init(
        local: (any BrowserAskBackend)?, remote: any BrowserAskBackend, deviceLink: DeviceLinkSessionStore,
        archive: OhmLocalArchive<[BrowserAskThread]> = OhmLocalArchive("Ask", "threads.json"),
        reconnectDelays: [Duration] = AskSessionStore.reconnectDelays
    ) {
        self.local = local
        self.remote = remote
        self.deviceLink = deviceLink
        self.archive = archive
        macArchive = OhmLocalArchive(
            url: archive.url.deletingLastPathComponent().appending(path: "mac-models.json"))
        self.reconnectDelays = reconnectDelays
        Self.migrateWorkingShelfPreferenceIfNeeded()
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
            if let index = thread.turns.indices.last, thread.turns[index].state.isRunning {
                thread.turns[index].state = .stopped
                thread.turns[index].endedByQuit = true
                thread.turns[index].approval = nil
                Self.settleUnfinishedSteps(of: &thread.turns[index], as: .interrupted)
            }
            thread.isQueuePaused = !thread.queue.isEmpty
            return thread
        }.sorted { $0.updatedAt > $1.updatedAt }
        // A chat nobody wrote in goes when it closes, and one still here comes from before that. Drafts aren't kept.
        let count = threads.count
        threads.removeAll(where: isBlank)
        if threads.count != count { scrubbedLegacyExcerpts = true }
        // Start on a clean Hybrid New Tab canvas on launch rather than reopening an old/settled thread.
        selectedThreadID = nil
        for (hostID, saved) in macArchive.read() ?? [:] {
            remoteSnapshotsByHost[hostID] = saved.snapshot
            remoteProvidersByHost[hostID] = Self.browserProviders(from: saved.snapshot)
            remoteDefaultsByHost[hostID] = (saved.providerID, saved.modelID, saved.effortID)
        }
        if scrubbedLegacyExcerpts { save() }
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
        return remoteProvidersByHost[hostDeviceID] ?? []
    }

    func provider(_ id: String?, for hostDeviceID: UUID?) -> BrowserAskProvider? {
        let list = providers(for: hostDeviceID)
        return id.flatMap { target in list.first { $0.id == target } }
    }

    func defaultSelection(for hostDeviceID: UUID?) -> (providerID: String?, modelID: String?, effortID: String?) {
        guard let hostDeviceID else {
            return (defaultProviderID, defaultModelID, defaultEffortID)
        }
        if let cached = remoteDefaultsByHost[hostDeviceID] {
            return cached
        }
        let list = providers(for: hostDeviceID)
        let chosen = list.first(where: \.isReady) ?? list.first
        return (chosen?.id, chosen?.defaultModel?.id, chosen?.defaultModel?.defaultEffortID)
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
        refreshingRemoteHosts.insert(hostID)
        await task.value
    }

    /// Asks the Mac once, and again while it says it is still checking its agents, showing each as it is found.
    private func loadRemoteProviders(for hostID: UUID, forceRefresh: Bool) async {
        defer {
            refreshingRemoteHosts.remove(hostID)
            remoteRefreshes[hostID] = nil
        }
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
        hostDeviceID.map { remoteSnapshotsByHost[$0] } ?? localSnapshot?.with(permissions)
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
        let snapshot = answer.filled(from: remoteSnapshotsByHost[hostID])
        remoteSnapshotsByHost[hostID] = snapshot
        defer { saveMacModels() }
        let mapped = Self.browserProviders(from: snapshot)
        remoteProvidersByHost[hostID] = mapped
        let chosen =
            snapshot.defaultProviderID.flatMap { id in mapped.first { $0.id == id } }
            ?? mapped.first(where: \.isReady)
            ?? mapped.first
        let status = chosen.flatMap { provider in snapshot.providers.first { $0.id == provider.id } }
        let chosenModel =
            chosen?.models.first { $0.id == status?.defaultModelID } ?? chosen?.defaultModel
        let chosenEffort = status?.defaultEffortID ?? chosenModel?.defaultEffortID
        let existing = remoteDefaultsByHost[hostID]
        let keepsExisting =
            existing?.providerID != nil && mapped.contains(where: { $0.id == existing?.providerID })
        let effectiveDefaults: (providerID: String?, modelID: String?, effortID: String?) =
            keepsExisting
            ? (existing?.providerID, existing?.modelID, existing?.effortID)
            : (chosen?.id, chosenModel?.id, chosenEffort)
        remoteDefaultsByHost[hostID] = effectiveDefaults
        // A Mac still checking its agents may yet find the one a thread uses.
        guard snapshot.isRefreshing != true else { return }

        for index in threads.indices where threads[index].hostDeviceID == hostID && !threads[index].isRunning {
            let currentProviderID = threads[index].providerID
            let validOnHost = currentProviderID != nil && mapped.contains(where: { $0.id == currentProviderID })
            if !validOnHost {
                threads[index].providerID = effectiveDefaults.providerID
                threads[index].modelID = effectiveDefaults.modelID
                threads[index].effortID = effectiveDefaults.effortID
            }
        }
    }

    private func saveMacModels() {
        let paired = Set(deviceLink.pairedMacs.map(\.id))
        var saved: [UUID: AskMacModels] = [:]
        for (id, snapshot) in remoteSnapshotsByHost where paired.contains(id) {
            let chosen = remoteDefaultsByHost[id]
            saved[id] = AskMacModels(
                snapshot: snapshot, providerID: chosen?.providerID, modelID: chosen?.modelID,
                effortID: chosen?.effortID)
        }
        macArchive.write(saved)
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
        if let blocker = blocker(in: thread) { return blocker.guidance ?? blocker.title }
        guard let host = host(of: thread) else { return String(localized: "Pair a Mac to use Ask on this device.") }
        return host.isReachable ? nil : String(localized: "\(host.name) is offline.")
    }

    // MARK: - Actions - Threads

    func thread(_ id: UUID) -> BrowserAskThread? {
        threads.first { $0.id == id }
    }

    /// Returns whether `thread` may be surfaced under `isSpaceLocked`.
    /// Threads referencing any locked Space (owning Space, turn Space, bound tab,
    /// or attached page tab/source) are hidden.
    func isThreadVisible(
        _ thread: BrowserAskThread,
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) -> Bool {
        thread.referencedSpaceIDs(spaceIDForTab: spaceIDForTab).allSatisfy { !isSpaceLocked($0) }
    }

    /// Returns all non-archived threads that do not reference a locked Space.
    func visibleThreads(
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) -> [BrowserAskThread] {
        threads.filter {
            !$0.isArchived && isThreadVisible($0, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        }
    }

    /// The chats that belong wholly to Space `spaceID`, most recent first.
    /// Leaves out a chat that touches another Space, or a page whose Space is
    /// unknown, so one Space never lists another's work.
    func chats(
        in spaceID: UUID,
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) -> [BrowserAskThread] {
        visibleThreads(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab).filter {
            let ownership = $0.spaceOwnership(spaceIDForTab: spaceIDForTab)
            return !$0.turns.isEmpty && !ownership.hasUnresolvedReference && ownership.spaceIDs == [spaceID]
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Returns thread `id` only when it does not reference a locked Space.
    func visibleThread(
        id: UUID,
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) -> BrowserAskThread? {
        guard let candidate = thread(id),
            isThreadVisible(candidate, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return nil }
        return candidate
    }

    /// Returns the currently selected thread only when it does not reference a locked Space.
    func visibleSelectedThread(
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) -> BrowserAskThread? {
        selectedThreadID.flatMap {
            visibleThread(id: $0, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        }
    }

    /// Starts a chat with what thread `id` holds up to its turn `turnID`, and
    /// shows it. The first one stays as it is, and its agent hears nothing.
    func branch(_ id: UUID, after turnID: UUID) {
        guard let thread = thread(id), thread.hostDeviceID == nil,
            let end = thread.turns.firstIndex(where: { $0.id == turnID }), !thread.turns[end].state.isRunning
        else { return }
        var branch = BrowserAskThread(
            id: UUID(), title: thread.title, workspacePath: thread.workspacePath, providerID: thread.providerID,
            modelID: thread.modelID, effortID: thread.effortID, turns: thread.turns[...end].map { $0.copied() },
            spaceID: thread.spaceID)
        branch.omitsPage = thread.omitsPage
        branch.takenOut = thread.takenOut
        threads.insert(branch, at: 0)
        selectedThreadID = branch.id
        save()
    }

    /// Starts an empty thread on `hostDeviceID`, or this Mac, working in
    /// `workspacePath`. Pass `select: false` for drawer or background tasks so
    /// the full Ask tab's selected thread is never overwritten. Pass
    /// `adoptsUnsavedComposer: true` only when promoting the active composer's
    /// staged draft, attached page, and files onto the new thread.
    @discardableResult
    func startThread(
        on hostDeviceID: UUID? = nil,
        workspacePath: String? = nil,
        select: Bool = true,
        adoptsUnsavedComposer: Bool? = nil
    ) -> BrowserAskThread {
        let shouldAdopt = adoptsUnsavedComposer ?? select
        let threadID: UUID
        if shouldAdopt, runsLocally, hostDeviceID == nil, let reserved = reservedDraftThreadID {
            threadID = reserved
            reservedDraftThreadID = nil
            reservedDraftSpaceID = nil
        } else {
            threadID = UUID()
        }
        let resolvedHostID = runsLocally ? hostDeviceID : hostDeviceID ?? deviceLink.pairedMacs.first?.id
        let defaults = defaultSelection(for: resolvedHostID)
        var thread = BrowserAskThread(
            id: threadID, title: String(localized: "New Chat"),
            hostDeviceID: resolvedHostID,
            workspacePath: workspacePath, providerID: defaults.providerID, modelID: defaults.modelID,
            effortID: defaults.effortID, awaitsTitle: true)
        if shouldAdopt {
            thread.omitsPage = draftOmitsPage
            draftOmitsPage = false
            thread.takenOut = draftTakenOut
            draftTakenOut = .init()
        }
        threads.insert(thread, at: 0)
        if let resolvedHostID, remoteProvidersByHost[resolvedHostID] == nil {
            Task { [weak self] in await self?.refreshRemoteProviders(for: resolvedHostID) }
        }
        if shouldAdopt {
            if let draft = draftsByThreadID.removeValue(forKey: nil) { draftsByThreadID[thread.id] = draft }
            if let page = attachedPagesByThreadID.removeValue(forKey: nil) { attachedPagesByThreadID[thread.id] = page }
            if let tabs = attachedTabsByThreadID.removeValue(forKey: nil) { attachedTabsByThreadID[thread.id] = tabs }
            if let files = attachmentsByThreadID.removeValue(forKey: nil) { attachmentsByThreadID[thread.id] = files }
        }
        if select {
            selectedThreadID = thread.id
        }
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
            if let hook = self.isSpaceLocked,
                !isThreadVisible(targetThread, isSpaceLocked: hook, spaceIDForTab: spaceIDForTab ?? { _ in nil })
            {
                return
            }
        } else if threadID != nil {
            return
        }
        let readinessProviderID = targetThread?.providerID ?? defaultProviderID
        guard let readinessProvider = provider(readinessProviderID) ?? providers.first(where: \.isReady),
            readinessProvider.isReady
        else { return }
        let resolvedThreadID: UUID
        if let threadID {
            resolvedThreadID = threadID
        } else if let reserved = reservedDraftThreadID, reservedDraftSpaceID == spaceID {
            resolvedThreadID = reserved
        } else {
            let fresh = UUID()
            reservedDraftThreadID = fresh
            reservedDraftSpaceID = spaceID
            resolvedThreadID = fresh
        }
        let providerID = targetThread != nil ? targetThread?.providerID : defaultProviderID
        let modelID = targetThread != nil ? targetThread?.modelID : defaultModelID
        let effortID = targetThread != nil ? targetThread?.effortID : defaultEffortID
        let workspacePath = targetThread?.workspacePath
        let fullAccess = grantsFullAccess
        let page = attachedPage(for: threadID)
        let boundTabID = targetThread.flatMap(Self.sharedTab)
        let effectiveSpaceID = targetThread?.spaceID ?? spaceID
        prewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.prewarmDebounce)
            guard !Task.isCancelled, let self else { return }
            if let active = self.thread(resolvedThreadID), active.isRunning || active.hostDeviceID != nil {
                return
            }
            if let hook = self.isSpaceLocked, let effectiveSpaceID, hook(effectiveSpaceID) {
                if self.reservedDraftThreadID == resolvedThreadID {
                    self.reservedDraftThreadID = nil
                    self.reservedDraftSpaceID = nil
                }
                return
            }
            await local.prewarm(
                threadID: resolvedThreadID,
                providerID: providerID,
                modelID: modelID,
                effortID: effortID,
                workspacePath: workspacePath,
                fullAccess: fullAccess,
                page: page,
                boundTabID: boundTabID,
                spaceID: effectiveSpaceID)
        }
    }

    func cancelScheduledPrewarm(clearDraftReservation: Bool = false) {
        prewarmTask?.cancel()
        prewarmTask = nil
        if clearDraftReservation {
            reservedDraftThreadID = nil
            reservedDraftSpaceID = nil
        }
    }

    func draft(for id: UUID?) -> String {
        draftsByThreadID[id] ?? ""
    }

    func setDraft(_ draft: String, for id: UUID?) {
        draftsByThreadID[id] = draft.isEmpty ? nil : draft
    }

    func attachedPage(for id: UUID?) -> BrowserAskPageContext? {
        guard let page = attachedPagesByThreadID[id], hasAuthorizedPage(page) else { return nil }
        return page
    }

    /// Returns whether `id` holds an attached page whose Space is currently locked or unauthorized,
    /// without exposing any metadata from the locked page.
    func hasLockedAttachedPage(for id: UUID?) -> Bool {
        guard let page = attachedPagesByThreadID[id] else { return false }
        return !hasAuthorizedPage(page)
    }

    /// Carries `page` into thread `id`'s next prompt, or stops carrying one.
    func setAttachedPage(_ page: BrowserAskPageContext?, for id: UUID?) {
        attachedPagesByThreadID[id] = page
        putBack(page, in: id)
    }

    func attachedTabs(for id: UUID?) -> [UUID] {
        attachedTabsByThreadID[id] ?? []
    }

    /// Sets the open tabs thread `id`'s next prompt carries beside its page.
    func setAttachedTabs(_ tabs: [UUID], for id: UUID?) {
        attachedTabsByThreadID[id] = tabs.isEmpty ? nil : tabs
        changeTakenOut(of: id) { $0.tabIDs.subtract(tabs) }
    }

    /// Whether the person took the page out of thread `id`, which then says nothing about it, its title and
    /// address included.
    func omitsPage(for id: UUID?) -> Bool {
        id.flatMap { thread($0) }?.omitsPage ?? draftOmitsPage
    }

    /// Takes the page out of thread `id`, or puts it back: the tab `tabID` on this device, and at `address` for a
    /// paired Mac that runs the chat. Putting back no page in particular puts back every one.
    func setOmitsPage(_ omits: Bool, tabID: UUID? = nil, address: String? = nil, for id: UUID?) {
        if let id { update(id, touch: false) { $0.omitsPage = omits } } else { draftOmitsPage = omits }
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
        id.map { thread($0)?.takenOut ?? .init() } ?? draftTakenOut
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
        if let id { update(id, touch: false) { $0.takenOut = takenOut } } else { draftTakenOut = takenOut }
    }

    /// The tab `thread` works in, unless the person took it out.
    private static func sharedTab(of thread: BrowserAskThread) -> UUID? {
        thread.omitsPage ? nil : thread.boundTabID.flatMap { thread.takenOut.tabIDs.contains($0) ? nil : $0 }
    }

    func attachments(for id: UUID?) -> [BrowserAskAttachment] {
        attachmentsByThreadID[id] ?? []
    }

    /// Sets the files thread `id`'s next prompt carries.
    func setAttachments(_ attachments: [BrowserAskAttachment], for id: UUID?) {
        attachmentsByThreadID[id] = attachments.isEmpty ? nil : attachments
    }

    /// Selects thread `id` and clears any unread badge on it, ignoring threads referencing locked Spaces.
    func selectThread(
        _ id: UUID?,
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) {
        guard let id else {
            selectedThreadID = nil
            return
        }
        guard visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) != nil else { return }
        selectedThreadID = id
        markRead(id)
    }

    /// Triage buckets for the Pinned / Active / Working / Settled flow.
    struct TriageBuckets: Sendable {
        var pinned: [BrowserAskThread] = []
        var active: [BrowserAskThread] = []
        var working: [BrowserAskThread] = []
        var settled: [BrowserAskThread] = []

        var isEmpty: Bool {
            pinned.isEmpty && active.isEmpty && working.isEmpty && settled.isEmpty
        }
    }

    func triageBuckets(
        workingShelfEnabled: Bool,
        query: String = "",
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) -> TriageBuckets {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hostNamesByID: [UUID?: String] = Dictionary(
            hosts.map { ($0.id, $0.name.lowercased()) },
            uniquingKeysWith: { first, _ in first }
        )
        let visible = visibleThreads(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab).filter { thread in
            guard !trimmed.isEmpty else { return true }
            if thread.title.lowercased().contains(trimmed) { return true }
            if let context = thread.contextLabel?.lowercased(), context.contains(trimmed) { return true }
            if let host = hostNamesByID[thread.hostDeviceID], host.contains(trimmed) { return true }
            return false
        }

        var buckets = TriageBuckets()
        for thread in visible {
            if thread.isSettled {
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

    /// Moves an idle thread into the calm Settled shelf. Returns true if settled.
    @discardableResult
    func settleThread(_ id: UUID) -> Bool {
        guard let index = threads.firstIndex(where: { $0.id == id }), threads[index].canSettle else { return false }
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
            guard spaceID == nil || thread.spaceID == nil || thread.spaceID == spaceID else { continue }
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
    }

    /// Registers which thread an Ask surface (full tab or drawer) currently displays on screen,
    /// marking it read immediately so active viewers never see spurious unread badges.
    func setViewedThread(_ threadID: UUID?, forSurface surfaceID: UUID) {
        if let threadID {
            viewedThreadBySurface[surfaceID] = threadID
            markRead(threadID)
        } else {
            viewedThreadBySurface.removeValue(forKey: surfaceID)
        }
    }

    func isViewedOnScreen(_ id: UUID) -> Bool {
        if !viewedThreadBySurface.isEmpty {
            return viewedThreadBySurface.values.contains(id)
        }
        return id == selectedThreadID
    }

    /// Threads that should surface in the browser shell's compact status pill
    /// (`needsInput`, `working`, `failed`, or `unreadDone` — never settled or empty drafts).
    func shellStatusThreads(
        in spaceID: UUID? = nil,
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) -> [BrowserAskThread] {
        threads
            .filter { thread in
                guard thread.surfacesInShellStatus else { return false }
                guard isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) else {
                    return false
                }
                guard spaceID == nil || thread.spaceID == nil || thread.spaceID == spaceID else { return false }
                return true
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
    }

    /// Marks an idle thread unread and returns it to Active so it surfaces for review.
    func markUnread(_ id: UUID) {
        guard let thread = thread(id), thread.hasCompletedRun else { return }
        update(id, touch: false) {
            $0.hasUnread = true
            $0.settledAt = nil
        }
    }

    func markRead(_ id: UUID) {
        guard let thread = thread(id), thread.hasUnread else { return }
        update(id, touch: false) {
            $0.hasUnread = false
        }
    }

    func renameThread(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        titleTasks.removeValue(forKey: id)?.cancel()
        update(id) {
            $0.title = title
            $0.awaitsTitle = false
        }
    }

    func deleteThread(_ id: UUID) {
        let existing = thread(id)
        let runningRemoteStop: (turnID: UUID, sessionID: UUID?, hostID: UUID)?
        if let existing {
            if let turn = existing.runningTurn {
                running.removeValue(forKey: turn.id)?.cancel()
                activeDeltaBatchers.removeValue(forKey: id)?.cancel()
                runningRemoteStop = existing.hostDeviceID.map { (turn.id, existing.remoteSessionID, $0) }
            } else {
                runningRemoteStop = nil
            }
            for turn in existing.turns {
                for approval in turn.pendingApprovals {
                    resolvingApprovalIDs.remove(approval.id)
                    approvalErrorsByID.removeValue(forKey: approval.id)
                }
            }
        } else {
            runningRemoteStop = nil
        }
        previewTabIDs[id] = nil
        onThreadOver?(id)
        threads.removeAll { $0.id == id }
        draftsByThreadID[id] = nil
        attachedPagesByThreadID[id] = nil
        attachedTabsByThreadID[id] = nil
        attachmentsByThreadID[id] = nil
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
        if selectedThreadID == id { selectedThreadID = threads.first?.id }
        save()
    }

    /// Lets go of chat `id` when the person left it before putting anything in it. A chat another surface still
    /// shows stays.
    func discardIfBlank(_ id: UUID, leaving surfaceID: UUID) {
        guard let thread = thread(id), isBlank(thread),
            !viewedThreadBySurface.contains(where: { $0.key != surfaceID && $0.value == id })
        else { return }
        let wasSelected = selectedThreadID == id
        deleteThread(id)
        if wasSelected { selectedThreadID = nil }
    }

    private func isBlank(_ thread: BrowserAskThread) -> Bool {
        thread.turns.isEmpty && !thread.isPinned && thread.workspacePath == nil
            && draft(for: thread.id).allSatisfy(\.isWhitespace) && attachedPagesByThreadID[thread.id] == nil
            && attachedTabs(for: thread.id).isEmpty && attachments(for: thread.id).isEmpty
            && thread.queue.isEmpty
    }

    /// Points thread `id` at the project folder `path`, or at none. The next
    /// turn tells the host, which checks the folder before the agent works in
    /// it.
    func setWorkspace(_ path: String?, for id: UUID) {
        let path = path?.isEmpty == false ? path : nil
        if path == nil, thread(id)?.workspacePath != nil { clearedWorkspaces.insert(id) }
        if path != nil { clearedWorkspaces.remove(id) }
        update(id) { $0.workspacePath = path }
    }

    /// Starts a task immediately from the unified Search/Ask bar or sidebar
    /// `New task`, bound to its originating Space and tab so switching tabs
    /// never drops the prompt.
    @discardableResult
    func startTask(
        prompt: String, page: BrowserAskPageContext? = nil, tabID: UUID? = nil, spaceID: UUID? = nil,
        hostDeviceID: UUID? = nil, select: Bool = true
    ) -> BrowserAskThread {
        let thread = startThread(on: hostDeviceID, select: select, adoptsUnsavedComposer: false)
        bindThread(thread.id, toTab: tabID, spaceID: spaceID)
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
        if let hostDeviceID, remoteProvidersByHost[hostDeviceID] == nil {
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
            remoteDefaultsByHost[targetHostID] = (providerID, modelID, effortID)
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
        turnID: UUID? = nil, clearsPendingAttachments: Bool = true, continues: Bool = false
    ) {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, let thread = thread(id) else { return }
        if clearsPendingAttachments {
            attachedPagesByThreadID[id] = nil
            attachedTabsByThreadID[id] = nil
            attachmentsByThreadID[id] = nil
        }
        let replaced = thread.runningTurn
        if let replaced {
            if clearsPendingAttachments,
                draftsByThreadID[id]?.trimmingCharacters(in: .whitespacesAndNewlines) == prompt
            {
                draftsByThreadID[id] = nil
            }
            running.removeValue(forKey: replaced.id)?.cancel()
            activeDeltaBatchers.removeValue(forKey: id)?.flushNow()
            setTurn(replaced.id, in: id) {
                $0.state = .redirected
                Self.clearApprovals(of: &$0, clearing: &resolvingApprovalIDs, errors: &approvalErrorsByID)
                Self.settleUnfinishedSteps(of: &$0, as: .interrupted)
            }
        }
        let priorTurns = thread.turns.filter { !$0.state.isRunning }
        let hostDefaults = defaultSelection(for: thread.hostDeviceID)
        let turnProviderID = thread.providerID ?? hostDefaults.providerID
        let turnModelID = thread.modelID ?? hostDefaults.modelID
        let turnEffortID = thread.effortID ?? hostDefaults.effortID
        let turnModelTitle = initialModelTitle(
            providerID: turnProviderID, modelID: turnModelID, hostDeviceID: thread.hostDeviceID)
        let turn = BrowserAskTurn(
            id: turnID ?? UUID(), prompt: prompt, providerID: turnProviderID, modelID: turnModelID,
            modelTitle: turnModelTitle, host: .init(deviceID: thread.hostDeviceID), attachedPage: page,
            isSteered: replaced != nil, attachments: attachments)
        let clearsWorkspace = clearedWorkspaces.remove(id) != nil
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
        start(
            BrowserAskTurnRequest(
                threadID: id, turnID: turn.id,
                prompt: page?.modelPrompt(for: prompt, onThisMac: thread.hostDeviceID == nil) ?? prompt,
                steer: replaced != nil, providerID: turnProviderID,
                modelID: turnModelID, effortID: turnEffortID, workspacePath: thread.workspacePath,
                clearWorkspace: clearsWorkspace, fullAccess: grantsFullAccess, hostDeviceID: thread.hostDeviceID,
                remoteSessionID: thread.remoteSessionID, page: page,
                boundTabID: Self.sharedTab(of: thread),
                spaceID: thread.spaceID, attachments: attachments, priorTurns: priorTurns,
                personWords: (priorTurns.map(\.displayPrompt) + [turn.displayPrompt]).joined(separator: "\n"),
                // Going on with a task is still about what the person asked before.
                personRequest: ((continues ? priorTurns.suffix(1).map(\.displayPrompt) : []) + [turn.displayPrompt])
                    .joined(separator: "\n"),
                takenOutPages: thread.takenOut.pages))
    }

    /// Runs `request`, waiting out short outages of this Mac's agents. A paired Mac waits out its own.
    private func start(_ request: BrowserAskTurnRequest, tries: Int = 0) {
        let id = request.threadID
        let turnID = request.turnID
        let events = backend(for: request.hostDeviceID).run(request)
        let batcher = AskDeltaBatcher(interval: Self.deltaBatchInterval) { [weak self] text, reasoning in
            self?.applyBufferedDeltas(text: text, reasoning: reasoning, to: turnID, in: id)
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
        return page.tabs.isEmpty ? nil : BrowserAskPageContext(link: nil, title: "", sources: page.tabs)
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
        return queuedFollowUps(in: threadID).filter { hasAuthorizedSpaces(for: thread, page: $0.page) }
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
        spaceID: UUID? = nil
    ) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let existing = thread(threadID),
            canSubmit(in: existing, page: page, boundTabID: boundTabID, spaceID: spaceID)
        else { return false }
        if boundTabID != nil || spaceID != nil {
            bindThread(threadID, toTab: boundTabID ?? existing.boundTabID, spaceID: spaceID)
        }
        putBack(page, in: threadID)
        if existing.isRunning && !steer {
            return enqueue(trimmed, in: threadID, page: page, attachments: attachments)
        }
        send(trimmed, in: threadID, page: page, attachments: attachments)
        return true
    }

    /// Returns whether a prompt targeting `thread`, `page`, `boundTabID`, and `spaceID`
    /// is authorized under the installed Space-lock hooks. Fails closed when any
    /// referenced Space is locked or unresolved.
    func canSubmit(
        in thread: BrowserAskThread,
        page: BrowserAskPageContext? = nil,
        boundTabID: UUID? = nil,
        spaceID: UUID? = nil
    ) -> Bool {
        let effectivePage = page ?? attachedPagesByThreadID[thread.id]
        return hasAuthorizedSpaces(for: thread, page: effectivePage, boundTabID: boundTabID, spaceID: spaceID)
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
        guard !trimmed.isEmpty, let thread = thread(threadID) else { return false }
        if let waiting = thread.runningTurn?.pendingApprovals, !waiting.isEmpty {
            // Writing something else instead of answering says no, and what to do instead.
            for approval in waiting { answer(approval.id, allowed: false) }
            send(trimmed, in: threadID, page: page, attachments: attachments)
            return true
        }
        if thread.isRunning {
            attachedPagesByThreadID[threadID] = nil
            attachedTabsByThreadID[threadID] = nil
            attachmentsByThreadID[threadID] = nil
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
        guard !text.isEmpty, let thread = thread(threadID),
            let index = thread.queue.firstIndex(where: { $0.id == itemID }),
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
        guard sendBlocker(in: thread) == nil else { return false }
        return hasAuthorizedSpaces(for: thread, page: queued.page)
    }

    private func hasAuthorizedSpaces(
        for thread: BrowserAskThread,
        page: BrowserAskPageContext?,
        boundTabID: UUID? = nil,
        spaceID: UUID? = nil
    ) -> Bool {
        let tabLookup = spaceIDForTab ?? { _ in nil }
        let ownership = thread.spaceOwnership(spaceIDForTab: tabLookup)
        guard !ownership.hasUnresolvedReference else { return false }
        var spaceIDs = ownership.spaceIDs
        if let spaceID { spaceIDs.insert(spaceID) }
        if let boundTabID {
            if let resolved = tabLookup(boundTabID) {
                spaceIDs.insert(resolved)
            } else if spaceID == nil && thread.spaceID == nil {
                return false
            }
        }
        if let page, !collectSpaceIDs(from: page, into: &spaceIDs) {
            return false
        }
        guard let isSpaceLocked else { return spaceIDs.isEmpty }
        return spaceIDs.allSatisfy { !isSpaceLocked($0) }
    }

    private func collectSpaceIDs(from page: BrowserAskPageContext, into spaceIDs: inout Set<UUID>) -> Bool {
        let tabLookup = spaceIDForTab ?? { _ in nil }
        if let pageSpaceID = page.spaceID { spaceIDs.insert(pageSpaceID) }
        if let pageTabID = page.tabID {
            if let resolved = tabLookup(pageTabID) {
                spaceIDs.insert(resolved)
            } else if page.spaceID == nil {
                return false
            }
        }
        if let sources = page.sources {
            for source in sources {
                if let sourceSpaceID = source.spaceID { spaceIDs.insert(sourceSpaceID) }
                if let resolved = tabLookup(source.id) {
                    spaceIDs.insert(resolved)
                } else if source.spaceID == nil {
                    return false
                }
            }
        }
        return true
    }

    private func hasAuthorizedPage(_ page: BrowserAskPageContext) -> Bool {
        var spaceIDs: Set<UUID> = []
        guard collectSpaceIDs(from: page, into: &spaceIDs) else { return false }
        guard let isSpaceLocked else { return spaceIDs.isEmpty }
        return spaceIDs.allSatisfy { !isSpaceLocked($0) }
    }

    private static func migrateWorkingShelfPreferenceIfNeeded() {
        _ = OrbitGeneralSettingsPane.migrateWorkingShelfPreference()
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
        running.removeValue(forKey: turn.id)?.cancel()
        activeDeltaBatchers.removeValue(forKey: id)?.flushNow()
        setTurn(turn.id, in: id) {
            $0.state = .stopped
            Self.clearApprovals(of: &$0, clearing: &resolvingApprovalIDs, errors: &approvalErrorsByID)
            Self.settleUnfinishedSteps(of: &$0, as: .interrupted)
        }
        save()
        let backend = backend(for: thread.hostDeviceID)
        Task {
            await backend.stop(
                threadID: id, turnID: turn.id, remoteSessionID: thread.remoteSessionID,
                hostDeviceID: thread.hostDeviceID)
        }
    }

    /// Allows the approval `approvalID` and every later one like it on its
    /// site, which the person now trusts, or in its app.
    func allowAlways(_ approvalID: UUID) {
        let approval = threads.lazy.compactMap { $0.turns.last?.pendingApprovals.first { $0.id == approvalID } }.first
        guard let approval else { return }
        if approval.app == nil { trust.trust(approval.site) } else { keepAppAnswer(approvalID, always: true) }
        answer(approvalID, allowed: true)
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
    func answer(_ approvalID: UUID, allowed: Bool, chosenWorkspacePath: String? = nil) {
        guard !resolvingApprovalIDs.contains(approvalID), let context = approvalContext(for: approvalID) else { return }
        let hostDeviceID = context.thread.hostDeviceID
        let isWorkspaceApproval = context.approval.kind != .action
        let backend = backend(for: hostDeviceID)

        if hostDeviceID == nil {
            // Local hosts settle optimistically.
            var effectiveAllowed = allowed
            if effectiveAllowed, !isWorkspaceApproval {
                leaseGates[context.thread.id]?.issueGrant()
                effectiveAllowed = leaseGates[context.thread.id]?.executeIrreversibleWrite() == true
            }
            let receipt = makeApprovalReceipt(
                id: approvalID,
                approval: context.approval,
                allowed: effectiveAllowed,
                isWorkspaceApproval: isWorkspaceApproval
            )
            commitApprovalRemoval(
                approvalID,
                turnID: context.turn.id,
                threadID: context.thread.id,
                receipt: receipt
            )
            Task {
                if isWorkspaceApproval {
                    _ = await backend.answerWorkspace(
                        approvalID: approvalID, allowed: effectiveAllowed, chosenWorkspacePath: chosenWorkspacePath,
                        hostDeviceID: nil)
                } else {
                    _ = await backend.answer(approvalID: approvalID, allowed: effectiveAllowed, hostDeviceID: nil)
                }
            }
            return
        }

        // Remote hosts keep the pending approval visible and roll back on delivery failure
        // without failing the running turn.
        approvalErrorsByID.removeValue(forKey: approvalID)
        resolvingApprovalIDs.insert(approvalID)
        Task { [weak self] in
            guard let self else { return }
            _ = await self.resolveApproval(
                approvalID,
                allowed: allowed,
                chosenWorkspacePath: chosenWorkspacePath,
                alreadyMarkedResolving: true,
                confirming: { effectiveAllowed in
                    if isWorkspaceApproval {
                        return await backend.answerWorkspace(
                            approvalID: approvalID, allowed: effectiveAllowed, chosenWorkspacePath: chosenWorkspacePath,
                            hostDeviceID: hostDeviceID)
                    }
                    return await backend.answer(
                        approvalID: approvalID, allowed: effectiveAllowed, hostDeviceID: hostDeviceID)
                }
            )
        }
    }

    /// Resolves an approval with an explicit confirmation callback so remote hosts never
    /// silently drop a pending approval before confirmation succeeds. Returns `true` when
    /// the approval settled, or `false` after rolling back to pending on failure.
    @discardableResult
    func resolveApproval(
        _ approvalID: UUID,
        allowed: Bool,
        chosenWorkspacePath: String? = nil,
        confirm: (@MainActor () async -> Bool)? = nil
    ) async -> Bool {
        let wrappedConfirm: (@MainActor (Bool) async -> Bool)?
        if let confirm {
            wrappedConfirm = { @MainActor _ in await confirm() }
        } else {
            wrappedConfirm = nil
        }
        return await resolveApproval(
            approvalID,
            allowed: allowed,
            chosenWorkspacePath: chosenWorkspacePath,
            confirming: wrappedConfirm
        )
    }

    @discardableResult
    private func resolveApproval(
        _ approvalID: UUID,
        allowed: Bool,
        chosenWorkspacePath: String? = nil,
        alreadyMarkedResolving: Bool = false,
        confirming confirm: (@MainActor (Bool) async -> Bool)?
    ) async -> Bool {
        guard alreadyMarkedResolving || !resolvingApprovalIDs.contains(approvalID),
            let context = approvalContext(for: approvalID)
        else { return false }
        var effectiveAllowed = allowed
        let isWorkspaceApproval = context.approval.kind != .action
        if effectiveAllowed, !isWorkspaceApproval {
            leaseGates[context.thread.id]?.issueGrant()
            effectiveAllowed = leaseGates[context.thread.id]?.executeIrreversibleWrite() == true
        }
        let receipt = makeApprovalReceipt(
            id: approvalID,
            approval: context.approval,
            allowed: effectiveAllowed,
            isWorkspaceApproval: isWorkspaceApproval
        )

        if let confirm {
            approvalErrorsByID.removeValue(forKey: approvalID)
            resolvingApprovalIDs.insert(approvalID)
            let confirmed = await confirm(effectiveAllowed)
            guard confirmed else {
                rollbackPendingApproval(approvalID)
                approvalErrorsByID[approvalID] = String(localized: "Could not deliver decision. Try again.")
                return false
            }
            commitApprovalRemoval(
                approvalID,
                turnID: context.turn.id,
                threadID: context.thread.id,
                receipt: receipt
            )
            return true
        }

        let backend = backend(for: context.thread.hostDeviceID)
        if context.thread.hostDeviceID == nil {
            commitApprovalRemoval(
                approvalID,
                turnID: context.turn.id,
                threadID: context.thread.id,
                receipt: receipt
            )
        } else {
            approvalErrorsByID.removeValue(forKey: approvalID)
            resolvingApprovalIDs.insert(approvalID)
        }
        let delivered: Bool
        if isWorkspaceApproval {
            delivered = await backend.answerWorkspace(
                approvalID: approvalID, allowed: effectiveAllowed, chosenWorkspacePath: chosenWorkspacePath,
                hostDeviceID: context.thread.hostDeviceID)
        } else {
            delivered = await backend.answer(
                approvalID: approvalID, allowed: effectiveAllowed, hostDeviceID: context.thread.hostDeviceID)
        }
        if context.thread.hostDeviceID != nil, !delivered {
            rollbackPendingApproval(approvalID)
            approvalErrorsByID[approvalID] = String(localized: "Could not deliver decision. Try again.")
            return false
        }
        return delivered
    }

    /// Clears the in-flight marker on an unconfirmed remote approval so the user can retry.
    func rollbackPendingApproval(_ approvalID: UUID) {
        resolvingApprovalIDs.remove(approvalID)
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
        resolvingApprovalIDs.remove(approvalID)
        approvalErrorsByID.removeValue(forKey: approvalID)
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
    }

    // MARK: - Actions - Memory

    /// Finished turns asked in Space `spaceID` whose prompt or reply holds
    /// words of `query`, those holding the most first, then the newest. A
    /// turn with no Space, or another Space's, never matches.
    func finishedTurns(in spaceID: UUID, matching query: String, limit: Int) -> [BrowserAskTurn] {
        let words = Set(query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        guard !words.isEmpty, limit > 0 else { return [] }
        let scored = threads.flatMap(\.turns).compactMap { turn -> (turn: BrowserAskTurn, score: Int)? in
            guard turn.spaceID == spaceID, turn.state == .done else { return nil }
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
                    threads[thread].turns[turn].memoryReceipts[receipt].concealContent(remotePlaceholder: false)
                    changed = true
                }
            }
        }
        if changed { save() }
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

    /// The thread whose hand works in tab `tabID`, most recent first.
    func thread(
        boundToTab tabID: UUID,
        isSpaceLocked: (UUID) -> Bool,
        spaceIDForTab: (UUID) -> UUID? = { _ in nil }
    ) -> BrowserAskThread? {
        threads.first {
            $0.boundTabID == tabID
                && isThreadVisible($0, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        }
    }

    /// The person takes the page back from thread `id`'s hand: its running
    /// turn stops and nothing it asked to do stays allowed, as
    /// `OhmHandLeaseGate.userTakeOver()` proves, and the backend revokes
    /// the hand's grants before its next browser action.
    func takeOver(_ id: UUID) {
        guard let thread = thread(id) else { return }
        leaseGates[id]?.userTakeOver()
        let backend = backend(for: thread.hostDeviceID)
        Task { await backend.revokeLease(threadID: id, tabID: thread.boundTabID) }
        stop(id)
        update(id) { $0.leaseHeldByUser = true }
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
            await backend.restoreLease(threadID: id, tabID: thread.boundTabID)
            guard wasStopped, let self, let current = self.thread(id), !current.isRunning, !current.leaseHeldByUser
            else {
                return
            }
            send(
                String(localized: "I’m done with the page. Go on with the task from how it is now."), in: id,
                clearsPendingAttachments: false, continues: true)
        }
    }

    func togglePin(_ id: UUID) {
        update(id, touch: false) {
            $0.isPinned.toggle()
            if $0.isPinned { $0.settledAt = nil }
        }
    }

    /// Binds thread `id` to tab `tabID`, or to none, and to Space `spaceID`
    /// when given.
    func bindThread(_ id: UUID, toTab tabID: UUID?, spaceID: UUID? = nil) {
        update(id, touch: false) {
            $0.boundTabID = tabID
            if let spaceID { $0.spaceID = spaceID }
        }
    }

    // MARK: - Actions - Hosting

    /// Runs `prompt` from a paired device in this Mac's thread `sessionID`,
    /// starting it when new. Nil when this Mac doesn't run Ask or the folder
    /// the device named isn't one.
    func hostTurn(
        sessionID: UUID?, prompt: String, steer: Bool, workspacePath: String?, clearWorkspace: Bool,
        page: BrowserAskPageContext?, turnID: UUID? = nil,
        providerID: String? = nil, modelID: String? = nil, effortID: String? = nil,
        takenOutTabs: Set<UUID> = [], putBackTabs: Set<UUID> = []
    ) -> BrowserAskThread? {
        guard runsLocally else { return nil }
        if let workspacePath, !Self.isFolder(workspacePath) { return nil }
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
            thread.workspacePath = workspacePath
            threads.insert(thread, at: 0)
            id = thread.id
        }
        if clearWorkspace {
            setWorkspace(nil, for: id)
        } else if let workspacePath {
            setWorkspace(workspacePath, for: id)
        }
        changeTakenOut(of: id) { $0.tabIDs = $0.tabIDs.subtracting(putBackTabs).union(takenOutTabs) }
        if !steer, let turn = thread(id)?.runningTurn { stop(id, turn: turn.id) }
        send(prompt, in: id, page: page, turnID: turnID)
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
            hasAuthorizedSpaces(for: thread, page: nil)
        else { return }
        let request = ChatTitleRequest(
            sessionID: thread.remoteSessionID, prompt: turn.displayPrompt, reply: turn.reply,
            providerID: turn.providerID)
        let backend = backend(for: thread.hostDeviceID)
        titleTasks[id] = Task { [weak self] in
            let answer = await backend.title(for: request, hostDeviceID: thread.hostDeviceID)
            guard let self, self.titleTasks.removeValue(forKey: id) != nil,
                let title = answer.flatMap(ChatTitle.cleaned),
                let current = self.thread(id), self.hasAuthorizedSpaces(for: current, page: nil)
            else { return }
            self.update(id, touch: false) { $0.title = title }
        }
    }

    // MARK: - Actions - Events

    private func applyBufferedDeltas(text: String, reasoning: String, to turnID: UUID, in id: UUID) {
        guard thread(id)?.turns.first(where: { $0.id == turnID })?.state.isRunning == true else { return }
        setTurn(turnID, in: id) { turn in
            if !reasoning.isEmpty { turn.reasoning += reasoning }
            if !text.isEmpty { turn.reply += text }
        }
        if !reasoning.isEmpty { onTurnEvent?(id, turnID, .reasoningDelta(reasoning)) }
        if !text.isEmpty { onTurnEvent?(id, turnID, .textDelta(text)) }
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
                        narrationStart: narration.isEmpty ? nil : offset - narration.count)
                )
            }
        case .stepDetail(let callID, let detail, let kind, let intent):
            setTurn(turnID, in: id) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                if let detail, !detail.isEmpty {
                    turn.steps[index].detail = detail
                }
                if let kind {
                    turn.steps[index].kind = kind
                }
                if let intent { turn.steps[index].intent = intent }
            }
        case .previewTabs(let ids):
            let previous = previewTabIDs[id, default: []].filter { !ids.contains($0) }
            previewTabIDs[id] = Array((ids.sorted { $0.uuidString < $1.uuidString } + previous).prefix(6))
        case .stepFinished(let callID, let isError, let failure):
            setTurn(turnID, in: id) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == callID }) else { return }
                turn.steps[index].isFinished = true
                turn.steps[index].isError = isError
                turn.steps[index].failure = failure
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
                        id: UUID().uuidString, toolName: "vault_used", detail: use.sentence, isFinished: true))
            }
        case .approval(let approval):
            setTurn(turnID, in: id) { turn in
                if !turn.pendingApprovals.contains(where: { $0.id == approval.id }) {
                    turn.pendingApprovals.append(approval)
                }
            }
        case .approvalResolved(let approvalID):
            resolvingApprovalIDs.remove(approvalID)
            approvalErrorsByID.removeValue(forKey: approvalID)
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
                    resolvingApprovalIDs.remove(old.id)
                    approvalErrorsByID.removeValue(forKey: old.id)
                }
                turn.pendingApprovals = approvals
            }
        case .actionReceiptsSynced(let receipts):
            setTurn(turnID, in: id) { $0.actionReceipts = receipts }
        case .workspacePathSynced(let path):
            update(id, touch: false) { $0.workspacePath = path }
        case .workspaceBound(let path, let created):
            update(id, touch: false) { $0.workspacePath = path }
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
            setTurn(turnID, in: id) {
                if let text, !text.isEmpty { $0.reply = text }
                $0.state = .done
                $0.finishedAt = Date()
                Self.clearApprovals(of: &$0, clearing: &resolvingApprovalIDs, errors: &approvalErrorsByID)
                Self.settleUnfinishedSteps(of: &$0, as: .completed)
            }
            markUnreadIfUnseen(id)
        case .failed(let message):
            setTurn(turnID, in: id) {
                $0.state = .failed(message)
                $0.finishedAt = Date()
                Self.clearApprovals(of: &$0, clearing: &resolvingApprovalIDs, errors: &approvalErrorsByID)
                Self.settleUnfinishedSteps(of: &$0, as: .failed)
            }
            if thread(id)?.turns.last?.id == turnID { pauseQueue(in: id) }
            markUnreadIfUnseen(id)
        case .stopped:
            setTurn(turnID, in: id) {
                $0.state = .stopped
                $0.finishedAt = Date()
                Self.clearApprovals(of: &$0, clearing: &resolvingApprovalIDs, errors: &approvalErrorsByID)
                Self.settleUnfinishedSteps(of: &$0, as: .interrupted)
            }
            if thread(id)?.turns.last?.id == turnID { pauseQueue(in: id) }
        }
        onTurnEvent?(id, turnID, event)
    }

    /// Closes a turn whose events ended without saying how it went.
    private func finish(_ turnID: UUID, in id: UUID) {
        running[turnID] = nil
        closeTabsWhenIdle(of: id)
        var completedImplicitly = false
        var turnState: BrowserAskTurnState?
        setTurn(turnID, in: id) { turn in
            if turn.state.isRunning {
                turn.state = .done
                turn.finishedAt = Date()
                Self.clearApprovals(of: &turn, clearing: &resolvingApprovalIDs, errors: &approvalErrorsByID)
                Self.settleUnfinishedSteps(of: &turn, as: .completed)
                completedImplicitly = true
            }
            turnState = turn.state
        }
        if turnState == .done { writeTitle(for: id, after: turnID) }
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
            if outcome.isError {
                turn.steps[index].isError = true
            }
            if let wasInterrupted = outcome.wasInterrupted {
                turn.steps[index].wasInterrupted = wasInterrupted
            }
        }
    }

    private static func clearApprovals(
        of turn: inout BrowserAskTurn, clearing inFlight: inout Set<UUID>, errors: inout [UUID: String]
    ) {
        for approval in turn.pendingApprovals {
            inFlight.remove(approval.id)
            errors.removeValue(forKey: approval.id)
        }
        turn.approval = nil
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
    private func update(_ id: UUID, touch: Bool = true, _ change: (inout BrowserAskThread) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[index])
        if touch {
            threads[index].updatedAt = Date()
            if index != 0 { threads.insert(threads.remove(at: index), at: 0) }
        }
        save()
    }

    private func setTurn(_ turnID: UUID, in id: UUID, _ change: (inout BrowserAskTurn) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }),
            let turn = threads[index].turns.firstIndex(where: { $0.id == turnID })
        else { return }
        change(&threads[index].turns[turn])
    }

    private func save() {
        archive.write(threads.map(\.archived))
    }

    private func initialModelTitle(providerID: String?, modelID: String?, hostDeviceID: UUID? = nil) -> String? {
        let provider = provider(providerID, for: hostDeviceID)
        let model = provider?.models.first { $0.id == modelID } ?? provider?.defaultModel
        return model?.title
    }

    private static func isFolder(_ path: String) -> Bool {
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
}
