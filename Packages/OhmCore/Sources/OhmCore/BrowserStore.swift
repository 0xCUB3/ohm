import Foundation
import Observation

/// A list in the sidebar a tab can be dragged into.
public enum TabSection: Sendable, Hashable {
    case pinned
    case folder(UUID)
    case loose
}

public enum CommandBarScope: Sendable, Hashable {
    case all
    case tabs
    case history
    case commands
}

/// Main-actor source of truth for the browser UI. Pure rules live in `LinkRouter`, `CleanURL`,
/// and `EngineRouter`. This class applies them to state and persists it through `OhmStorage`.
@MainActor
@Observable
public final class BrowserStore {
    public var profiles: [BrowserProfile]
    public var spaces: [BrowserSpace]
    public var tabs: [BrowserTab]
    public var folders: [TabFolder]
    public var laterItems: [LaterItem]
    public var history: [HistoryEntry]
    public var sitePolicies: [SitePolicy]
    public var routeRules: [RouteRule]
    public var activeSpaceID: UUID
    public var activeTabIDBySpace: [UUID: UUID]
    public var splitSessionBySpace: [UUID: SplitSession]
    public var peekURL: URL?
    public var layoutMode: LayoutMode
    public var shortcutPreset: ShortcutPreset
    public var isAskPanelOpen: Bool
    /// Global Ask defaults. Read `askModel` and `trustDialMode`, which honor the active Space's overrides.
    public var defaultTrustDialMode: TrustDialMode
    public var modelTier: ModelTier
    public var defaultAskModel: AskModelSelection
    public var keepOnThisMac: Bool
    /// Danger-zone Settings-only opt-in: lets Automatic mode complete checkouts/purchases without pausing. Always off in Private Spaces.
    public var allowUnattendedPurchases: Bool
    /// Per-provider overrides (enable/disable, custom binary path, custom ACP commands, model visibility/favorites).
    public var providerConfigs: [String: HarnessProviderConfig]
    /// Persisted paired device identities & host-local scopes (zero remote tab titles or stale approvals saved to disk).
    public var linkedDevices: [LinkedDevice]
    /// Ephemeral live state per linked device (never persisted in snapshots).
    public var deviceLiveStates: [UUID: DeviceLiveState]
    /// Explicit opt-in for Mac hosting ("Let my devices reach this Mac"). Always false by default (State 0 = 0 sockets).
    public var allowRemoteHosting: Bool
    /// Selected remote execution target for Ask (nil = This Mac / local device).
    public var selectedAskDeviceID: UUID?
    /// Expands Ask seamlessly from the right sidebar into the full editorial chat canvas (same live thread).
    public var isAskExpanded: Bool
    /// When true, Ask runs as a clean general chat without automatically attaching the active web page.
    public var isGeneralChatMode: Bool
    /// Living Routines bound to non-private Spaces (zero timers in State 0 when empty or all paused).
    public var routines: [OhmRoutine]
    public var remoteDevices: [RemoteDeviceState]
    public var askMessages: [AskMessage]
    public var actionTimeline: [ActionTimelineEntry]
    public var watchedURLs: Set<String>
    /// Live watch badge summary per normalized URL (e.g. "$412 ↓38", "failing → passing", or honest stale state).
    public var watchBadgesByURL: [String: TabWatchBadge]
    /// Implicit page visit snapshots for "Since You Left" washes & reading hairlines (never populated for Private Spaces).
    public var pageVisitMemory: PageVisitMemoryStore
    /// Shared undo timeline covering both human and agent reversible actions (`⌘Z`).
    public var undoLedger: AgentUndoLedger
    /// Repeated host actions promoted quietly into `⌘L` site verbs (never populated for Private Spaces).
    public var siteVerbTracker: SiteVerbTracker
    public var livePageBudget: LivePageBudget
    public var privateSpaceGate: PrivateSpaceGate
    public var approvalWorkflows: [UUID: ApprovalWorkflow]
    public var enginePolicyGuard: EnginePolicyGuard
    public var lastHUDMessage: String?
    public var showOnboardingSheet: Bool
    public var showDoctorSheet: Bool
    /// When the last `closeTab` happened, for the quick `⌘Z` reopen. Cleared once that reopen fires.
    public private(set) var lastClosedTabAt: Date?

    @ObservationIgnored private var recentlyClosed: [BrowserTab] = []
    @ObservationIgnored private let storage: OhmStorage?
    @ObservationIgnored private let allowSampleRemoteDevices: Bool
    /// What `history_entries` holds, so a save writes only changed rows. nil until this store has
    /// loaded or saved, which makes the next save replace the table outright.
    @ObservationIgnored private var persistedHistory: PersistedHistory?
    private static let snapshotKey = "browser-state"
    private static let recentlyClosedLimit = 20

    public static let sampleDeviceIDs: Set<UUID> = [sampleMacBookProID, sampleMacMiniID]

    /// A fresh install: one profile and one Personal Space holding a blank tab. `privateWindow` swaps that Space for an
    /// unlocked Private one (a Mac Private window); `profile` lets a new window share its opener's sign-ins. Pass
    /// `storage` to persist and call `loadState()` to restore a prior session, or use `sample()` for demo captures.
    public init(
        storage: OhmStorage? = nil,
        includeSampleRemoteDevices: Bool = false,
        profile: BrowserProfile = BrowserProfile(name: "Default"),
        privateWindow: Bool = false
    ) {
        self.storage = storage
        self.allowSampleRemoteDevices = includeSampleRemoteDevices
        let space = privateWindow ? BrowserSpace.makePrivate(profileID: profile.id, isLocked: false) : .personal(profileID: profile.id)
        let blank = BrowserTab(spaceID: space.id, title: "New Tab", urlString: "about:blank")
        profiles = [profile]
        spaces = [space]
        tabs = [blank]
        folders = []
        laterItems = []
        history = []
        sitePolicies = []
        routeRules = []
        activeSpaceID = space.id
        activeTabIDBySpace = [space.id: blank.id]
        splitSessionBySpace = [:]
        peekURL = nil
        layoutMode = .sidebar
        shortcutPreset = .safari
        isAskPanelOpen = false
        defaultTrustDialMode = .ask
        modelTier = .auto
        defaultAskModel = .auto
        keepOnThisMac = true
        allowUnattendedPurchases = false
        providerConfigs = [:]
        linkedDevices = []
        deviceLiveStates = [:]
        allowRemoteHosting = false
        selectedAskDeviceID = nil
        isAskExpanded = false
        isGeneralChatMode = false
        routines = []
        remoteDevices = includeSampleRemoteDevices ? Self.sampleRemoteDevices : []
        askMessages = []
        actionTimeline = []
        watchedURLs = []
        watchBadgesByURL = [:]
        pageVisitMemory = PageVisitMemoryStore()
        undoLedger = AgentUndoLedger()
        siteVerbTracker = SiteVerbTracker()
        livePageBudget = LivePageBudget(maxLivePages: 6)
        privateSpaceGate = PrivateSpaceGate()
        approvalWorkflows = [:]
        enginePolicyGuard = EnginePolicyGuard()
        lastHUDMessage = nil
        showOnboardingSheet = false
        showDoctorSheet = false
        lastClosedTabAt = nil
        selectSpace(space.id)
        syncLivePageBudget()
    }

    /// The demo seed captures and tests use: Personal (pinned Example Domain, Hacker News), Work (Reading folder,
    /// favorite, Later item, history, Slack route) and a locked Private Space.
    public static func sample(storage: OhmStorage? = nil, includeSampleRemoteDevices: Bool = false) -> BrowserStore {
        let store = BrowserStore(storage: storage, includeSampleRemoteDevices: includeSampleRemoteDevices)
        store.loadSampleSeed()
        return store
    }

    private func loadSampleSeed() {
        let profile = profiles[0]
        let personal = BrowserSpace(profileID: profile.id, name: "Personal", symbolName: "person", tint: .cobalt)
        let work = BrowserSpace(
            profileID: profile.id, name: "Work", symbolName: "briefcase", tint: .sage,
            kind: .project, gitBranch: "main", devPort: 5173
        )
        let privateSpace = BrowserSpace.makePrivate(profileID: profile.id, isLocked: true)
        let folder = TabFolder(spaceID: work.id, name: "Reading")

        let example = BrowserTab(spaceID: personal.id, kind: .pinned, title: "Example Domain", urlString: "https://example.com")
        let hackerNews = BrowserTab(spaceID: personal.id, title: "Hacker News", urlString: "https://news.ycombinator.com")
        let webkit = BrowserTab(
            spaceID: work.id, kind: .folder, parentFolderID: folder.id,
            title: "WebKit", urlString: "https://webkit.org", faviconSymbol: "safari"
        )
        let swift = BrowserTab(spaceID: work.id, kind: .favorite, title: "Swift.org", urlString: "https://swift.org")

        spaces = [personal, work, privateSpace]
        tabs = [example, hackerNews, webkit, swift]
        folders = [folder]
        laterItems = [
            LaterItem(
                urlString: "https://swift.org/blog", title: "Swift blog", spaceID: work.id,
                excerpt: "Release notes and language updates."
            )
        ]
        history = [
            HistoryEntry(urlString: "https://swift.org/documentation", title: "Swift docs", etld1: "swift.org", spaceID: work.id, visitCount: 2),
            HistoryEntry(urlString: "https://webkit.org/blog", title: "WebKit blog", etld1: "webkit.org", spaceID: work.id, visitCount: 1),
            HistoryEntry(urlString: "https://example.com", title: "Example Domain", etld1: "example.com", spaceID: personal.id, visitCount: 4)
        ]
        sitePolicies = [SitePolicy(profileID: profile.id, etld1: "webkit.org", zoomLevel: 1.1)]
        routeRules = [RouteRule(sourceBundleID: "com.tinyspeck.slackmacgap", spaceID: work.id, isCorrection: false)]
        activeTabIDBySpace = [personal.id: hackerNews.id, work.id: webkit.id]
        selectSpace(personal.id)
        syncLivePageBudget()
    }

    // MARK: - Derived state

    public var activeSpace: BrowserSpace? { spaces.first { $0.id == activeSpaceID } }

    /// The Ask model in effect: the active Space's own pick when it has one, else the global default. Setting it
    /// updates whichever of the two is in effect, so every Ask control edits what the Space actually uses.
    public var askModel: AskModelSelection {
        get { activeSpace?.askModel ?? defaultAskModel }
        set {
            if let index = spaces.firstIndex(where: { $0.id == activeSpaceID && $0.askModel != nil }) {
                spaces[index].askModel = newValue
            } else {
                defaultAskModel = newValue
            }
        }
    }

    /// The trust dial in effect, resolved the same way as `askModel`.
    public var trustDialMode: TrustDialMode {
        get { activeSpace?.trustDialMode ?? defaultTrustDialMode }
        set {
            if let index = spaces.firstIndex(where: { $0.id == activeSpaceID && $0.trustDialMode != nil }) {
                spaces[index].trustDialMode = newValue
            } else {
                defaultTrustDialMode = newValue
            }
        }
    }

    /// Resolves the trust dial for a specific Space (falling back to `defaultTrustDialMode`),
    /// never consulting `activeSpace` when a caller passes an explicit Space ID.
    public func trustDialMode(forSpace spaceID: UUID?) -> TrustDialMode {
        spaceID.flatMap { space($0)?.trustDialMode } ?? defaultTrustDialMode
    }

    // MARK: - Provider configuration

    public func providerConfig(for id: String) -> HarnessProviderConfig {
        let canonical = HarnessProviderDescriptor.canonicalID(for: id)
        return providerConfigs[canonical] ?? HarnessProviderConfig(id: canonical)
    }

    public func isProviderEnabled(_ id: String) -> Bool {
        providerConfig(for: id).isEnabled
    }

    public func updateProviderConfig(_ config: HarnessProviderConfig) {
        let canonical = config.isCustom ? config.id : HarnessProviderDescriptor.canonicalID(for: config.id)
        var normalized = config
        normalized.id = canonical
        if normalized.isDefault {
            providerConfigs.removeValue(forKey: canonical)
        } else {
            providerConfigs[canonical] = normalized
        }
    }

    public func setProviderEnabled(_ id: String, enabled: Bool) {
        var config = providerConfig(for: id)
        config.isEnabled = enabled
        updateProviderConfig(config)
    }

    public func resetProviderConfig(_ id: String) {
        let canonical = HarnessProviderDescriptor.canonicalID(for: id)
        if providerConfigs[canonical]?.isCustom == true {
            providerConfigs.removeValue(forKey: canonical)
        } else {
            providerConfigs.removeValue(forKey: canonical)
        }
    }

    public func removeCustomProvider(_ id: String) {
        if providerConfigs[id]?.isCustom == true {
            providerConfigs.removeValue(forKey: id)
        }
    }

    public var customProviderConfigs: [HarnessProviderConfig] {
        providerConfigs.values
            .filter(\.isCustom)
            .sorted { ($0.displayNameOverride ?? $0.id).localizedCaseInsensitiveCompare($1.displayNameOverride ?? $1.id) == .orderedAscending }
    }

    // MARK: - Multi-Device Linking (Persisted Identity + Ephemeral Live State)

    /// Adds or updates a paired peer identity (host-local grant, never synced across devices).
    public func linkDevice(_ device: LinkedDevice) {
        if let idx = linkedDevices.firstIndex(where: { $0.id == device.id || (!$0.publicKeyFingerprint.isEmpty && $0.publicKeyFingerprint == device.publicKeyFingerprint) }) {
            linkedDevices[idx] = device
        } else {
            linkedDevices.append(device)
        }
        syncRemoteDeviceProjection(for: device.id)
    }

    public func updateDeviceScope(deviceID: UUID, scope: DeviceLinkScope) {
        guard let idx = linkedDevices.firstIndex(where: { $0.id == deviceID }) else { return }
        linkedDevices[idx].grantedScope = scope
    }

    /// Instantly revokes a linked peer locally, dropping its key, routes, live state, and Ask target selection.
    public func revokeDevice(id: UUID) {
        linkedDevices.removeAll { $0.id == id }
        deviceLiveStates.removeValue(forKey: id)
        remoteDevices.removeAll { $0.id == id }
        if selectedAskDeviceID == id {
            selectedAskDeviceID = nil
        }
    }

    public func applyDeviceLiveState(_ live: DeviceLiveState, for deviceID: UUID) {
        deviceLiveStates[deviceID] = live
        if let idx = linkedDevices.firstIndex(where: { $0.id == deviceID }), live.reachability == .nearby || live.reachability == .away {
            linkedDevices[idx].lastSeenAt = live.updatedAt
        }
        syncRemoteDeviceProjection(for: deviceID)
    }

    /// Opens a tab shared from a linked peer. Structurally refuses Private Spaces and non-http(s) URLs.
    @discardableResult
    public func receiveSharedTab(urlString: String, title: String?, fromDeviceName: String) -> BrowserTab? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        let targetSpaceID = LinkBrowserView(store: self).activeRegularSpaceID()
        guard let targetSpaceID else { return nil }
        if space(activeSpaceID)?.kind == .private {
            selectSpace(targetSpaceID)
        }
        let tab = openTab(url: url, title: title, space: targetSpaceID)
        recordTabProvenance(tabID: tab.id, originTabID: nil, whyOpened: "From \(fromDeviceName)")
        return self.tab(tab.id) ?? tab
    }

    // MARK: - Living Routines

    /// Creates or updates a Living Routine. Refuses Private Spaces structurally.
    @discardableResult
    public func upsertRoutine(_ routine: OhmRoutine) -> OhmRoutine? {
        guard space(routine.spaceID)?.kind != .private,
              !routine.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        var sanitized = routine
        if sanitized.title.isEmpty {
            sanitized.title = RoutinePromptParser.deriveTitle(from: sanitized.prompt)
        }
        if let idx = routines.firstIndex(where: { $0.id == sanitized.id }) {
            routines[idx] = sanitized
        } else {
            routines.insert(sanitized, at: 0)
        }
        return sanitized
    }

    public func toggleRoutine(id: UUID, enabled: Bool) {
        guard let idx = routines.firstIndex(where: { $0.id == id }) else { return }
        routines[idx].isEnabled = enabled
        if enabled {
            routines[idx].consecutiveFailures = 0
            if routines[idx].lastStatus == .pausedAfterFailures {
                routines[idx].lastStatus = .idle
            }
        }
    }

    public func deleteRoutine(id: UUID) {
        routines.removeAll { $0.id == id }
    }

    public func markRoutineRead(id: UUID) {
        guard let idx = routines.firstIndex(where: { $0.id == id }) else { return }
        routines[idx].hasUnreadResult = false
    }

    public func markRoutineStatus(id: UUID, status: RoutineRunStatus) {
        guard let idx = routines.firstIndex(where: { $0.id == id }) else { return }
        routines[idx].lastStatus = status
    }

    /// Records the outcome of a routine execution through `RoutineGate` (including 3-failure auto-pause).
    public func recordRoutineOutcome(
        id: UUID,
        status: RoutineRunStatus,
        summary: String,
        changed: Bool,
        durationMs: Int,
        contentHash: String? = nil,
        now: Date = Date()
    ) {
        guard let idx = routines.firstIndex(where: { $0.id == id }) else { return }
        var routine = routines[idx]
        var gate = RoutineGate()
        gate.configureRoutine(enabled: routine.isEnabled, requiresChangeGate: routine.schedule.requiresChangeGate)
        gate.consecutiveFailures = routine.consecutiveFailures
        let succeeded = (status == .succeeded || status == .skippedNoChange)
        gate.finishRun(succeeded: succeeded)

        routine.consecutiveFailures = gate.consecutiveFailures
        routine.lastRunAt = now
        if let contentHash { routine.lastContentHash = contentHash }
        let finalStatus: RoutineRunStatus = (!succeeded && !gate.routineEnabled) ? .pausedAfterFailures : status
        if finalStatus == .pausedAfterFailures {
            routine.isEnabled = false
        }
        routine.lastStatus = finalStatus
        routine.lastSummary = summary
        if status == .succeeded {
            routine.hasUnreadResult = true
        }
        let record = RoutineRunRecord(
            startedAt: now,
            status: finalStatus,
            summary: summary,
            changed: changed,
            durationMs: durationMs
        )
        routine.recentRuns.insert(record, at: 0)
        if routine.recentRuns.count > OhmRoutine.maxStoredRuns {
            routine.recentRuns = Array(routine.recentRuns.prefix(OhmRoutine.maxStoredRuns))
        }
        routines[idx] = routine
    }

    public var unreadRoutineCount: Int {
        guard activeSpace?.kind != .private else { return 0 }
        return routines.filter { $0.spaceID == activeSpaceID && $0.hasUnreadResult }.count
    }

    private func syncRemoteDeviceProjection(for deviceID: UUID) {
        guard let linked = linkedDevices.first(where: { $0.id == deviceID }) else { return }
        let live = deviceLiveStates[deviceID] ?? DeviceLiveState()
        let linkQuality: RemoteLinkQuality = {
            switch live.reachability {
            case .nearby: return .lan
            case .away: return .tailnet
            case .asleep, .unreachable: return .asleep
            }
        }()
        var groupedSpaces: [String: [BrowserTab]] = [:]
        let fallbackSpaceID = LinkBrowserView(store: self).activeRegularSpaceID() ?? activeSpaceID
        for st in live.shareableTabs {
            let tab = BrowserTab(id: st.id, spaceID: fallbackSpaceID, title: st.title, urlString: st.urlString, lastActiveAt: st.lastActiveAt)
            groupedSpaces[st.spaceName, default: []].append(tab)
        }
        let projected = RemoteDeviceState(
            id: linked.id,
            name: linked.name,
            modelSymbol: linked.kind.symbolName,
            linkQuality: linkQuality,
            memoryFootprintMB: live.memoryFootprintMB,
            reclaimableMB: live.reclaimableMB,
            pendingApprovals: live.pendingApprovals,
            agents: live.runningAgents,
            previewPorts: live.previewPorts,
            spaces: groupedSpaces
        )
        if let idx = remoteDevices.firstIndex(where: { $0.id == deviceID }) {
            remoteDevices[idx] = projected
        } else {
            remoteDevices.append(projected)
        }
    }

    // MARK: - Tab Provenance, Trails & Live Watch Badges

    /// Records invisible provenance for a tab (search query or opener link) without altering sidebar layout.
    /// Sanitizes email addresses and unread counters from `whyOpened`.
    public func recordTabProvenance(tabID: UUID, originTabID: UUID?, whyOpened: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }),
              space(tabs[index].spaceID)?.kind != .private else { return }
        if let originTabID, originTabID != tabID,
           let origin = tabs.first(where: { $0.id == originTabID && $0.spaceID == tabs[index].spaceID }) {
            tabs[index].originTabID = originTabID
            let root = origin.trailRootID ?? origin.id
            tabs[index].trailRootID = root
            if let originIdx = tabs.firstIndex(where: { $0.id == origin.id }), tabs[originIdx].trailRootID == nil {
                tabs[originIdx].trailRootID = root
            }
        }
        if let rawWhy = whyOpened {
            let cleaned = Self.sanitizeWhyOpened(rawWhy)
            if !cleaned.isEmpty {
                tabs[index].whyOpened = cleaned
            }
        }
    }

    /// Clears a tab's provenance when the user navigates it to an unrelated destination.
    public func clearTabProvenance(tabID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[index].originTabID = nil
        tabs[index].trailRootID = nil
        tabs[index].whyOpened = nil
    }

    private static func sanitizeWhyOpened(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip email addresses and unread counts like "(1,234)" so PII isn't stored in tab provenance.
        s = s.replacingOccurrences(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\(\d[\d,]*\)\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+[–—-]\s*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(96))
    }

    /// Returns every active non-archived tab in the same invisible click trail as `tabID`.
    public func trailTabs(for tabID: UUID) -> [BrowserTab] {
        guard let target = tabs.first(where: { $0.id == tabID && $0.archivedAt == nil }) else { return [] }
        let rootID = target.trailRootID ?? target.id
        let members = tabs.filter {
            $0.archivedAt == nil && $0.spaceID == target.spaceID && ($0.trailRootID == rootID || $0.id == rootID)
        }
        return members.count >= 2 ? members : []
    }

    /// Returns tabs in `tabID`'s trail that are safe to archive (reuses `archiveEligible`, protecting pinned,
    /// favorite, dirty-form, active-media, split, and pinned hub roots).
    public func archivableTrailTabs(for tabID: UUID, now: Date = Date()) -> [BrowserTab] {
        let trail = trailTabs(for: tabID)
        guard trail.count >= 2 else { return [] }
        return trail.filter { archiveEligible($0, now: now, threshold: 0) }
    }

    /// Archives safe trail tabs in `tabID`'s browsing trail, hibernating them and pushing them onto `recentlyClosed`
    /// so `⌘⇧T` can immediately reopen them. Returns the archived tab IDs so callers can release live pages.
    @discardableResult
    public func archiveTrail(for tabID: UUID, now: Date = Date()) -> [UUID] {
        let candidates = archivableTrailTabs(for: tabID, now: now)
        guard !candidates.isEmpty else { return [] }
        let ids = Set(candidates.map(\.id))
        let spaceID = candidates[0].spaceID
        for idx in tabs.indices where ids.contains(tabs[idx].id) {
            let archivedTab = tabs[idx]
            tabs[idx].archivedAt = now
            tabs[idx].isHibernated = true
            recentlyClosed.insert(archivedTab, at: 0)
        }
        if recentlyClosed.count > 25 {
            recentlyClosed.removeLast(recentlyClosed.count - 25)
        }
        if let activeID = activeTabIDBySpace[spaceID], ids.contains(activeID) {
            repairActiveTab(in: spaceID)
        }
        syncLivePageBudget()
        return candidates.map(\.id)
    }

    public func watchBadge(for urlString: String) -> TabWatchBadge? {
        if let direct = watchBadgesByURL[urlString] { return direct }
        if let normalized = PageVisitMemoryStore.normalizeURL(urlString) {
            return watchBadgesByURL[normalized]
        }
        return nil
    }

    public func setWatchBadge(_ badge: TabWatchBadge?, for urlString: String) {
        let key = PageVisitMemoryStore.normalizeURL(urlString) ?? urlString
        if let badge {
            watchBadgesByURL[key] = badge
        } else {
            watchBadgesByURL.removeValue(forKey: key)
            watchBadgesByURL.removeValue(forKey: urlString)
        }
    }

    /// Gives a regular Space its own Ask model and trust, or nil to follow the defaults again.
    @discardableResult
    public func setAskOverrides(model: AskModelSelection?, trust: TrustDialMode?, for id: UUID) -> Bool {
        guard let index = spaces.firstIndex(where: { $0.id == id && $0.kind != .private }),
              spaces[index].askModel != model || spaces[index].trustDialMode != trust else { return false }
        spaces[index].askModel = model
        spaces[index].trustDialMode = trust
        return true
    }

    public var activeTab: BrowserTab? {
        activeTabIDBySpace[activeSpaceID].flatMap { id in tabs.first { $0.id == id } }
    }

    public func tab(_ id: UUID) -> BrowserTab? { tabs.first { $0.id == id } }

    public func space(_ id: UUID) -> BrowserSpace? { spaces.first { $0.id == id } }

    private func isPrivate(_ spaceID: UUID) -> Bool { space(spaceID)?.kind == .private }

    // MARK: - Tabs

    @discardableResult
    public func openTab(
        url: URL,
        title: String? = nil,
        space spaceID: UUID? = nil,
        openedBy: TabOpenSource = .user,
        sourceBundleID: String? = nil,
        now: Date = Date()
    ) -> BrowserTab {
        let target = spaceID ?? activeSpaceID
        let tab = BrowserTab(
            spaceID: target,
            title: title ?? url.host ?? url.absoluteString,
            urlString: url.absoluteString,
            homeURLString: url.absoluteString,
            engine: EngineRouter.engine(for: url, sitePolicy: sitePolicy(for: url, spaceID: target), requiresChromiumCapability: false),
            openedBy: openedBy,
            sourceBundleID: sourceBundleID,
            openedAt: now,
            lastActiveAt: now
        )
        tabs.append(tab)
        // The new tab takes focus, so it leaves any split instead of opening hidden behind the pair.
        updateSplit(in: target) { $0.select(selected: $1.handle(tab.id)) }
        selectSpace(target)
        syncLivePageBudget()
        return tab
    }

    /// Cleans the URL, then routes it to a Space. Private Spaces are never the fallback;
    /// if every existing Space is `.private`, creates and selects a fresh `.everyday` Space.
    @discardableResult
    public func openExternal(url: URL, sourceBundleID: String?, now: Date = Date()) -> BrowserTab {
        let cleaned = CleanURL.clean(url).url
        let fallback = spaces.first(where: { $0.kind != .private })?.id ?? addSpace(name: "Personal", symbolName: "person").id
        let target = LinkRouter.targetSpaceID(
            for: cleaned, sourceBundleID: sourceBundleID, spaces: spaces, rules: routeRules,
            history: history, fallbackSpaceID: fallback, now: now
        )
        let resolvedTarget = space(target)?.kind == .private ? fallback : target
        if space(activeSpaceID)?.kind == .private {
            selectSpace(resolvedTarget)
        }
        return openTab(url: cleaned, space: resolvedTarget, openedBy: .external, sourceBundleID: sourceBundleID, now: now)
    }

    /// Closes a tab. Closing a split pane focuses the other pane; otherwise the strip's neighbor takes focus.
    public func closeTab(_ id: UUID, now: Date = Date()) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        detachTab(id, from: tabs[index].spaceID) {
            recentlyClosed.append(tabs.remove(at: index))
        }
        if recentlyClosed.count > Self.recentlyClosedLimit {
            recentlyClosed.removeFirst(recentlyClosed.count - Self.recentlyClosedLimit)
        }
        lastClosedTabAt = now
        syncLivePageBudget()
    }

    /// Closes all non-pinned unarchived tabs ordered below `id` in the same Space.
    @discardableResult
    public func closeTabsBelow(_ id: UUID) -> Int {
        guard let anchor = tab(id) else { return 0 }
        let spaceID = anchor.spaceID
        let unpinned = tabs.filter { $0.spaceID == spaceID && $0.archivedAt == nil && $0.kind != .pinned && $0.kind != .favorite }
        guard let anchorIndex = unpinned.firstIndex(where: { $0.id == id }) else { return 0 }
        let toClose = unpinned.dropFirst(anchorIndex + 1).map(\.id)
        guard !toClose.isEmpty else { return 0 }
        for targetID in toClose {
            closeTab(targetID)
        }
        return toClose.count
    }

    /// Most recently active visible tabs in a Space (used by Ctrl+Tab MRU switcher).
    public func recentVisibleTabs(in spaceID: UUID? = nil, limit: Int = 5) -> [BrowserTab] {
        let targetSpace = spaceID ?? activeSpaceID
        return tabs
            .filter { $0.spaceID == targetSpace && $0.archivedAt == nil }
            .sorted { lhs, rhs in
                if lhs.lastActiveAt != rhs.lastActiveAt { return lhs.lastActiveAt > rhs.lastActiveAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .prefix(max(1, limit))
            .map { $0 }
    }

    /// Reopens the most recently closed tab whose Space is unlocked, so a locked Private Space never reveals one.
    @discardableResult
    public func reopenLastClosedTab() -> BrowserTab? {
        guard let index = recentlyClosed.lastIndex(where: { space($0.spaceID)?.isLocked != true }) else { return nil }
        var restored = recentlyClosed.remove(at: index)
        restored.openedBy = .restore
        if !spaces.contains(where: { $0.id == restored.spaceID }) { restored.spaceID = activeSpaceID }
        tabs.append(restored)
        repairFolderMembership()
        updateSplit(in: restored.spaceID) { $0.select(selected: $1.handle(restored.id)) }
        selectSpace(restored.spaceID)
        syncLivePageBudget()
        return tab(restored.id)
    }

    /// The quick `⌘Z` after closing a tab: reopens it only when it was the last tab closed, within `seconds`, and its
    /// Space is unlocked. Fires once per close, so a later `⌘Z` falls through to ordinary undo.
    @discardableResult
    public func reopenLastClosedTabIfRecent(within seconds: TimeInterval = 8, now: Date = Date()) -> BrowserTab? {
        guard let closedAt = lastClosedTabAt, now >= closedAt, now.timeIntervalSince(closedAt) <= seconds,
              let last = recentlyClosed.last, space(last.spaceID)?.isLocked != true else { return nil }
        lastClosedTabAt = nil
        return reopenLastClosedTab()
    }

    public func recentlyClosedTabs(inSpace spaceID: UUID? = nil, limit: Int = 9) -> [BrowserTab] {
        let filtered = recentlyClosed.reversed().filter { tab in
            guard tab.urlString != "about:blank", space(tab.spaceID)?.isLocked != true else { return false }
            if let spaceID { return tab.spaceID == spaceID }
            return true
        }
        return Array(filtered.prefix(limit))
    }

    public func clearRecentlyClosed(inSpace spaceID: UUID? = nil) {
        if let spaceID {
            recentlyClosed.removeAll { $0.spaceID == spaceID }
        } else {
            recentlyClosed.removeAll()
        }
        if recentlyClosed.isEmpty { lastClosedTabAt = nil }
    }

    public func selectTab(_ id: UUID, now: Date = Date()) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].archivedAt = nil
        tabs[index].isHibernated = false
        tabs[index].lastActiveAt = now
        let spaceID = tabs[index].spaceID
        let switching = activeSpaceID != spaceID || activeTabIDBySpace[spaceID] != id
        // Selecting outside the split pair leaves split view, so the address bar and panes agree.
        updateSplit(in: spaceID) { $0.select(selected: $1.handle(id)) }
        if switching { selectSpace(spaceID) }
        syncLivePageBudget()
    }

    /// The one place the active Space changes (tab selection and opening route here too), so
    /// `PrivateSpaceGate` always describes the Space on screen and every switch closes the peek.
    public func selectSpace(_ id: UUID) {
        guard let target = space(id) else { return }
        activeSpaceID = id
        privateSpaceGate.selectSpace(privateSpace: target.kind == .private)
        if target.kind == .private && !target.isLocked {
            privateSpaceGate.authenticateUnlock()
        }
        syncPeekWithGate()
    }

    /// Longest Space name kept, so a pasted paragraph cannot blow out the sidebar header or Spaces menu.
    public static let maxSpaceNameLength = 60

    /// Spaces the user may rename or delete: present, not Private, and not locked.
    private func editableSpaceIndex(_ id: UUID) -> Int? {
        spaces.firstIndex { $0.id == id && $0.kind != .private && !$0.isLocked }
    }

    /// Renames a Space. Blank or unchanged names, missing Spaces, Private Spaces, and locked Spaces are refused.
    @discardableResult
    public func renameSpace(_ id: UUID, name: String) -> Bool {
        guard let name = Self.trimmedName(name, max: Self.maxSpaceNameLength), let index = editableSpaceIndex(id),
              spaces[index].name != name else { return false }
        spaces[index].name = name
        return true
    }

    /// Deletes a Space with its tabs, folders, Later items, routing rules, and history. Missing, Private, and
    /// locked Spaces are refused, as is the last regular Space. Deleting the active Space selects the nearest
    /// remaining regular Space.
    @discardableResult
    public func deleteSpace(_ id: UUID) -> Bool {
        guard let index = editableSpaceIndex(id), spaces.contains(where: { $0.id != id && $0.kind != .private }) else { return false }
        if activeSpaceID == id {
            let fallback = spaces.indices
                .filter { $0 != index && spaces[$0].kind != .private }
                .min { abs($0 - index) < abs($1 - index) }
            if let fallback { selectSpace(spaces[fallback].id) }
        }
        spaces.remove(at: index)
        tabs.removeAll { $0.spaceID == id }
        recentlyClosed.removeAll { $0.spaceID == id }
        folders.removeAll { $0.spaceID == id }
        laterItems.removeAll { $0.spaceID == id }
        routeRules.removeAll { $0.spaceID == id }
        history.removeAll { $0.spaceID == id }
        activeTabIDBySpace[id] = nil
        splitSessionBySpace[id] = nil
        syncLivePageBudget()
        return true
    }

    /// The profile new Spaces share unless isolated: the first one, minted if a damaged session left none.
    private func defaultProfileID() -> UUID {
        if let first = profiles.first { return first.id }
        let profile = BrowserProfile(name: "Default")
        profiles.append(profile)
        return profile.id
    }

    /// Where a regular Space goes so Private Spaces stay after every regular one.
    private var regularInsertionIndex: Int { spaces.lastIndex { $0.kind != .private }.map { $0 + 1 } ?? 0 }

    /// Adds a regular Space after the other regular Spaces and selects it. It shares the default profile's sign-ins,
    /// extensions, and site settings unless `isolated` gives it a profile of its own.
    @discardableResult
    public func addSpace(name: String? = nil, symbolName: String? = nil, theme: SpaceTheme? = nil, isolated: Bool = false) -> BrowserSpace {
        let regular = spaces.filter { $0.kind != .private }
        let existingNames = Set(regular.map { $0.name.lowercased() })
        let resolvedName: String = {
            if let explicit = name.flatMap({ Self.trimmedName($0, max: Self.maxSpaceNameLength) }) {
                return explicit
            }
            var n = max(1, regular.count + 1)
            while existingNames.contains("space \(n)") {
                n += 1
            }
            return "Space \(n)"
        }()
        let usedPresets = Set(regular.compactMap { $0.theme?.preset ?? SpaceTheme.Preset(legacy: $0.tint) })
        let resolvedTheme = (theme ?? SpaceTheme(preset: SpaceTheme.Preset.allCases.first { $0 != .obsidian && !usedPresets.contains($0) } ?? .mist)).sanitized()
        let profileID: UUID
        if isolated {
            let profile = BrowserProfile(name: resolvedName)
            profiles.append(profile)
            profileID = profile.id
        } else {
            profileID = defaultProfileID()
        }
        var space = BrowserSpace(
            profileID: profileID, name: resolvedName,
            symbolName: symbolName ?? SpaceIconCatalog.suggested(excluding: Set(regular.map(\.symbolName))),
            tint: resolvedTheme.legacyTint
        )
        space.theme = resolvedTheme
        spaces.insert(space, at: regularInsertionIndex)
        selectSpace(space.id)
        return space
    }

    /// The Private Space, created on first use: unlocked because the person just asked for it, placed after every
    /// regular Space, and locked again like any Private Space when the app resigns active.
    @discardableResult
    public func ensurePrivateSpace() -> BrowserSpace {
        if let existing = spaces.first(where: { $0.kind == .private }) { return existing }
        let space = BrowserSpace.makePrivate(profileID: defaultProfileID(), isLocked: false)
        spaces.append(space)
        return space
    }

    /// Spaces the switcher shows: every regular Space, plus a Private Space only while it is on screen or holds tabs,
    /// so private browsing never leaves a lock behind in a one-Space dock.
    public var switcherSpaces: [BrowserSpace] {
        spaces.filter { space in
            space.kind != .private || space.id == activeSpaceID || tabs.contains { $0.spaceID == space.id }
        }
    }

    /// The Space `step` places away in switcher order, wrapping at either end. nil with a single Space.
    public func neighborSpaceID(step: Int) -> UUID? {
        let ids = switcherSpaces.map(\.id)
        guard ids.count > 1, let index = ids.firstIndex(of: activeSpaceID) else { return nil }
        return ids[((index + step) % ids.count + ids.count) % ids.count]
    }

    /// Moves a regular Space before `targetID`, or after the last regular Space when nil. Private Spaces never move.
    @discardableResult
    public func reorderSpace(_ id: UUID, before targetID: UUID?) -> Bool {
        guard id != targetID, let from = spaces.firstIndex(where: { $0.id == id && $0.kind != .private }),
              targetID.map({ target in spaces.contains { $0.id == target && $0.kind != .private } }) ?? true else { return false }
        let before = spaces.map(\.id)
        let moving = spaces.remove(at: from)
        spaces.insert(moving, at: targetID.flatMap { target in spaces.firstIndex { $0.id == target } } ?? regularInsertionIndex)
        return spaces.map(\.id) != before
    }

    /// Moves a regular Space one or more places left (negative) or right among the regular Spaces.
    @discardableResult
    public func moveSpace(_ id: UUID, by step: Int) -> Bool {
        let regular = spaces.filter { $0.kind != .private }.map(\.id)
        guard let from = regular.firstIndex(of: id), step != 0 else { return false }
        let to = min(max(from + step, 0), regular.count - 1)
        guard to != from else { return false }
        return reorderSpace(id, before: step < 0 ? regular[to] : (to + 1 < regular.count ? regular[to + 1] : nil))
    }

    /// Sets a regular Space's look; nil restores the classic tint look. `tint` follows the theme's nearest classic
    /// accent so older builds keep the same color family.
    @discardableResult
    public func setTheme(_ theme: SpaceTheme?, for id: UUID) -> Bool {
        guard let index = spaces.firstIndex(where: { $0.id == id && $0.kind != .private }) else { return false }
        let sanitized = theme?.sanitized()
        guard spaces[index].theme != sanitized else { return false }
        spaces[index].theme = sanitized
        if let sanitized { spaces[index].tint = sanitized.legacyTint }
        return true
    }

    /// Changes a regular Space's icon. Private Spaces keep theirs.
    @discardableResult
    public func setSymbol(_ symbolName: String, for id: UUID) -> Bool {
        guard let index = spaces.firstIndex(where: { $0.id == id && $0.kind != .private }),
              !symbolName.isEmpty, spaces[index].symbolName != symbolName else { return false }
        spaces[index].symbolName = symbolName
        return true
    }

    /// True when a Space has its own profile instead of the default one.
    public func hasSeparateProfile(_ id: UUID) -> Bool {
        guard let space = space(id), space.kind != .private else { return false }
        return space.profileID != profiles.first?.id
    }

    /// Gives a regular Space its own profile (separate cookies, sign-ins, extension storage, site settings) or moves it
    /// back to the default profile. Returns the profiles nothing uses anymore, whose website data the caller removes.
    @discardableResult
    public func setSeparateProfile(_ separate: Bool, for id: UUID) -> [UUID] {
        guard let index = spaces.firstIndex(where: { $0.id == id && $0.kind != .private }) else { return [] }
        let defaultID = defaultProfileID()
        guard separate != (spaces[index].profileID != defaultID) else { return [] }
        if separate {
            let profile = BrowserProfile(name: spaces[index].name)
            profiles.append(profile)
            spaces[index].profileID = profile.id
        } else {
            spaces[index].profileID = defaultID
        }
        return pruneUnusedProfiles()
    }

    /// Drops every profile no Space uses, except the default one, with its site settings. Returns their ids so the
    /// caller can remove their website data. Call after `deleteSpace`.
    @discardableResult
    public func pruneUnusedProfiles() -> [UUID] {
        guard let defaultID = profiles.first?.id else { return [] }
        let used = Set(spaces.map(\.profileID)).union([defaultID])
        let unused = profiles.map(\.id).filter { !used.contains($0) }
        guard !unused.isEmpty else { return [] }
        profiles.removeAll { !used.contains($0.id) }
        sitePolicies.removeAll { !used.contains($0.profileID) }
        return unused
    }

    public func unlockPrivateSpace(_ id: UUID) {
        guard let index = spaces.firstIndex(where: { $0.id == id && $0.kind == .private }) else { return }
        spaces[index].isLocked = false
        if activeSpaceID == id {
            privateSpaceGate.selectSpace(privateSpace: true)
            privateSpaceGate.authenticateUnlock()
        }
    }

    /// Re-locks every Private Space. Returns true when one was unlocked.
    @discardableResult
    public func lockPrivateSpaces() -> Bool {
        var changed = false
        for index in spaces.indices where spaces[index].kind == .private && !spaces[index].isLocked {
            spaces[index].isLocked = true
            changed = true
        }
        if activeSpace?.kind == .private {
            privateSpaceGate.resignActive()
            syncPeekWithGate()
        }
        return changed
    }

    /// Locks Private Spaces and hides exposed private content when the app loses focus.
    public func resignActive() {
        _ = lockPrivateSpaces()
        privateSpaceGate.resignActive()
        syncPeekWithGate()
    }

    public func togglePin(_ id: UUID) {
        mutateTab(id) { $0.kind = $0.kind == .pinned ? .tab : .pinned }
    }

    /// Moves a tab to another Space. A tab opened externally within 10 minutes teaches a host rule,
    /// unless either Space is private: private browsing never shapes routing. `select: false` files the tab away
    /// and leaves the user in the Space they are in.
    public func moveTabToSpace(_ id: UUID, to targetID: UUID, select: Bool = true, now: Date = Date()) {
        guard let index = tabs.firstIndex(where: { $0.id == id }),
              tabs[index].spaceID != targetID,
              spaces.contains(where: { $0.id == targetID }) else { return }
        let tab = tabs[index]

        if !isPrivate(tab.spaceID), !isPrivate(targetID),
           LinkRouter.shouldLearnCorrection(tab: tab, now: now), let url = tab.url {
            let host = PublicSuffix.etldPlusOne(for: url)
            routeRules.removeAll { $0.host == host }
            routeRules.append(RouteRule(host: host, spaceID: targetID, isCorrection: true, createdAt: now))
        }
        relocateTab(at: index, to: targetID, select: select, now: now)
    }

    /// Moves `tabs[index]` into `targetID`, re-picking the old Space's focus and split, then selects it or
    /// only gives the target Space a selection if it had none.
    private func relocateTab(at index: Int, to targetID: UUID, select: Bool, now: Date) {
        let id = tabs[index].id
        detachTab(id, from: tabs[index].spaceID) {
            tabs[index].spaceID = targetID
            repairFolderMembership()
        }
        if select {
            selectTab(id, now: now)
        } else {
            repairActiveTab(in: targetID)
            syncLivePageBudget()
        }
    }

    /// Drops `tabID` into split view in the active Space. Unsplit, `.leading` puts it left of the focused tab and
    /// `.trailing` right of it. Dropping a pane on the opposite side swaps the panes; `replacing` names a pane it
    /// takes over while the other pane stays. Tabs from other Spaces are ignored. Rules: `SplitPairingGate`.
    public func openInSplit(_ tabID: UUID, side: SplitSide = .trailing, replacing: UUID? = nil) {
        let spaceID = activeSpaceID
        guard tab(tabID)?.spaceID == spaceID else { return }
        updateSplit(in: spaceID) { gate, handles in
            gate.open(dragged: handles.handle(tabID), leading: side == .leading, replacing: handles.handle(replacing))
        }
        syncLivePageBudget()
    }

    /// Opens a URL in a new tab paired in Split View with the tab that was active, on `side`, and focuses it.
    @discardableResult
    public func openURLInSplit(_ url: URL, title: String? = nil, side: SplitSide = .trailing, now: Date = Date()) -> BrowserTab {
        let spaceID = activeSpaceID
        let previous = activeTabIDBySpace[spaceID]
        let created = openTab(url: url, title: title, space: spaceID, now: now)
        if let previous, tab(previous) != nil {
            activeTabIDBySpace[spaceID] = previous
            updateSplit(in: spaceID) { gate, handles in
                gate.open(dragged: handles.handle(created.id), leading: side == .leading, replacing: 0)
                gate.select(selected: handles.handle(created.id))
            }
            syncLivePageBudget()
        }
        return created
    }

    @discardableResult
    public func openURLInSplit(_ urlString: String, title: String? = nil, side: SplitSide = .trailing, now: Date = Date()) -> BrowserTab {
        openURLInSplit(URL(string: urlString) ?? URL(string: "https://example.com")!, title: title, side: side, now: now)
    }

    /// Sets the active split's leading-pane share, clamped to 0.2...0.8. Non-finite values are ignored.
    public func setSplitRatio(_ ratio: Double) {
        guard ratio.isFinite, splitSessionBySpace[activeSpaceID] != nil else { return }
        let clamped = min(max(ratio, 0.2), 0.8)
        if splitSessionBySpace[activeSpaceID]?.splitRatio != clamped {
            splitSessionBySpace[activeSpaceID]?.splitRatio = clamped
        }
    }

    public func equalizeSplit() { setSplitRatio(0.5) }

    /// Leaves split view in the active Space, keeping the focused pane as its active tab.
    public func endSplit() {
        updateSplit(in: activeSpaceID) { gate, _ in gate.end() }
        syncLivePageBudget()
    }

    /// The tab `⌘\` pairs with: the most recently used visible tab in the Space other than its active one, ties
    /// going to the tab nearest the active one in the strip. nil when the Space has no other tab.
    public func mostRecentlyUsedOtherTabID(in spaceID: UUID? = nil) -> UUID? {
        let target = spaceID ?? activeSpaceID
        let activeID = activeTabIDBySpace[target]
        let activeIndex = activeID.flatMap(visibleTabIDs(in: target).firstIndex(of:)) ?? 0
        var best: (id: UUID, lastActiveAt: Date, distance: Int)?
        var offset = -1
        for tab in tabs where tab.spaceID == target && tab.archivedAt == nil {
            offset += 1
            guard tab.id != activeID else { continue }
            let distance = abs(offset - activeIndex)
            if let current = best, tab.lastActiveAt < current.lastActiveAt
                || (tab.lastActiveAt == current.lastActiveAt && distance >= current.distance) { continue }
            best = (tab.id, tab.lastActiveAt, distance)
        }
        return best?.id
    }

    /// Closes the focused pane and leaves the other pane as a plain, focused tab.
    public func closeFocusedSplitPane() {
        let spaceID = activeSpaceID
        guard let session = splitSessionBySpace[spaceID],
              let focused = activeTabIDBySpace[spaceID], session.contains(focused) else { return }
        closeTab(focused)
    }

    public func swapSplitPanes() {
        guard var session = splitSessionBySpace[activeSpaceID] else { return }
        swap(&session.primaryTabID, &session.secondaryTabID)
        splitSessionBySpace[activeSpaceID] = session
    }

    /// Sets the user's name for a tab, trimmed. Blank or nil goes back to the page title.
    public func renameTab(_ tabID: UUID, customTitle: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let name = customTitle.flatMap { Self.trimmedName($0, max: Self.maxTabTitleLength) }
        if tabs[index].customTitle != name { tabs[index].customTitle = name }
    }

    /// Longest custom tab name kept.
    public static let maxTabTitleLength = 120

    /// Mutes every other unmuted tab that is playing audio in any Space. When none is, mutes every other unmuted
    /// tab in the active Space instead. Returns how many tabs it muted. Callers push `isMuted` to the live pages.
    @discardableResult
    public func muteOtherTabs(except tabID: UUID) -> Int {
        var targets = tabs.indices.filter { tabs[$0].id != tabID && !tabs[$0].isMuted && tabs[$0].isPlayingAudio }
        if targets.isEmpty {
            targets = tabs.indices.filter { tabs[$0].id != tabID && !tabs[$0].isMuted && tabs[$0].spaceID == activeSpaceID }
        }
        for index in targets { tabs[index].isMuted = true }
        if !targets.isEmpty { syncLivePageBudget() }
        return targets.count
    }

    // MARK: - Peek and Later

    /// Shows a peek unless the active Space is locked; `PrivateSpaceGate` proves no lock, resign, or Space switch leaves one open.
    public func openPeek(url: URL) {
        privateSpaceGate.openPeek()
        peekURL = url
        syncPeekWithGate()
    }

    @discardableResult
    public func promotePeekToTab(now: Date = Date()) -> BrowserTab? {
        guard let url = peekURL else { return nil }
        peekURL = nil
        privateSpaceGate.closePeek()
        return openTab(url: url, now: now)
    }

    private func syncPeekWithGate() {
        if !privateSpaceGate.peekOpen && peekURL != nil { peekURL = nil }
    }

    // MARK: - Folders

    /// Longest folder name kept; longer names are cut so a pasted paragraph cannot blow out the sidebar row.
    public static let maxFolderNameLength = 80

    /// Trims and caps a user-entered name, or nil when nothing is left.
    private static func trimmedName(_ raw: String, max: Int) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(max))
    }

    /// Adds an expanded folder to `spaceID` (the active Space by default), named "New Folder" when `name` is
    /// blank. A missing or locked Space is refused. `initialTabID` is filed into the folder only when it is a
    /// movable tab in the same Space; otherwise the folder is still created, empty.
    @discardableResult
    public func createFolder(name: String, spaceID: UUID? = nil, initialTabID: UUID? = nil) -> TabFolder? {
        let spaceID = spaceID ?? activeSpaceID
        guard space(spaceID)?.isLocked == false else { return nil }
        let folder = TabFolder(spaceID: spaceID, name: Self.trimmedName(name, max: Self.maxFolderNameLength) ?? "New Folder")
        folders.append(folder)
        if let initialTabID, tab(initialTabID)?.spaceID == spaceID {
            moveTab(initialTabID, to: .folder(folder.id))
        }
        return folder
    }

    /// Renames a folder. Blank names, unchanged names, missing folders, and locked Spaces are refused.
    @discardableResult
    public func renameFolder(_ id: UUID, name: String) -> Bool {
        guard let name = Self.trimmedName(name, max: Self.maxFolderNameLength), let index = folders.firstIndex(where: { $0.id == id }),
              folders[index].name != name, space(folders[index].spaceID)?.isLocked == false else { return false }
        folders[index].name = name
        return true
    }

    /// Removes a folder and returns its tabs to the plain tab list.
    public func ungroupFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
        repairFolderMembership()
    }

    /// Which sidebar list a tab sits in. Favorites have their own grid and are not a section.
    public func section(of tab: BrowserTab) -> TabSection? {
        if tab.kind == .pinned { return .pinned }
        if let folderID = tab.parentFolderID { return .folder(folderID) }
        return tab.kind == .tab ? .loose : nil
    }

    /// Moves a tab within its own Space into `section`, just before `targetID`, or to the end of that section
    /// when `targetID` is nil. Pinning captures the tab's current link as its pinned link, and dropping into a
    /// collapsed folder opens it. Favorites, archived tabs, locked Spaces, a target in another section or Space,
    /// and a folder from another Space are all refused. Returns true only when something changed.
    @discardableResult
    public func moveTab(_ id: UUID, to section: TabSection, before targetID: UUID? = nil) -> Bool {
        guard let source = tab(id), source.archivedAt == nil, self.section(of: source) != nil,
              space(source.spaceID)?.isLocked == false, targetID != id else { return false }
        if let targetID {
            guard let target = tab(targetID), target.spaceID == source.spaceID, target.archivedAt == nil,
                  self.section(of: target) == section else { return false }
        }
        var folderIndex: Int?
        if case .folder(let folderID) = section {
            folderIndex = folders.firstIndex { $0.id == folderID && $0.spaceID == source.spaceID }
            guard folderIndex != nil else { return false }
        }

        var moved = source
        switch section {
        case .pinned:
            if source.kind != .pinned { moved.homeURLString = source.urlString }
            moved.kind = .pinned
            moved.parentFolderID = nil
        case .folder(let folderID):
            moved.kind = .folder
            moved.parentFolderID = folderID
        case .loose:
            moved.kind = .tab
            moved.parentFolderID = nil
        }

        var reordered = tabs
        reordered.removeAll { $0.id == id }
        let insertAt = targetID.flatMap { target in reordered.firstIndex { $0.id == target } }
            ?? reordered.lastIndex { $0.spaceID == source.spaceID && self.section(of: $0) == section }.map { $0 + 1 }
            ?? reordered.endIndex
        reordered.insert(moved, at: insertAt)

        // Only the order within the section is visible, so a shift among other Spaces' tabs is not a change.
        func order(_ list: [BrowserTab]) -> [UUID] {
            list.compactMap { $0.spaceID == source.spaceID && self.section(of: $0) == section ? $0.id : nil }
        }
        let reshuffles = moved != source || order(reordered) != order(tabs)
        let opensFolder = folderIndex.map { !folders[$0].isExpanded } ?? false
        guard reshuffles || opensFolder else { return false }
        if reshuffles { tabs = reordered }
        if let folderIndex, opensFolder { folders[folderIndex].isExpanded = true }
        return true
    }

    /// Turns tabs whose folder is gone or lives in another Space back into plain tabs. The sidebar lists
    /// only folder children and parentless `.tab`s, so a dangling reference would make a tab vanish.
    private func repairFolderMembership() {
        let folderSpace = Dictionary(folders.map { ($0.id, $0.spaceID) }, uniquingKeysWith: { first, _ in first })
        for index in tabs.indices {
            let tab = tabs[index]
            let dangling = tab.parentFolderID.map { folderSpace[$0] != tab.spaceID } ?? (tab.kind == .folder)
            guard dangling else { continue }
            tabs[index].parentFolderID = nil
            if tab.kind == .folder { tabs[index].kind = .tab }
        }
    }

    /// Adds the tab to its Space's Later list. An unread item for the same URL in that Space is reused instead of duplicated.
    @discardableResult
    public func saveToLater(_ tabID: UUID, now: Date = Date()) -> LaterItem? {
        guard let source = tab(tabID) else { return nil }
        if let existing = laterItems.first(where: { $0.spaceID == source.spaceID && $0.urlString == source.urlString && $0.readAt == nil }) {
            return existing
        }
        let item = LaterItem(
            urlString: source.urlString, title: source.title, spaceID: source.spaceID, addedAt: now,
            excerpt: source.readableTextPreview ?? ""
        )
        laterItems.insert(item, at: 0)
        return item
    }

    // MARK: - Auto-archive

    /// A tab is archivable only when it is idle past `threshold` and holds no live state.
    /// Pinned, favorite, audio, capture, dirty-form, split, and private-Space tabs always stay open.
    public func archiveEligible(_ tab: BrowserTab, now: Date, threshold: TimeInterval) -> Bool {
        let spaceKind = spaces.first { $0.id == tab.spaceID }?.kind
        guard tab.archivedAt == nil,
              tab.kind != .pinned, tab.kind != .favorite,
              !tab.isPlayingAudio, !tab.isCapturingMic, !tab.isCapturingCamera, !tab.hasDirtyForm,
              spaceKind != nil, spaceKind != .private,
              !splitSessionBySpace.values.contains(where: { $0.contains(tab.id) }),
              now.timeIntervalSince(tab.lastActiveAt) >= threshold else { return false }
        return true
    }

    @discardableResult
    public func archiveStaleTabs(threshold: TimeInterval = 7 * 24 * 3600, now: Date = Date()) -> [UUID] {
        let ids = tabs.filter { archiveEligible($0, now: now, threshold: threshold) }.map(\.id)
        for id in ids {
            guard let spaceID = tab(id)?.spaceID else { continue }
            mutateTab(id) {
                $0.archivedAt = now
                $0.isHibernated = true
            }
            repairActiveTab(in: spaceID)
        }
        if !ids.isEmpty {
            syncLivePageBudget()
        }
        return ids
    }

    // MARK: - Shields & Engine Switching

    /// Flips shields for the tab and records the choice as a site policy for its registrable domain.
    @discardableResult
    public func toggleShields(for tabID: UUID, now: Date = Date()) -> Bool? {
        guard let source = tab(tabID), let url = source.url,
              let profileID = spaces.first(where: { $0.id == source.spaceID })?.profileID else {
            return nil
        }
        let enabled = !source.shieldsEnabled
        mutateTab(tabID) { $0.shieldsEnabled = enabled }

        let etld1 = PublicSuffix.etldPlusOne(for: url)
        if !isPrivate(source.spaceID) {
            if let index = sitePolicies.firstIndex(where: { $0.profileID == profileID && $0.etld1 == etld1 }) {
                sitePolicies[index].shieldsEnabled = enabled
                sitePolicies[index].updatedAt = now
            } else {
                sitePolicies.append(SitePolicy(profileID: profileID, etld1: etld1, shieldsEnabled: enabled, updatedAt: now))
            }
        }
        return enabled
    }

    /// Switches a tab's rendering engine, updating its `SitePolicy` (outside Private Spaces), honoring
    /// the FairPlay/DRM invariant via `EnginePolicyGuard`, and recording a reversible timeline entry.
    public func switchEngine(for tabID: UUID, to engine: BrowserEngine, now: Date = Date()) {
        applyEngineSwitch(for: tabID, to: engine, now: now, recordTimeline: true)
    }

    @discardableResult
    private func applyEngineSwitch(for tabID: UUID, to engine: BrowserEngine, now: Date, recordTimeline: Bool) -> BrowserEngine? {
        guard let source = tab(tabID) else { return nil }
        let previous = source.engine
        let fairPlay = source.url.map(EngineRouter.isFairPlayHost) ?? false
        enginePolicyGuard.route(fairPlay: fairPlay, pinnedCompat: engine == .compatibility, needsCompat: false)
        let effective: BrowserEngine = enginePolicyGuard.selectedCompatibility ? .compatibility : .webkit

        mutateTab(tabID) { $0.engine = effective }

        if !isPrivate(source.spaceID),
           let url = source.url, let profileID = spaces.first(where: { $0.id == source.spaceID })?.profileID {
            let etld1 = PublicSuffix.etldPlusOne(for: url)
            if let index = sitePolicies.firstIndex(where: { $0.profileID == profileID && $0.etld1 == etld1 }) {
                sitePolicies[index].enginePin = effective
                sitePolicies[index].updatedAt = now
            } else {
                sitePolicies.append(SitePolicy(profileID: profileID, etld1: etld1, enginePin: effective, updatedAt: now))
            }
        }

        if recordTimeline, previous != effective {
            let label = effective == .compatibility ? "Switched to Compatibility mode" : "Switched to Fast mode"
            recordAction(
                title: label,
                detail: source.hostDisplay,
                source: "You",
                undoKind: .switchEngine(tabID: tabID, previous: previous),
                spaceID: source.spaceID,
                now: now
            )
        }
        return effective
    }

    // MARK: - Action Timeline & Approvals

    @discardableResult
    public func recordAction(
        title: String,
        detail: String,
        source: String = "You",
        undoKind: ActionUndoKind,
        spaceID: UUID? = nil,
        now: Date = Date()
    ) -> ActionTimelineEntry {
        let inferredSpaceID = spaceID ?? inferredSpace(for: undoKind) ?? activeSpaceID
        let entry = ActionTimelineEntry(
            title: title,
            detail: detail,
            source: source,
            timestamp: now,
            undoKind: undoKind,
            isUndone: false,
            spaceID: inferredSpaceID
        )
        actionTimeline.insert(entry, at: 0)
        return entry
    }

    /// Executes the real inverse mutation for a timeline entry and marks it undone.
    /// Irreversible external actions return `nil` and remain marked as not undone.
    @discardableResult
    public func undoAction(_ id: UUID, now: Date = Date()) -> String? {
        guard let index = actionTimeline.firstIndex(where: { $0.id == id }),
              !actionTimeline[index].isUndone else { return nil }

        let entry = actionTimeline[index]
        switch entry.undoKind {
        case .reopenTab(var closedTab):
            guard space(closedTab.spaceID)?.isLocked != true else { return nil }
            recentlyClosed.removeAll { $0.id == closedTab.id }
            if !tabs.contains(where: { $0.id == closedTab.id }) {
                closedTab.openedBy = .restore
                closedTab.lastActiveAt = now
                if !spaces.contains(where: { $0.id == closedTab.spaceID }) {
                    closedTab.spaceID = activeSpaceID
                }
                tabs.append(closedTab)
                repairFolderMembership()
            }
            selectTab(closedTab.id, now: now)
            actionTimeline[index].isUndone = true
            return "Reopened \(closedTab.title)"

        case .toggleShields(let tabID):
            guard let enabled = toggleShields(for: tabID, now: now) else { return nil }
            actionTimeline[index].isUndone = true
            let host = tab(tabID)?.hostDisplay ?? "page"
            return enabled ? "Shields on for \(host)" : "Shields off for \(host)"

        case .switchEngine(let tabID, let previous):
            guard let effective = applyEngineSwitch(for: tabID, to: previous, now: now, recordTimeline: false) else {
                return nil
            }
            actionTimeline[index].isUndone = true
            return "Switched back to \(effective == .webkit ? "Fast" : "Compatibility")"

        case .navigateBack(let tabID, let previousURL):
            guard tabs.contains(where: { $0.id == tabID }) else { return nil }
            mutateTab(tabID) { $0.urlString = previousURL }
            actionTimeline[index].isUndone = true
            return "Returned to \(previousURL)"

        case .moveSpace(let tabID, let previousSpaceID):
            guard let currentIndex = tabs.firstIndex(where: { $0.id == tabID }),
                  spaces.contains(where: { $0.id == previousSpaceID }) else { return nil }
            relocateTab(at: currentIndex, to: previousSpaceID, select: true, now: now)
            actionTimeline[index].isUndone = true
            return "Moved back to \(space(previousSpaceID)?.name ?? "Space")"

        case .externalIrreversible:
            return nil
        }
    }

    public func approvalWorkflow(for request: RemoteApprovalRequest) -> ApprovalWorkflow {
        approvalWorkflows[request.id] ?? ApprovalWorkflow(reversible: request.reversibility != .irreversible)
    }

    public func startApprovalCountdown(for request: RemoteApprovalRequest) {
        var workflow = approvalWorkflow(for: request)
        workflow.startCountdown()
        approvalWorkflows[request.id] = workflow
    }

    public func tickApprovalCountdown(for requestID: UUID) {
        guard var workflow = approvalWorkflows[requestID] else { return }
        workflow.tick()
        approvalWorkflows[requestID] = workflow
    }

    public func cancelApproval(for requestID: UUID) {
        var workflow = approvalWorkflows[requestID] ?? ApprovalWorkflow(reversible: true)
        workflow.cancel()
        approvalWorkflows[requestID] = workflow
    }

    public func completeApproval(for request: RemoteApprovalRequest, now: Date = Date()) {
        var workflow = approvalWorkflow(for: request)
        guard workflow.phase == .countdown || workflow.phase == .executing else { return }
        while workflow.phase == .countdown { workflow.tick() }
        workflow.complete()
        approvalWorkflows[request.id] = workflow
        guard workflow.phase == .completed else { return }

        for idx in remoteDevices.indices {
            remoteDevices[idx].pendingApprovals.removeAll { $0.id == request.id }
        }
        if request.reversibility == .irreversible {
            recordAction(
                title: request.actionTitle,
                detail: request.domain,
                source: "Agent",
                undoKind: .externalIrreversible(note: request.impactSummary),
                spaceID: activeSpaceID,
                now: now
            )
        }
    }

    public func undoApproval(for requestID: UUID) -> Bool {
        guard var workflow = approvalWorkflows[requestID] else { return false }
        workflow.undo()
        approvalWorkflows[requestID] = workflow
        return workflow.phase == .undone
    }

    /// Toggles watching a tab's URL. Refuses tabs in a Private Space so private URLs never enter `watchedURLs`.
    @discardableResult
    public func toggleWatch(for tabID: UUID) -> Bool? {
        guard let target = tab(tabID), !isPrivate(target.spaceID) else { return nil }
        let watching = !watchedURLs.contains(target.urlString)
        if watching {
            watchedURLs.insert(target.urlString)
        } else {
            watchedURLs.remove(target.urlString)
        }
        return watching
    }

    // MARK: - Live Page Memory Budget

    /// Enforces the live `WKWebView` budget by hibernating LRU tabs (never the active Space's active or
    /// split-view tabs), kept in lockstep with the formally-proven `LivePageBudget` state machine.
    @discardableResult
    public func enforceLivePageBudget(maxLivePages: Int) -> [UUID] {
        let cap = max(0, maxLivePages)
        let protected = protectedLiveTabIDs()
        let liveTabs = tabs.filter { !$0.isHibernated }

        var hibernatedIDs: [UUID] = []
        if liveTabs.count > cap {
            let excess = liveTabs.count - cap
            let candidates = liveTabs
                .filter { !protected.contains($0.id) }
                .sorted { lhs, rhs in
                    let lhsArchived = lhs.archivedAt != nil
                    let rhsArchived = rhs.archivedAt != nil
                    if lhsArchived != rhsArchived { return lhsArchived }
                    return lhs.lastActiveAt < rhs.lastActiveAt
                }
            for candidate in candidates.prefix(excess) {
                mutateTab(candidate.id) { $0.isHibernated = true }
                hibernatedIDs.append(candidate.id)
            }
        }
        syncLivePageBudget(maxLivePages: cap)
        return hibernatedIDs
    }

    /// Reclaims cached snapshots and hibernates all unpinned live tabs on memory pressure.
    @discardableResult
    public func reclaimMemoryPressure() -> [UUID] {
        let protected = protectedLiveTabIDs()
        var hibernatedIDs: [UUID] = []
        for tab in tabs where !tab.isHibernated && !protected.contains(tab.id) {
            mutateTab(tab.id) { $0.isHibernated = true }
            hibernatedIDs.append(tab.id)
        }
        livePageBudget.memoryPressureReclaim()
        syncLivePageBudget(maxLivePages: livePageBudget.maxLivePages, resetSnapshots: true)
        return hibernatedIDs
    }

    private func protectedLiveTabIDs() -> Set<UUID> {
        var ids = Set<UUID>()
        if let activeID = activeTab?.id {
            ids.insert(activeID)
        }
        if let session = splitSessionBySpace[activeSpaceID] {
            ids.insert(session.primaryTabID)
            ids.insert(session.secondaryTabID)
        }
        for tab in tabs where tab.isPlayingAudio && !tab.isMuted {
            ids.insert(tab.id)
        }
        return ids
    }

    private func syncLivePageBudget(maxLivePages: Int? = nil, resetSnapshots: Bool = false) {
        let cap = max(0, maxLivePages ?? livePageBudget.maxLivePages)
        let previousSnapshotKB = resetSnapshots ? 0 : livePageBudget.snapshotKB
        var budget = LivePageBudget(maxLivePages: cap, maxSnapshotKB: livePageBudget.maxSnapshotKB)
        let protected = protectedLiveTabIDs()
        // Count in place: copying every tab out with `filter` dominated tab selection at a few hundred tabs.
        let tabs = self.tabs  // One observation-tracked read instead of one per element.
        var liveCount = 0
        var pinnedCount = 0
        for index in tabs.indices where !tabs[index].isHibernated {
            liveCount += 1
            if protected.contains(tabs[index].id) { pinnedCount += 1 }
        }

        for _ in 0..<liveCount { budget.openPage() }
        for _ in 0..<pinnedCount { budget.pinPage() }
        if previousSnapshotKB > 0 { budget.storeSnapshot(kb: previousSnapshotKB) }
        // Skip no-op writes so observers do not re-render on every tab switch.
        if livePageBudget != budget { livePageBudget = budget }
    }

    private func inferredSpace(for undoKind: ActionUndoKind) -> UUID? {
        switch undoKind {
        case .reopenTab(let tab): return tab.spaceID
        case .toggleShields(let tabID), .switchEngine(let tabID, _), .navigateBack(let tabID, _):
            return tab(tabID)?.spaceID
        case .moveSpace(let tabID, let previousSpaceID):
            return isPrivate(previousSpaceID) ? previousSpaceID : tab(tabID)?.spaceID
        case .externalIrreversible:
            return nil
        }
    }

    // MARK: - History

    /// Records a visited HTTP(S) page into non-Private Space history, deduplicating by cleaned URL,
    /// keeping the most recent visit first, and capping history size. Private Space visits are ignored.
    public func recordVisit(
        title: String,
        urlString: String,
        spaceID: UUID,
        now: Date = Date(),
        maxEntries: Int = 2_000
    ) {
        guard !isPrivate(spaceID),
              let parsed = URL(string: urlString),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host, !host.isEmpty else {
            return
        }
        let cleaned = CleanURL.clean(parsed).url
        let cleanedString = cleaned.absoluteString
        let matchKey = Self.historyMatchKey(for: cleaned)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmedTitle.isEmpty ? (cleaned.host ?? cleanedString) : trimmedTitle
        let etld1 = PublicSuffix.etldPlusOne(for: cleaned.host ?? host)

        if let index = history.firstIndex(where: {
            $0.spaceID == spaceID && Self.historyMatchKey(for: $0.urlString) == matchKey
        }) {
            var existing = history.remove(at: index)
            existing.visitCount += 1
            existing.lastVisit = now
            if !trimmedTitle.isEmpty {
                existing.title = trimmedTitle
            }
            history.insert(existing, at: 0)
        } else {
            let entry = HistoryEntry(
                urlString: cleanedString,
                title: displayTitle,
                etld1: etld1,
                spaceID: spaceID,
                visitCount: 1,
                lastVisit: now
            )
            history.insert(entry, at: 0)
            let cap = max(1, maxEntries)
            if history.count > cap {
                history.removeLast(history.count - cap)
            }
        }
    }

    /// Removes history (plus visit memory and learned site verbs) for one Space or every Space when `spaceID` is nil.
    /// The next `saveState()` deletes the matching `history_entries` rows.
    @discardableResult
    public func clearHistory(spaceID: UUID? = nil) -> Int {
        let before = history.count
        if let spaceID {
            history.removeAll { $0.spaceID == spaceID }
            if let profileID = space(spaceID)?.profileID {
                pageVisitMemory.clear(profileID: profileID)
            }
        } else {
            history.removeAll()
            pageVisitMemory.clearAll()
            siteVerbTracker.clearAll()
        }
        return before - history.count
    }

    private nonisolated static func historyMatchKey(for url: URL) -> String {
        let s = url.absoluteString
        if (url.path.isEmpty || url.path == "/"), url.query == nil, url.fragment == nil, s.hasSuffix("/") {
            return String(s.dropLast())
        }
        return s
    }

    private nonisolated static func historyMatchKey(for urlString: String) -> String {
        guard let url = URL(string: urlString) else { return urlString }
        return historyMatchKey(for: url)
    }

    // MARK: - Command bar

    /// Ranks results for the command bar. Private Spaces stay hidden unless they are active and unlocked.
    public func rankCommandBar(query rawQuery: String, scope: CommandBarScope = .all, limit: Int = 12) -> [CommandBarResult] {
        let trimmedRaw = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let (effectiveScope, effectiveRawQuery) = Self.parsePrefixScope(trimmedRaw, fallback: scope)
        let query = Self.searchKey(effectiveRawQuery)
        let hiddenSpaces = Set(spaces.filter { $0.kind == .private && ($0.id != activeSpaceID || $0.isLocked) }.map(\.id))
        let includeTabs = effectiveScope == .all || effectiveScope == .tabs
        let includeHistory = effectiveScope == .all || effectiveScope == .history
        let includeCommands = effectiveScope == .all || effectiveScope == .commands
        // The tab you're on is never a result, and tabs in other Spaces name their Space so switching isn't a surprise.
        let currentTabID = activeTab?.id
        let otherSpaceNames = Dictionary(uniqueKeysWithValues: spaces.filter { $0.id != activeSpaceID }.map { ($0.id, $0.name) })

        if query.isEmpty {
            // Before typing: recent tabs first, then the commands, so every scope opens with something to pick.
            let recent = !includeTabs ? [] : tabs
                .filter { $0.archivedAt == nil && $0.id != currentTabID && !hiddenSpaces.contains($0.spaceID) }
                .sorted { $0.lastActiveAt > $1.lastActiveAt }
                .map { Self.result(for: $0, spaceName: otherSpaceNames[$0.spaceID]) }
            let historyRows = (!includeHistory || includeTabs) ? [] : history
                .filter { !hiddenSpaces.contains($0.spaceID) }
                .prefix(limit)
                .map { entry in
                    CommandBarResult(
                        id: "history-\(entry.id.uuidString)", title: entry.title, subtitle: entry.urlString,
                        symbolName: "clock.arrow.circlepath", kind: .history(entry.urlString)
                    )
                }
            var contextual: [CommandBarResult] = []
            if includeCommands, let activeTab {
                if let lastUndo = undoLedger.peekLast(forTab: activeTab.id, agentOnly: true) {
                    let ageSec = max(0, Int(Date().timeIntervalSince(lastUndo.timestamp)))
                    let ageStr = ageSec < 60 ? "just now" : "\(ageSec / 60)m ago"
                    let title = "Undo \(lastUndo.summary)"
                    contextual.append(CommandBarResult(
                        id: "command-undo-agent",
                        title: title,
                        subtitle: "Revert agent action · \(ageStr)",
                        symbolName: "arrow.uturn.backward.circle",
                        shortcutHint: "⌥⌘Z",
                        kind: .command("undo-agent", title)
                    ))
                }
                if activeSpace?.kind != .private, !activeTab.hostDisplay.isEmpty {
                    let currentPath = activeTab.url?.path ?? "/"
                    for verb in siteVerbTracker.promotedVerbs(forHost: activeTab.hostDisplay, path: currentPath).prefix(2) {
                        let scopeLabel = verb.pathPrefix == "/" ? verb.host : "\(verb.host)\(verb.pathPrefix)"
                        contextual.append(CommandBarResult(
                            id: "site-verb-\(verb.id)",
                            title: verb.label,
                            subtitle: "Site verb on \(scopeLabel)",
                            symbolName: "bolt.horizontal.circle",
                            kind: .command("site-verb:\(verb.id)", verb.label)
                        ))
                    }
                }
                let trail = archivableTrailTabs(for: activeTab.id)
                if trail.count >= 2 {
                    let title = "Close trail (\(trail.count) tabs)"
                    contextual.append(CommandBarResult(
                        id: "command-archive-trail",
                        title: title,
                        subtitle: "Archive \(trail.count) safe tabs in this trail",
                        symbolName: "archivebox",
                        kind: .command("archive-trail", title)
                    ))
                }
            }
            let topContextual = Array(contextual.prefix(2))
            // "Link a device" and "Expand or dock Ask chat" stay out of the idle list; typing still finds them.
            let idleHidden: Set<String> = ["link-device", "toggle-ask-expanded"]
            let commands = includeCommands ? Self.commandCatalog.filter { !idleHidden.contains($0.id) }.map(Self.result(for:)) : []
            return Array((topContextual + recent + historyRows + commands).prefix(limit))
        }

        if effectiveScope == .all, let (bang, bangQuery) = QuickSearchBang.parse(effectiveRawQuery) {
            let url = bang.url(for: bangQuery)
            return [
                CommandBarResult(
                    id: "bang-\(url)", title: "Search \(bang.name) for \u{201C}\(bangQuery)\u{201D}", subtitle: bang.host,
                    symbolName: bang.symbolName, shortcutHint: "!\(bang.trigger)", kind: .navigate(url)
                ),
                Self.webSearchResult(effectiveRawQuery)
            ]
        }

        var scored: [(score: Int, result: CommandBarResult)] = []

        // A lone bang trigger (`!`, `!g`) lists matching sites; Return on one opens its home page.
        if effectiveScope == .all, effectiveRawQuery.hasPrefix("!"), !effectiveRawQuery.contains(where: \.isWhitespace) {
            let partial = effectiveRawQuery.dropFirst().lowercased()
            for bang in QuickSearchBang.matching(partial) {
                scored.append((bang.trigger == partial ? 95 : 70, CommandBarResult(
                    id: "bang-\(bang.trigger)", title: "\(bang.name) search", subtitle: bang.host,
                    symbolName: bang.symbolName, shortcutHint: "!\(bang.trigger)", kind: .navigate(bang.homeURL)
                )))
            }
        }

        if effectiveScope == .all, let formatted = Self.evaluateMathExpression(effectiveRawQuery) {
            scored.append((120, CommandBarResult(
                id: "calc-\(effectiveRawQuery)",
                title: "= \(formatted)",
                subtitle: "\(effectiveRawQuery) · Return to copy",
                symbolName: "equal.circle.fill",
                kind: .calculation(expression: effectiveRawQuery, formattedResult: formatted)
            )))
        }

        if includeTabs {
            for tab in tabs where tab.id != currentTabID && !hiddenSpaces.contains(tab.spaceID) {
                let baseScore = Self.textScore(query, tab.title, tab.hostDisplay, tab.urlString, urlPenalty: 20)
                // Only score search-reason provenance (not generic "From GitHub" prefixes) with a penalty so
                // searching a site name never gets flooded by tabs opened from that site.
                let whyScore: Int = {
                    guard let why = tab.whyOpened, !why.hasPrefix("From ") else { return 0 }
                    let raw = Self.textScore(query, why)
                    return raw > 0 ? max(1, raw - 30) : 0
                }()
                let text = max(baseScore, whyScore)
                guard text > 0 else { continue }
                var score = text
                if tab.spaceID == activeSpaceID { score += 10 }
                if tab.kind == .pinned || tab.kind == .favorite { score += 5 }
                if tab.archivedAt != nil { score -= 15 }
                scored.append((score, Self.result(for: tab, spaceName: otherSpaceNames[tab.spaceID])))
            }
            for item in laterItems where !hiddenSpaces.contains(item.spaceID) {
                let score = Self.textScore(query, item.title, item.urlString, urlPenalty: 20)
                if score > 0 { scored.append((score, CommandBarResult(
                    id: "later-\(item.id.uuidString)", title: item.title, subtitle: "Later · \(item.urlString)",
                    symbolName: "clock", kind: .laterItem(item.id)
                ))) }
            }
        }

        if includeHistory {
            for entry in history where !hiddenSpaces.contains(entry.spaceID) {
                let text = Self.textScore(query, entry.title, entry.etld1, entry.urlString, urlPenalty: 20)
                guard text > 0 else { continue }
                scored.append((text + min(entry.visitCount, 5), CommandBarResult(
                    id: "history-\(entry.id.uuidString)", title: entry.title, subtitle: entry.urlString,
                    symbolName: "clock.arrow.circlepath", kind: .history(entry.urlString)
                )))
            }
        }

        if includeCommands {
            for command in Self.commandCatalog {
                let text = Self.textScore(query, command.title)
                let initials = Self.initialsScore(query, title: command.title, aliases: command.aliases)
                let score = max(text, initials)
                if score > 0 { scored.append((score, Self.result(for: command))) }
            }
            // Contextual Living Routines searchable directly in `⌘L` (never shown inside Private Spaces).
            if activeSpace?.kind != .private {
                for routine in routines where !hiddenSpaces.contains(routine.spaceID) {
                    let score = max(
                        Self.textScore(query, routine.title, routine.prompt),
                        Self.initialsScore(query, title: routine.title, aliases: ["routine", "rt"])
                    )
                    if score > 0 {
                        let subtitle = "Routine · \(routine.schedule.displayLabel)"
                        scored.append((min(score + 2, 82), CommandBarResult(
                            id: "routine-\(routine.id.uuidString)",
                            title: "Run \(routine.title)",
                            subtitle: subtitle,
                            symbolName: "arrow.trianglehead.2.clockwise",
                            kind: .command("run-routine:\(routine.id.uuidString)", routine.title)
                        )))
                    }
                }
            }
            // Contextual learned Site Verbs for the active page's host+path (scored strictly on label, never host!).
            if let activeTab, !activeTab.hostDisplay.isEmpty, activeSpace?.kind != .private {
                let currentPath = activeTab.url?.path ?? "/"
                for verb in siteVerbTracker.promotedVerbs(forHost: activeTab.hostDisplay, path: currentPath) {
                    let score = Self.textScore(query, verb.label)
                    if score > 0 {
                        let scopeLabel = verb.pathPrefix == "/" ? verb.host : "\(verb.host)\(verb.pathPrefix)"
                        scored.append((min(score, 78), CommandBarResult(
                            id: "site-verb-\(verb.id)",
                            title: verb.label,
                            subtitle: "Site verb on \(scopeLabel)",
                            symbolName: "bolt.horizontal.circle",
                            kind: .command("site-verb:\(verb.id)", verb.label)
                        )))
                    }
                }
            }
            // Contextual "Close trail" command when the active tab belongs to a multi-tab safe trail.
            if let activeID = activeTab?.id {
                let trail = archivableTrailTabs(for: activeID)
                if trail.count >= 2 {
                    let title = "Close trail (\(trail.count) tabs)"
                    let score = max(Self.textScore(query, title), Self.initialsScore(query, title: title, aliases: ["ct", "trail"]))
                    if score > 0 {
                        scored.append((min(score, 76), CommandBarResult(
                            id: "command-archive-trail",
                            title: title,
                            subtitle: "Archive \(trail.count) safe tabs in this trail",
                            symbolName: "archivebox",
                            kind: .command("archive-trail", title)
                        )))
                    }
                }
                if let lastUndo = undoLedger.peekLast(forTab: activeID, agentOnly: true) {
                    let ageSec = max(0, Int(Date().timeIntervalSince(lastUndo.timestamp)))
                    let ageStr = ageSec < 60 ? "just now" : "\(ageSec / 60)m ago"
                    let title = "Undo \(lastUndo.summary)"
                    let score = max(Self.textScore(query, title), Self.initialsScore(query, title: title, aliases: ["undo", "uz"]))
                    if score > 0 {
                        scored.append((score + 6, CommandBarResult(
                            id: "command-undo-agent",
                            title: title,
                            subtitle: "Revert agent action · \(ageStr)",
                            symbolName: "arrow.uturn.backward.circle",
                            shortcutHint: "⌥⌘Z",
                            kind: .command("undo-agent", title)
                        )))
                    }
                }
            }
        }

        if effectiveScope == .all {
            for device in remoteDevices {
                for agent in device.agents {
                    let score = Self.textScore(query, agent.label, agent.providerName)
                    if score > 0 { scored.append((score, CommandBarResult(
                        id: "remote-\(agent.id.uuidString)", title: agent.label,
                        subtitle: "\(agent.providerName) · \(device.name) · \(agent.status)",
                        symbolName: "desktopcomputer", kind: .remoteTask(agent.id.uuidString)
                    ))) }
                }
            }
        }

        if effectiveScope == .all {
            if let url = Self.addressURL(from: effectiveRawQuery) {
                scored.append((90, CommandBarResult(
                    id: "navigate-\(url)", title: "Go to \(URL(string: url)?.host ?? url)", subtitle: "Open address",
                    symbolName: "arrow.right.circle", kind: .navigate(url)
                )))
            } else if activeSpace?.kind != .private && Self.isNaturalLanguageAskQuery(effectiveRawQuery) {
                scored.append((12, CommandBarResult(
                    id: "ask-ohm-query",
                    title: "Ask Ohm: \(effectiveRawQuery)",
                    subtitle: "Send directly to Ask chat",
                    symbolName: "sparkles",
                    kind: .command("ask-ohm:\(effectiveRawQuery)", effectiveRawQuery)
                )))
            }
            scored.append((1, Self.webSearchResult(effectiveRawQuery)))
        }

        return scored.enumerated()
            .sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
            .prefix(limit)
            .map(\.element.result)
    }

    public nonisolated static func parsePrefixScope(_ raw: String, fallback: CommandBarScope) -> (CommandBarScope, String) {
        let lower = raw.lowercased()
        let prefixes: [(String, CommandBarScope)] = [
            ("@tabs", .tabs), ("@t", .tabs),
            ("@history", .history), ("@h", .history),
            ("@commands", .commands), ("@cmd", .commands), ("@c", .commands)
        ]
        for (prefix, scope) in prefixes {
            if lower == prefix {
                return (scope, "")
            }
            if lower.hasPrefix(prefix + " ") {
                let remainder = raw.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return (scope, remainder)
            }
        }
        return (fallback, raw)
    }

    private nonisolated static func initialsScore(_ query: String, title: String, aliases: [String]) -> Int {
        guard query.count >= 2, query.allSatisfy(\.isLetter) else { return 0 }
        if aliases.contains(query) { return 85 }
        let words = title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let initials = String(words.compactMap(\.first))
        if initials == query { return 82 }
        if initials.hasPrefix(query) { return 68 }
        return 0
    }

    /// Evaluates a simple arithmetic expression (`+`, `-`, `*`, `/`, `%`, `^`, parentheses).
    /// Requires at least one operator so plain numbers or IP addresses never trigger calculator rows.
    public nonisolated static func evaluateMathExpression(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 96 else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789.+-*/%^() \t")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard trimmed.contains(where: { "+-*/%^".contains($0) }) else { return nil }
        var parser = ArithmeticParser(trimmed)
        guard let value = parser.parseExpression(),
              parser.isAtEnd,
              value.isFinite else {
            return nil
        }
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-9, abs(rounded) < 1e16 {
            return String(Int64(rounded))  // -0 prints as 0
        }
        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-6 {
            return String(format: "%.6g", value)  // 1e+300, 1e-07 instead of a 301-digit string or a misleading 0
        }
        var formatted = String(format: "%.6f", value)
        while formatted.contains(".") && (formatted.hasSuffix("0") || formatted.hasSuffix(".")) {
            formatted.removeLast()
        }
        return formatted
    }

    // MARK: - Remote devices

    public func reclaimRemoteDevice(id: UUID) {
        guard let index = remoteDevices.firstIndex(where: { $0.id == id }) else { return }
        let device = remoteDevices[index]
        remoteDevices[index].memoryFootprintMB = max(0, device.memoryFootprintMB - device.reclaimableMB)
        remoteDevices[index].reclaimableMB = 0
        lastHUDMessage = "Freed \(device.reclaimableMB) MB on \(device.name)"
    }

    public func closeRemoteTab(deviceID: UUID, spaceName: String, tabID: UUID) {
        guard let index = remoteDevices.firstIndex(where: { $0.id == deviceID }),
              let existing = remoteDevices[index].spaces[spaceName] else { return }
        let remaining = existing.filter { $0.id != tabID }
        remoteDevices[index].spaces[spaceName] = remaining.isEmpty ? nil : remaining
    }

    public var hasSampleRemoteDevices: Bool {
        remoteDevices.contains { Self.sampleDeviceIDs.contains($0.id) }
    }

    /// Replaces the sample fixtures and leaves any devices the user paired.
    public func setSampleRemoteDevices(_ enabled: Bool) {
        remoteDevices.removeAll { Self.sampleDeviceIDs.contains($0.id) }
        if enabled { remoteDevices.append(contentsOf: Self.sampleRemoteDevices) }
    }

    // MARK: - Persistence

    /// Writes the persisted subset of state. Transient UI flags and all Private Space contents are
    /// never saved. History lives in `history_entries`, and only rows that changed since the last
    /// load or save are written, in the same transaction as the snapshot. No-op without storage.
    public func saveState() throws {
        privateSpaceGate.attemptPersist()
        guard let storage else { return }
        let hidden = Self.privateSpaceIDs(spaces)
        var rows = persistedHistory?.rows
        var changes = HistoryChanges(upserts: [], deletes: [], replace: false)
        // History untouched since the last load or save (still the same buffer) compares in O(1).
        if persistedHistory?.hidden != hidden || persistedHistory?.source != history {
            // Until this save lands the table is unknown, so a failed write makes the next one replace it.
            persistedHistory = nil
            changes = Self.historyChanges(history, hidden: hidden, rows: &rows)
        }
        var snapshot = Snapshot(
            profiles: profiles, spaces: spaces, tabs: tabs, folders: folders, laterItems: laterItems,
            history: history, sitePolicies: sitePolicies, routeRules: routeRules, activeSpaceID: activeSpaceID,
            activeTabIDBySpace: activeTabIDBySpace, splitSessionBySpace: splitSessionBySpace, peekURL: peekURL,
            layoutMode: layoutMode, shortcutPreset: shortcutPreset, trustDialMode: defaultTrustDialMode,
            modelTier: modelTier, askModel: defaultAskModel, keepOnThisMac: keepOnThisMac,
            allowUnattendedPurchases: allowUnattendedPurchases,
            providerConfigs: providerConfigs,
            linkedDevices: linkedDevices,
            allowRemoteHosting: allowRemoteHosting,
            routines: routines,
            remoteDevices: allowSampleRemoteDevices ? remoteDevices : [],
            recentlyClosed: recentlyClosed, askMessages: askMessages, actionTimeline: actionTimeline,
            watchedURLs: Array(watchedURLs).sorted(),
            pageVisitMemory: pageVisitMemory,
            siteVerbTracker: siteVerbTracker
        )
        snapshot.stripPrivateState()
        // History rows live in their own table; the empty array keeps older builds' decoder happy.
        snapshot.history = []
        // Unescaped slashes keep URL-heavy snapshots smaller and ~13% faster to decode; old snapshots still load.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        try storage.saveSnapshot(
            encoder.encode(snapshot), key: Self.snapshotKey,
            upsertingHistory: changes.upserts, deletingHistorySeqs: changes.deletes, replaceHistory: changes.replace
        )
        persistedHistory = PersistedHistory(source: history, hidden: hidden, rows: rows ?? [:])
    }

    /// Restores the last saved state. Returns false when nothing has been saved yet, or when the database
    /// was damaged and has been set aside (as `<path>.corrupt`) for a fresh one. History comes from
    /// `history_entries`; a pre-table snapshot's inline history loads instead and migrates into the table
    /// on the next save. An undecodable snapshot throws after its bytes are kept under
    /// `browser-state.corrupt` and history loads alone, so the next save destroys neither.
    @discardableResult
    public func loadState() throws -> Bool {
        guard let storage else { return false }
        let data: Data?
        let rows: [HistoryRow]
        do {
            data = try storage.loadSnapshot(key: Self.snapshotKey)
            rows = data == nil ? [] : try storage.loadHistory()
        } catch let error as StorageError where error.isCorruption {
            // Writes into the damaged file would fail as well, so storage would never work again.
            try storage.recoverFromCorruption()
            persistedHistory = nil
            return false
        }
        guard let data else { return false }
        let stored = rows.map(\.entry)
        func persisted(_ spaces: [BrowserSpace]) -> PersistedHistory {
            PersistedHistory(
                source: stored, hidden: Self.privateSpaceIDs(spaces),
                rows: Dictionary(rows.lazy.map { ($0.entry.id, $0) }, uniquingKeysWith: { first, _ in first })
            )
        }
        var s: Snapshot
        do {
            s = try JSONDecoder().decode(Snapshot.self, from: data)
        } catch {
            // The next save overwrites the snapshot and would replace the intact history table with the defaults.
            try? storage.saveSnapshot(data, key: Self.snapshotKey + ".corrupt")
            history = stored
            persistedHistory = persisted(spaces)
            throw error
        }
        if !rows.isEmpty { s.history = stored }
        s.stripPrivateState()  // Snapshots written before private stripping may still hold private tabs.
        persistedHistory = persisted(s.spaces)
        profiles = s.profiles
        spaces = s.spaces
        tabs = s.tabs
        folders = s.folders
        laterItems = s.laterItems
        history = s.history
        sitePolicies = s.sitePolicies
        routeRules = s.routeRules
        activeSpaceID = s.activeSpaceID
        activeTabIDBySpace = s.activeTabIDBySpace
        splitSessionBySpace = s.splitSessionBySpace
        peekURL = s.peekURL
        layoutMode = s.layoutMode
        shortcutPreset = s.shortcutPreset
        defaultTrustDialMode = s.trustDialMode
        modelTier = s.modelTier
        defaultAskModel = s.askModel
        keepOnThisMac = s.keepOnThisMac
        allowUnattendedPurchases = s.allowUnattendedPurchases
        providerConfigs = s.providerConfigs
        linkedDevices = s.linkedDevices
        deviceLiveStates = [:]
        allowRemoteHosting = s.allowRemoteHosting
        selectedAskDeviceID = nil
        isAskExpanded = false
        isGeneralChatMode = false
        routines = s.routines
        remoteDevices = allowSampleRemoteDevices
            ? s.remoteDevices
            : s.remoteDevices.filter { !Self.sampleDeviceIDs.contains($0.id) }
        for dev in linkedDevices {
            syncRemoteDeviceProjection(for: dev.id)
        }
        recentlyClosed = s.recentlyClosed
        askMessages = s.askMessages
        actionTimeline = s.actionTimeline
        watchedURLs = Set(s.watchedURLs)
        // Honest stale badge on relaunch: persisted watches are paused until live polling resumes.
        for watchedURL in watchedURLs {
            setWatchBadge(TabWatchBadge(state: .stale, text: "Paused"), for: watchedURL)
        }
        pageVisitMemory = s.pageVisitMemory
        siteVerbTracker = s.siteVerbTracker
        repairFolderMembership()
        selectSpace(activeSpaceID)
        if let restoredPeek = s.peekURL { openPeek(url: restoredPeek) }
        syncLivePageBudget()
        return true
    }

    // MARK: - Private helpers

    private nonisolated static func privateSpaceIDs(_ spaces: [BrowserSpace]) -> Set<UUID> {
        Set(spaces.lazy.filter { $0.kind == .private }.map(\.id))
    }

    private struct PersistedHistory {
        /// The array last written. Holding the same buffer makes the unchanged check O(1).
        var source: [HistoryEntry]
        var hidden: Set<UUID>
        var rows: [UUID: HistoryRow]
    }

    struct HistoryChanges: Equatable {
        var upserts: [HistoryRow]
        var deletes: [Int64]
        var replace: Bool
    }

    /// Updates `rows` (the table's contents, nil when unknown) to match `history` minus Private Space
    /// entries, and returns the writes that do the same on disk. Walking oldest to newest, a row keeps
    /// its `seq` while seqs still rise and otherwise takes the next one, so seqs stay unique and moving
    /// a revisited entry to the front rewrites only that row (deleting its old seq). An unknown table,
    /// or one with no row left, is replaced wholesale. Entry ids are assumed unique, as `HistoryEntry`
    /// mints a UUID each.
    nonisolated static func historyChanges(_ history: [HistoryEntry], hidden: Set<UUID>, rows: inout [UUID: HistoryRow]?) -> HistoryChanges {
        let known = rows != nil
        var table = rows ?? [:]
        rows = nil  // drop the caller's reference so `table` mutates in place
        let priorCount = table.count
        var upserts: [HistoryRow] = []
        var deletes: [Int64] = []
        var retained = 0
        var seq: Int64 = 0
        for entry in history.reversed() where !hidden.contains(entry.spaceID) {
            if let index = table.index(forKey: entry.id) {
                let prior = table.values[index]
                retained += 1
                seq = prior.seq > seq ? prior.seq : seq + 1
                let row = HistoryRow(entry: entry, seq: seq)
                if row != prior {
                    if row.seq != prior.seq { deletes.append(prior.seq) }
                    table.values[index] = row
                    upserts.append(row)
                }
            } else {
                seq += 1
                let row = HistoryRow(entry: entry, seq: seq)
                table[entry.id] = row
                upserts.append(row)
            }
        }
        let replace = !known || (retained == 0 && priorCount > 0)
        if retained < priorCount {
            let current = Set(history.lazy.filter { !hidden.contains($0.spaceID) }.map(\.id))
            let stale = table.filter { !current.contains($0.key) }
            for (id, row) in stale {
                table[id] = nil
                deletes.append(row.seq)
            }
        }
        rows = table
        return HistoryChanges(upserts: upserts, deletes: replace ? [] : deletes, replace: replace)
    }

    private struct Snapshot: Codable {
        var profiles: [BrowserProfile]
        var spaces: [BrowserSpace]
        var tabs: [BrowserTab]
        var folders: [TabFolder]
        var laterItems: [LaterItem]
        var history: [HistoryEntry]
        var sitePolicies: [SitePolicy]
        var routeRules: [RouteRule]
        var activeSpaceID: UUID
        var activeTabIDBySpace: [UUID: UUID]
        var splitSessionBySpace: [UUID: SplitSession]
        var peekURL: URL?
        var layoutMode: LayoutMode
        var shortcutPreset: ShortcutPreset
        var trustDialMode: TrustDialMode
        var modelTier: ModelTier
        var askModel: AskModelSelection
        var keepOnThisMac: Bool
        var allowUnattendedPurchases: Bool
        var providerConfigs: [String: HarnessProviderConfig]
        var linkedDevices: [LinkedDevice]
        var allowRemoteHosting: Bool
        var routines: [OhmRoutine]
        var remoteDevices: [RemoteDeviceState]
        var recentlyClosed: [BrowserTab]
        var askMessages: [AskMessage]
        var actionTimeline: [ActionTimelineEntry]
        var watchedURLs: [String]
        var pageVisitMemory: PageVisitMemoryStore
        var siteVerbTracker: SiteVerbTracker

        init(
            profiles: [BrowserProfile], spaces: [BrowserSpace], tabs: [BrowserTab], folders: [TabFolder],
            laterItems: [LaterItem], history: [HistoryEntry], sitePolicies: [SitePolicy], routeRules: [RouteRule],
            activeSpaceID: UUID, activeTabIDBySpace: [UUID: UUID], splitSessionBySpace: [UUID: SplitSession],
            peekURL: URL?, layoutMode: LayoutMode, shortcutPreset: ShortcutPreset, trustDialMode: TrustDialMode,
            modelTier: ModelTier, askModel: AskModelSelection = .auto, keepOnThisMac: Bool,
            allowUnattendedPurchases: Bool = false,
            providerConfigs: [String: HarnessProviderConfig] = [:],
            linkedDevices: [LinkedDevice] = [],
            allowRemoteHosting: Bool = false,
            routines: [OhmRoutine] = [],
            remoteDevices: [RemoteDeviceState],
            recentlyClosed: [BrowserTab], askMessages: [AskMessage], actionTimeline: [ActionTimelineEntry],
            watchedURLs: [String],
            pageVisitMemory: PageVisitMemoryStore = PageVisitMemoryStore(),
            siteVerbTracker: SiteVerbTracker = SiteVerbTracker()
        ) {
            self.profiles = profiles; self.spaces = spaces; self.tabs = tabs; self.folders = folders
            self.laterItems = laterItems; self.history = history; self.sitePolicies = sitePolicies
            self.routeRules = routeRules; self.activeSpaceID = activeSpaceID
            self.activeTabIDBySpace = activeTabIDBySpace; self.splitSessionBySpace = splitSessionBySpace
            self.peekURL = peekURL; self.layoutMode = layoutMode; self.shortcutPreset = shortcutPreset
            self.trustDialMode = trustDialMode; self.modelTier = modelTier; self.askModel = askModel; self.keepOnThisMac = keepOnThisMac
            self.allowUnattendedPurchases = allowUnattendedPurchases
            self.providerConfigs = providerConfigs
            self.linkedDevices = linkedDevices
            self.allowRemoteHosting = allowRemoteHosting
            self.routines = routines
            self.remoteDevices = remoteDevices; self.recentlyClosed = recentlyClosed
            self.askMessages = askMessages; self.actionTimeline = actionTimeline; self.watchedURLs = watchedURLs
            self.pageVisitMemory = pageVisitMemory; self.siteVerbTracker = siteVerbTracker
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            profiles = try c.decode([BrowserProfile].self, forKey: .profiles)
            spaces = try c.decode([BrowserSpace].self, forKey: .spaces)
            tabs = try c.decode([BrowserTab].self, forKey: .tabs)
            folders = try c.decode([TabFolder].self, forKey: .folders)
            laterItems = try c.decode([LaterItem].self, forKey: .laterItems)
            history = try c.decode([HistoryEntry].self, forKey: .history)
            sitePolicies = try c.decode([SitePolicy].self, forKey: .sitePolicies)
            routeRules = try c.decode([RouteRule].self, forKey: .routeRules)
            activeSpaceID = try c.decode(UUID.self, forKey: .activeSpaceID)
            activeTabIDBySpace = try c.decode([UUID: UUID].self, forKey: .activeTabIDBySpace)
            splitSessionBySpace = try c.decode([UUID: SplitSession].self, forKey: .splitSessionBySpace)
            peekURL = try c.decodeIfPresent(URL.self, forKey: .peekURL)
            layoutMode = try c.decode(LayoutMode.self, forKey: .layoutMode)
            shortcutPreset = try c.decode(ShortcutPreset.self, forKey: .shortcutPreset)
            trustDialMode = try c.decode(TrustDialMode.self, forKey: .trustDialMode)
            modelTier = try c.decode(ModelTier.self, forKey: .modelTier)
            askModel = try c.decodeIfPresent(AskModelSelection.self, forKey: .askModel) ?? .auto
            keepOnThisMac = try c.decode(Bool.self, forKey: .keepOnThisMac)
            allowUnattendedPurchases = try c.decodeIfPresent(Bool.self, forKey: .allowUnattendedPurchases) ?? false
            providerConfigs = try c.decodeIfPresent([String: HarnessProviderConfig].self, forKey: .providerConfigs) ?? [:]
            linkedDevices = try c.decodeIfPresent([LinkedDevice].self, forKey: .linkedDevices) ?? []
            allowRemoteHosting = try c.decodeIfPresent(Bool.self, forKey: .allowRemoteHosting) ?? false
            routines = try c.decodeIfPresent([OhmRoutine].self, forKey: .routines) ?? []
            remoteDevices = try c.decode([RemoteDeviceState].self, forKey: .remoteDevices)
            recentlyClosed = try c.decode([BrowserTab].self, forKey: .recentlyClosed)
            askMessages = try c.decodeIfPresent([AskMessage].self, forKey: .askMessages) ?? []
            actionTimeline = try c.decodeIfPresent([ActionTimelineEntry].self, forKey: .actionTimeline) ?? []
            watchedURLs = try c.decodeIfPresent([String].self, forKey: .watchedURLs) ?? []
            pageVisitMemory = try c.decodeIfPresent(PageVisitMemoryStore.self, forKey: .pageVisitMemory) ?? PageVisitMemoryStore()
            siteVerbTracker = try c.decodeIfPresent(SiteVerbTracker.self, forKey: .siteVerbTracker) ?? SiteVerbTracker()
        }

        /// Drops everything that belongs to a Private Space, moves the active Space off a private one,
        /// and locks every Private Space, so a restored session starts with nothing private on screen.
        mutating func stripPrivateState() {
            let hidden = Set(spaces.filter { $0.kind == .private }.map(\.id))
            for index in spaces.indices where hidden.contains(spaces[index].id) { spaces[index].isLocked = true }
            guard !hidden.isEmpty else { return }
            let hiddenTabIDs = Set(tabs.filter { hidden.contains($0.spaceID) }.map(\.id))
                .union(recentlyClosed.filter { hidden.contains($0.spaceID) }.map(\.id))
            func urls(_ isHidden: Bool) -> [String] {
                tabs.compactMap { hidden.contains($0.spaceID) == isHidden ? $0.urlString : nil }
                    + recentlyClosed.compactMap { hidden.contains($0.spaceID) == isHidden ? $0.urlString : nil }
                    + laterItems.compactMap { hidden.contains($0.spaceID) == isHidden ? $0.urlString : nil }
                    + history.compactMap { hidden.contains($0.spaceID) == isHidden ? $0.urlString : nil }
            }
            var privateOnlyURLs = Set(urls(true))
            if !privateOnlyURLs.isEmpty {
                privateOnlyURLs.subtract(urls(false))
                watchedURLs.removeAll { privateOnlyURLs.contains($0) }
            }
            tabs.removeAll { hidden.contains($0.spaceID) }
            recentlyClosed.removeAll { hidden.contains($0.spaceID) }
            folders.removeAll { hidden.contains($0.spaceID) }
            laterItems.removeAll { hidden.contains($0.spaceID) }
            if history.contains(where: { hidden.contains($0.spaceID) }) { history.removeAll { hidden.contains($0.spaceID) } }
            routeRules.removeAll { hidden.contains($0.spaceID) }
            routines.removeAll { hidden.contains($0.spaceID) }
            askMessages.removeAll { msg in
                if let sid = msg.spaceID, hidden.contains(sid) { return true }
                return msg.citations.contains { hiddenTabIDs.contains($0.tabID) }
            }
            actionTimeline.removeAll { entry in
                if let sid = entry.spaceID, hidden.contains(sid) { return true }
                switch entry.undoKind {
                case .reopenTab(let tab): return hidden.contains(tab.spaceID)
                case .toggleShields(let tabID), .switchEngine(let tabID, _), .navigateBack(let tabID, _):
                    return hiddenTabIDs.contains(tabID)
                case .moveSpace(let tabID, let previousSpaceID):
                    return hiddenTabIDs.contains(tabID) || hidden.contains(previousSpaceID)
                case .externalIrreversible:
                    return false
                }
            }
            activeTabIDBySpace = activeTabIDBySpace.filter { !hidden.contains($0.key) }
            splitSessionBySpace = splitSessionBySpace.filter { !hidden.contains($0.key) }
            if hidden.contains(activeSpaceID) {
                peekURL = nil
                activeSpaceID = spaces.first { !hidden.contains($0.id) }?.id ?? activeSpaceID
            }
        }
    }

    private func mutateTab(_ id: UUID, _ body: (inout BrowserTab) -> Void) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        body(&tabs[index])
    }

    /// Ids only: callers need positions, and copying whole tabs here dominated `closeTab`.
    private func visibleTabIDs(in spaceID: UUID) -> [UUID] {
        tabs.compactMap { $0.spaceID == spaceID && $0.archivedAt == nil ? $0.id : nil }
    }

    /// Keeps the active tab for a Space pointing at a visible tab, falling back to the first one.
    private func repairActiveTab(in spaceID: UUID) {
        applySelection(tabSelection(in: spaceID), in: spaceID)
    }

    private func tabSelection(in spaceID: UUID) -> ActiveTabSelection {
        let visible = visibleTabIDs(in: spaceID)
        return ActiveTabSelection(count: visible.count, activeIndex: activeTabIDBySpace[spaceID].flatMap(visible.firstIndex(of:)) ?? -1)
    }

    /// Writes back the proven selection; its laws guarantee `activeIndex` is in range whenever `hasActive`.
    private func applySelection(_ selection: ActiveTabSelection, in spaceID: UUID) {
        let id = selection.hasActive ? visibleTabIDs(in: spaceID)[selection.activeIndex] : nil
        if activeTabIDBySpace[spaceID] != id { activeTabIDBySpace[spaceID] = id }
    }

    /// Runs `remove`, which takes `id` out of `spaceID`'s strip, then lets `ActiveTabSelection` pick the strip's
    /// next focus and `SplitPairingGate` decide the split (a closed pane hands focus to the other pane).
    private func detachTab(_ id: UUID, from spaceID: UUID, _ remove: () -> Void) {
        var selection = tabSelection(in: spaceID)
        if let pos = visibleTabIDs(in: spaceID).firstIndex(of: id) {
            selection.close(at: pos)
        }
        remove()
        let successor = selection.hasActive ? visibleTabIDs(in: spaceID)[selection.activeIndex] : nil
        updateSplit(in: spaceID) { $0.close(closing: $1.handle(id), successor: $1.handle(successor)) }
    }

    /// Steps the Space's `SplitPairingGate` and writes back its focus and pair, keeping the split's ratio.
    private func updateSplit(in spaceID: UUID, _ step: (inout SplitPairingGate, inout SplitHandles) -> Void) {
        var handles = SplitHandles()
        let session = splitSessionBySpace[spaceID]
        var gate = SplitPairingGate(
            active: handles.handle(activeTabIDBySpace[spaceID]),
            primary: handles.handle(session?.primaryTabID), secondary: handles.handle(session?.secondaryTabID)
        )
        step(&gate, &handles)
        let active = handles.id(gate.active)
        if activeTabIDBySpace[spaceID] != active { activeTabIDBySpace[spaceID] = active }
        var next: SplitSession?
        if gate.split, let primary = handles.id(gate.primary), let secondary = handles.id(gate.secondary) {
            next = SplitSession(primaryTabID: primary, secondaryTabID: secondary, splitRatio: session?.splitRatio ?? 0.5)
        }
        if splitSessionBySpace[spaceID] != next { splitSessionBySpace[spaceID] = next }
    }

    /// The saved policy for a URL's site under a Space's profile, if any.
    public func sitePolicy(for url: URL, spaceID: UUID) -> SitePolicy? {
        let profileID = spaces.first { $0.id == spaceID }?.profileID
        let etld1 = PublicSuffix.etldPlusOne(for: url)
        return sitePolicies.first { $0.profileID == profileID && $0.etld1 == etld1 }
    }

    private nonisolated static func result(for tab: BrowserTab, spaceName: String?) -> CommandBarResult {
        let subtitle: String
        if let spaceName {
            subtitle = "\(spaceName) · \(tab.hostDisplay)"
        } else if let why = tab.whyOpened, !why.isEmpty, why.caseInsensitiveCompare(tab.title) != .orderedSame {
            subtitle = "\(why) · \(tab.hostDisplay)"
        } else {
            subtitle = tab.hostDisplay
        }
        return CommandBarResult(
            id: "tab-\(tab.id.uuidString)",
            title: tab.title,
            subtitle: subtitle,
            symbolName: tab.faviconSymbol,
            kind: tab.archivedAt == nil ? .openTab(tab.id) : .archivedTab(tab.id)
        )
    }

    /// Best match across fields: exact > prefix > word prefix > substring. `urlPenalty` lowers the
    /// score of fields after the first one, for URL-style fields that match too easily.
    private nonisolated static func textScore(_ query: String, _ fields: String..., urlPenalty: Int = 0) -> Int {
        var best = 0
        for (index, field) in fields.enumerated() {
            let value = index == 0 ? searchKey(field) : field.lowercased()
            let score: Int
            if value == query { score = 100 }
            else if value.hasPrefix(query) { score = 80 }
            else if let ascii = asciiMatch(value, query) {
                guard ascii.found else { continue }
                score = ascii.wordPrefix ? 60 : 40
            }
            // A word-prefix match implies a substring match, so most fields exit here without splitting.
            else if !value.contains(query) { continue }
            else if value.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(query) }) { score = 60 }
            else { score = 40 }
            best = max(best, index == 0 ? score : score - urlPenalty)
        }
        return best
    }

    /// Substring and word-prefix tests over raw UTF-8, about 25x faster than `String.contains`. Only
    /// for ASCII text, where every byte is its own Character, so the answers match the Character-based
    /// path exactly; a query with CR or LF falls back because "\r\n" is one Character. Nil means fall back.
    nonisolated static func asciiMatch(_ value: String, _ query: String) -> (found: Bool, wordPrefix: Bool)? {
        var value = value, query = query
        return value.withUTF8 { v in
            query.withUTF8 { q -> (found: Bool, wordPrefix: Bool)? in
                guard !q.isEmpty, !v.contains(where: { $0 >= 0x80 }),
                      !q.contains(where: { $0 >= 0x80 || $0 == 0x0A || $0 == 0x0D }) else { return nil }
                func isWordByte(_ byte: UInt8) -> Bool {
                    (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                }
                // A word can only start with the query when the query has no separators in it.
                let queryIsWord = q.allSatisfy(isWordByte)
                var found = false
                var offset = 0
                while v.count - offset >= q.count,
                      let hit = memmem(v.baseAddress! + offset, v.count - offset, q.baseAddress!, q.count) {
                    let position = UnsafeRawPointer(v.baseAddress!).distance(to: hit)
                    found = true
                    guard queryIsWord else { break }
                    if position == 0 || !isWordByte(v[position - 1]) { return (true, true) }
                    offset = position + 1
                }
                return (found, false)
            }
        }
    }

    /// Case- and diacritic-insensitive match key for titles and the query; ASCII text stays on the cheap
    /// `lowercased()` path. URL-style fields skip folding since they are effectively ASCII.
    private nonisolated static func searchKey(_ text: String) -> String {
        var text = text
        let ascii = text.withUTF8 { bytes in !bytes.contains { $0 >= 0x80 } }
        return ascii ? text.lowercased() : text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// True when a Command Bar query reads like a question or task for Ask rather than a short keyword search.
    public nonisolated static func isNaturalLanguageAskQuery(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, !trimmed.hasPrefix("!") else { return false }
        if trimmed.hasSuffix("?") { return true }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if words.count >= 4 { return true }
        let lower = trimmed.lowercased()
        let leadVerbs = [
            "summarize ", "explain ", "compare ", "draft ", "write ", "check ",
            "every morning", "every weekday", "every hour", "whenever ", "/routine ",
            "what ", "why ", "how ", "when ", "where ", "who "
        ]
        return words.count >= 2 && leadVerbs.contains(where: { lower.hasPrefix($0) })
    }

    private nonisolated static func webSearchResult(_ query: String) -> CommandBarResult {
        CommandBarResult(
            id: "search-\(query)", title: "Search for “\(query)”", subtitle: "Web search",
            symbolName: "magnifyingglass", kind: .search(query)
        )
    }

    /// What Return should open for raw address-bar input: a bang's search page, a typed address,
    /// or nil when the input is a web search.
    public nonisolated static func navigationURL(for input: String) -> String? {
        if let (bang, query) = QuickSearchBang.parse(input) { return bang.url(for: query) }
        return addressURL(from: input)
    }

    /// The URL for typed or pasted input that names an address, else nil. Surrounding whitespace, angle
    /// brackets, and quotes are dropped. A bare host needs a dotted name with a lettered TLD that is not a
    /// file extension, an IPv4 address, an IPv6 literal, or `localhost`. Loopback and local-network names
    /// open over `http`, everything else over `https`. The path keeps its case.
    public nonisolated static func addressURL(from raw: String) -> String? {
        var text = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        while let open = text.first, let close = text.last, text.count >= 2,
              ["<>", "\"\"", "''", "\u{201C}\u{201D}", "\u{2018}\u{2019}"].contains(String([open, close])) {
            text = text.dropFirst().dropLast()
        }
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return String(text) }

        let authority = text.prefix { !"/?#".contains($0) }.lowercased()
        let host: Substring
        var port: Substring?
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = authority[authority.index(after: authority.startIndex)..<close]
            let rest = authority[authority.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { return nil }
                port = rest.dropFirst()
            }
            guard host.contains(":"), host.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else { return nil }
        } else {
            let parts = authority.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            host = parts[0]
            port = parts.count > 1 ? parts[1] : nil
        }
        if let port, !(port.utf8.allSatisfy { (0x30...0x39).contains($0) } && (1...65_535).contains(Int(port) ?? 0)) {
            return nil
        }

        let local: Bool
        if host.contains(":") {
            local = true
        } else {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard !labels.contains(where: { $0.isEmpty || !$0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } })
            else { return nil }
            let tld = labels.last!
            if labels.count == 4, labels.allSatisfy({ UInt8($0) != nil }) {
                local = labels[0] == "127" || host == "0.0.0.0"
            } else if tld == "localhost" {
                local = true
            } else {
                guard labels.count >= 2, tld.count >= 2, tld.contains(where: \.isLetter), !fileExtensions.contains(String(tld))
                else { return nil }
                local = localTLDs.contains(String(tld))
            }
        }
        return (local ? "http://" : "https://") + authority + text.dropFirst(authority.count)
    }

    private nonisolated static let localTLDs: Set<String> = ["local", "localhost", "internal", "lan"]
    /// Endings that read as file names (`Node.js`, `main.swift`) and are not real TLDs.
    private nonisolated static let fileExtensions: Set<String> = [
        "js", "mjs", "cjs", "ts", "tsx", "jsx", "json", "html", "htm", "css", "scss", "swift", "kt", "java",
        "cpp", "hpp", "txt", "yml", "yaml", "toml", "lock", "log", "csv", "png", "jpg", "jpeg", "gif", "svg",
        "pdf", "exe", "dll", "plist", "xml", "env"
    ]

    private nonisolated static func result(for command: (id: String, title: String, symbol: String, aliases: [String])) -> CommandBarResult {
        CommandBarResult(
            id: "command-\(command.id)", title: command.title, subtitle: "",
            symbolName: command.symbol, kind: .command(command.id, command.title)
        )
    }

    private static let commandCatalog: [(id: String, title: String, symbol: String, aliases: [String])] = [
        ("reopen-closed", "Reopen closed tab", "arrow.uturn.backward", ["rct", "undo"]),
        ("hold-to-point", "Point at element", "scope", ["point", "pe", "whisper"]),
        ("link-device", "Link a device", "laptopcomputer.and.iphone", ["pair", "device", "ld", "connect"]),
        ("toggle-ask-expanded", "Expand or dock Ask chat", "arrow.up.left.and.arrow.down.right", ["chat", "full", "expand", "general"]),
        ("open-routines", "Routines", "arrow.trianglehead.2.clockwise", ["routine", "schedule", "automate", "cron"]),
        ("archive-stale", "Archive stale tabs", "archivebox", ["ast"]),
        ("toggle-sidebar", "Hide or show sidebar", "sidebar.leading", ["hs", "ss", "fb", "fullbleed"]),
        ("toggle-layout", "Toggle sidebar and toolbar layout", "sidebar.left", ["tl", "ts"]),
        ("split-view", "Toggle split view", "rectangle.split.2x1", ["tsv", "sv", "split"]),
        ("zoom-in", "Zoom in", "plus.magnifyingglass", ["zi"]),
        ("zoom-out", "Zoom out", "minus.magnifyingglass", ["zo"]),
        ("actual-size", "Actual size", "1.magnifyingglass", ["as", "rz"]),
        ("previous-space", "Previous space", "arrow.left.square", ["ps"]),
        ("next-space", "Next space", "arrow.right.square", ["ns"]),
        ("print-page", "Print or save as PDF", "printer", ["print", "pdf"]),
        ("open-extensions", "Extensions, shields, and filter lists", "shield.lefthalf.filled", ["ext"]),
        ("open-doctor", "Open Doctor", "stethoscope", ["od", "doc"]),
        ("open-onboarding", "Open onboarding", "hand.wave", ["oo"])
    ]

    private static let sampleMacBookProID = UUID(uuidString: "5A000000-0000-4000-8000-000000000001")!
    private static let sampleMacMiniID = UUID(uuidString: "5A000000-0000-4000-8000-000000000002")!

    private static var sampleRemoteDevices: [RemoteDeviceState] {
        let sampleSpaceID = UUID(uuidString: "5A000000-0000-4000-8000-0000000000F0")!
        let agentTab = BrowserTab(spaceID: sampleSpaceID, title: "Checkout PR", urlString: "https://github.com/example/storefront/pull/42")
        let docsTab = BrowserTab(spaceID: sampleSpaceID, title: "Vercel docs", urlString: "https://vercel.com/docs")
        return [
            RemoteDeviceState(
                id: sampleMacBookProID,
                name: "MacBook Pro",
                modelSymbol: "MacBookPro18,3",
                linkQuality: .tailnet,
                memoryFootprintMB: 9_120,
                reclaimableMB: 2_048,
                pendingApprovals: [
                    RemoteApprovalRequest(
                        domain: "github.com",
                        actionTitle: "Merge pull request #42",
                        targetButtonTitle: "Merge pull request",
                        impactSummary: "Merges storefront checkout changes into main.",
                        reversibility: .siteCanUndo,
                        editableFields: ["commit": "Fix checkout total rounding"],
                        modelNote: "Tests passed on the preview branch."
                    )
                ],
                agents: [
                    RemoteAgentSummary(
                        providerName: "Claude Code", label: "Refactor checkout flow",
                        status: "Running tests", isRunning: true, diffStat: "+42 −7"
                    )
                ],
                previewPorts: [RemotePreviewPort(projectName: "storefront", branch: "feature/cart", ports: [3000])],
                spaces: ["Work": [agentTab]]
            ),
            RemoteDeviceState(
                id: sampleMacMiniID,
                name: "Mac mini",
                modelSymbol: "Macmini9,1",
                linkQuality: .lan,
                memoryFootprintMB: 5_400,
                reclaimableMB: 1_100,
                agents: [],
                overnightSummary: "Finished 3 nightly builds. Nothing needs you.",
                spaces: ["Personal": [docsTab]]
            )
        ]
    }
}

/// Numbers tab ids 1, 2, … for `SplitPairingGate`, which reasons over integers; 0 means no tab.
private struct SplitHandles {
    private var ids: [UUID] = []

    mutating func handle(_ id: UUID?) -> Int {
        guard let id else { return 0 }
        if let index = ids.firstIndex(of: id) { return index + 1 }
        ids.append(id)
        return ids.count
    }

    func id(_ handle: Int) -> UUID? { handle > 0 && handle <= ids.count ? ids[handle - 1] : nil }
}

private extension SplitSession {
    func contains(_ tabID: UUID) -> Bool {
        primaryTabID == tabID || secondaryTabID == tabID
    }
}

/// Safe recursive-descent arithmetic evaluator for inline Command Bar math (no NSExpression crashes).
private struct ArithmeticParser {
    private let chars: [Character]
    private var idx: Int = 0

    init(_ input: String) {
        self.chars = Array(input)
    }

    var isAtEnd: Bool {
        mutating get {
            skipWhitespace()
            return idx >= chars.count
        }
    }

    private mutating func skipWhitespace() {
        while idx < chars.count, chars[idx] == " " || chars[idx] == "\t" {
            idx += 1
        }
    }

    private mutating func peek() -> Character? {
        skipWhitespace()
        return idx < chars.count ? chars[idx] : nil
    }

    mutating func parseExpression() -> Double? {
        guard var lhs = parseTerm() else { return nil }
        while let op = peek(), op == "+" || op == "-" {
            idx += 1
            guard let rhs = parseTerm() else { return nil }
            lhs = (op == "+") ? (lhs + rhs) : (lhs - rhs)
        }
        return lhs
    }

    private mutating func parseTerm() -> Double? {
        guard var lhs = parsePower() else { return nil }
        while let op = peek(), op == "*" || op == "/" || op == "%" {
            idx += 1
            guard let rhs = parsePower() else { return nil }
            switch op {
            case "*": lhs *= rhs
            case "/":
                guard rhs != 0 else { return nil }
                lhs /= rhs
            case "%":
                guard rhs != 0 else { return nil }
                lhs = lhs.truncatingRemainder(dividingBy: rhs)
            default: break
            }
        }
        return lhs
    }

    private mutating func parsePower() -> Double? {
        guard let base = parseUnary() else { return nil }
        if peek() == "^" {
            idx += 1
            guard let exp = parsePower() else { return nil }
            return pow(base, exp)
        }
        return base
    }

    private mutating func parseUnary() -> Double? {
        if let ch = peek(), ch == "+" || ch == "-" {
            idx += 1
            guard let val = parseUnary() else { return nil }
            return ch == "-" ? -val : val
        }
        return parsePrimary()
    }

    private mutating func parsePrimary() -> Double? {
        guard let ch = peek() else { return nil }
        if ch == "(" {
            idx += 1
            guard let inner = parseExpression(), peek() == ")" else { return nil }
            idx += 1
            return inner
        }
        let start = idx
        var sawDot = false
        var sawDigit = false
        while idx < chars.count {
            let c = chars[idx]
            if c.isNumber {
                sawDigit = true
                idx += 1
            } else if c == "." && !sawDot {
                sawDot = true
                idx += 1
            } else {
                break
            }
        }
        guard sawDigit else { return nil }
        return Double(String(chars[start..<idx]))
    }
}
