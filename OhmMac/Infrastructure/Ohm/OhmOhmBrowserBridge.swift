import AppKit
import OhmAgentRuntime
import OhmCore
import OhmMemory
import OhmPageProbe
import Synchronization
import UniformTypeIdentifiers

/// Ohm's browser tools over Ohm: Ask's agents see and drive the tabs of
/// the person's own Spaces through it, the same on WebKit and Chromium,
/// since every page script runs in the page's agent world through
/// `EnginePage`, and clicks, hovers, typing and keys reach the page as the
/// engine's trusted input. A locked Space, a private window and a tab showing
/// one of Ohm's own views stay out of reach, and Ohm's dispatcher asks the
/// person before any action its trust dial holds back.
///
/// Reading a tab leaves it as the person has it. What moves a tab they can see
/// waits for a pause in their own use of it, stops when they touch it, and
/// says so in the window; what needs exploring goes in a hidden copy.
///
/// A tab Ask works on renders and keeps its console and network for Ask until
/// the turn ends; nothing of it exists before.
@MainActor
final class OhmOhmBrowserBridge: OhmBrowserBridge {
    // MARK: - Static Variables

    private static let scriptTimeout: Duration = .seconds(15)
    /// An agent's own script may wait for something to happen, until the person stops it.
    private static let customScriptTimeout: Duration = .seconds(3600)
    private static let loadTimeout: Duration = .seconds(8)
    private static let inputTimeout: Duration = .seconds(10)
    /// How long a visible action waits for the person to pause.
    private static let patience: Duration = .seconds(8)
    /// How often the window says again that an agent is using its page.
    private static let noticeInterval: Duration = .seconds(6)
    private static let customScriptMessage =
        "Refused to autofill into a document where custom agent JavaScript has run. Reload the page first."
    private static let untrustedNote =
        "The page's engine took the input as script events, which some pages ignore. If nothing changed, try another way."
    private static let uploadNote =
        "The page has the files and may still be sending them. Look again before you say how it went."
    /// Process-wide snapshot generation state shared across all bridge instances
    /// because the in-page probe owns one ref map per tab.
    private static var nextSnapshotGeneration = 0
    private static var latestGenerationByTab: [UUID: Int] = [:]

    // MARK: - Variables

    unowned let application: BrowserMacApplication
    /// What questions and the vault's log call this bridge's agent, and the
    /// client that tells it from Ohm's other ones.
    private let agentName: String
    private let agentClient: String?
    /// Whose tabs the ones this bridge opens are, which the core keeps with each: an Ask chat's, or a connection's.
    private let agentID: UUID
    /// The Space the agent opens its tabs in, which stays put while the person looks around in others. Nil opens them
    /// in the Space the front window shows.
    var homeSpaceID: UUID?
    /// Whether this is Ask's own bridge, the only one Full Access lets sign in by itself.
    var isAsk: Bool { agentClient == nil }
    /// Whether a question this Mac asks its owner reaches the person the agent works for.
    private var isPersonHere: Bool { application.ohm.intelligence?.ask.isPersonHere(for: agentID) ?? true }
    /// Who uses the vault here. Full Access counts only while this Mac is in it and the chat's folder doesn't hold it
    /// back.
    var vaultAsker: VaultAsker {
        guard isAsk else { return .agent }
        return application.vault.isInFullAccess() && trust(of: agentID).dial == .handsFree ? .fullAccess : .ask
    }
    /// The refs and outline of each tab's latest snapshot observed by this bridge.
    private var refs: [UUID: [PageRef]] = [:]
    private var trees: [UUID: String] = [:]
    /// What Ask holds of each tab's page this turn, by the engine page's ID:
    /// rendering, and its console and network.
    private var held: [UUID: UUID] = [:]
    private var observed: [UUID: UUID] = [:]
    /// The console and network sequence each tab's reads start after.
    private var consoleRead: [UUID: Int64] = [:]
    private var networkRead: [UUID: Int64] = [:]
    /// Engine pages and document tokens where custom agent scripts ran (kept in Swift so `.page` never sees a marker).
    private var customScriptDocuments: [UUID: Set<Int>] = [:]
    let hiddenCopies = OhmHiddenCopies()
    /// What each page in use asks, which this agent answers, and its frames of other sites as its last outline had them.
    private var desks: [UUID: OhmPageDesk] = [:]
    private var frames: [UUID: [any EnginePageFrame]] = [:]
    private let personActivity = OhmPersonActivity()
    /// Whose hands are on each tab the person can see, when its page was last
    /// moved for them, and when the window last said so.
    private var gates: [UUID: VisiblePageGate] = [:]
    var lastMoved: [UUID: ContinuousClock.Instant] = [:]
    /// The sign-ins that wait for the person's answer, by tab.
    var signIns: [UUID: AgentSignIn] = [:]
    private var lastNotice: ContinuousClock.Instant?
    /// The tabs its pointer shows in.
    private var marked: Set<UUID> = []
    /// The turn is over, and nothing it left running reaches a page.
    private var isReleased = false
    private static let maxWarmAgentTabs = 6
    private static let idleAgentTabTTL: Duration = .seconds(600)
    private static let freshAgentTabGrace: Duration = .seconds(30)
    private static var lastTouchedByTab: [UUID: ContinuousClock.Instant] = [:]

    /// Whether what it opens is the person's, as with an `ohm` command they ran, which is over before the next one
    /// works in the tab. A script's own tabs stay its own while it runs.
    private let opensForPerson: Bool
    /// When true, background tabs opened by this bridge stay in `TabPlacement.Agent` after disconnect (for CLI reuse).
    let keepsBackgroundAgentTabs: Bool
    var isRunningScript = false
    /// The tabs still opening, which the agent hasn't been told of.
    private var opening: Set<UUID> = []
    /// Whether its connection is over, after which a call still under way opens nothing, since nothing would close it.
    private var hasEnded = false
    /// Stops this and every other command line agent, for one of them.
    var stopAgents: (@MainActor () -> Void)?
    /// Told each tab the agent works in, as it does.
    var onWork: ((UUID) -> Void)?

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, agentName: String = String(localized: "Ask"), agentClient: String? = nil,
        agentID: UUID = UUID(), opensForPerson: Bool = false, keepsBackgroundAgentTabs: Bool = false
    ) {
        self.application = application
        self.opensForPerson = opensForPerson
        self.keepsBackgroundAgentTabs = keepsBackgroundAgentTabs
        self.agentName = agentName
        self.agentClient = agentClient
        self.agentID = agentID
    }

    /// A bridge of the same kind for the tabs of chat `threadID` alone.
    func hand(for threadID: UUID) -> OhmOhmBrowserBridge {
        OhmOhmBrowserBridge(application: application, agentName: agentName, agentClient: agentClient, agentID: threadID)
    }

    // MARK: - Actions - Turns

    /// Lets the agent reach pages again, as its next turn starts.
    func begin() { isReleased = false }

    /// Lets go of every tab Ask held, as its last turn ends: pages stop
    /// rendering and keeping activity for it.
    func release() {
        isReleased = true
        for (tabID, pageID) in held where agentEnginePage(tabID)?.id == pageID {
            agentEnginePage(tabID)?.holdRendering(false, size: .zero)
        }
        for (tabID, pageID) in observed where agentEnginePage(tabID)?.id == pageID {
            agentEnginePage(tabID)?.observeActivity(false)
        }
        for desk in desks.values { desk.close() }
        desks.removeAll()
        frames.removeAll()
        held.removeAll()
        observed.removeAll()
        consoleRead.removeAll()
        networkRead.removeAll()
        hiddenCopies.closeAll()
        personActivity.stop()
        gates.removeAll()
        lastMoved.removeAll()
        for tabID in marked { OhmPageMarks.shared.marks[tabID] = nil }
        marked.removeAll()
        onWork = nil
    }

    /// Closes the agent's own tabs as its connection ends, but leaves the person one they are looking at.
    func closeOwnTabs() {
        hasEnded = true
        application.browser.closeAgentTabs(of: agentID, keepingShown: true)
        // No window may be open to let their pages go.
        application.pages.reconcile()
    }

    /// Gives the person the tabs the agent opened and left open, but not the `borrowed` ones a script still has.
    func keepOwnTabs(except borrowed: Set<UUID> = []) {
        let leaving = borrowed.union(opening)
        for space in spaces() {
            for tab in space.tabs.models where tab.agentID == agentID && !leaving.contains(tab.id) {
                keep(tab.id, in: space)
            }
        }
    }

    private func keep(_ tabID: UUID, in space: SpaceModel) {
        (normalWindowModels(over: space).first?.browser ?? application.browser).keepAgentTab(tabID, in: space.id)
    }

    // MARK: - Actions - Tabs

    /// The tabs the person took out of the chat this bridge works for.
    lazy var takenOut: @MainActor () -> Set<UUID> = { [unowned self] in
        isAsk ? application.ohm.intelligence?.ask.takenOut(of: agentID).tabIDs ?? [] : []
    }

    func takenOutTabs() async -> Set<UUID> { takenOut() }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        let active = await activeTabID()
        let takenOut = takenOut()
        return spaces().flatMap { space in
            space.tabs.models.filter {
                $0.nativeView == nil && ($0.placement.isPersons || $0.agentID == agentID) && !takenOut.contains($0.id)
            }.map {
                summary(of: $0, in: space, activeID: active)
            }
        } + hiddenCopies.ids.compactMap(copySummary)
    }

    func activeTabID() async -> UUID? {
        guard let browser = activeBrowser,
            let space = browser.shownSpace, !application.spaceAccess.isLocked(space),
            let selected = browser.selectedTabID(in: space.id),
            let tab = space.shownTab(selected), tab.nativeView == nil
        else { return nil }
        return selected
    }

    func listSpaces() async -> [AgentSpaceSummary] {
        let shown = activeBrowser?.shownSpace?.id
        return spaces().map {
            AgentSpaceSummary(
                id: $0.id, name: $0.settings.name, isActive: $0.id == shown, tabCount: $0.tabs.models.count)
        }
    }

    /// Reaps forgotten unseen `TabPlacement.Agent` tabs owned by this agent (or all agents under memory pressure).
    func reapIdleAgentTabs(in space: SpaceModel? = nil, keeping keepID: UUID? = nil, aggressively: Bool = false) {
        let now = ContinuousClock.now
        let targetSpaces = space.map { [$0] } ?? spaces()
        for targetSpace in targetSpaces {
            let candidates = targetSpace.tabs.models.filter { tab in
                guard tab.placement == .agent, tab.id != keepID, !isShown(tab.id), !opening.contains(tab.id) else {
                    return false
                }
                guard aggressively || tab.agentID == agentID else { return false }
                guard desks[tab.id]?.question == nil else { return false }
                return true
            }
            let sorted = candidates.sorted {
                (Self.lastTouchedByTab[$0.id] ?? .now) < (Self.lastTouchedByTab[$1.id] ?? .now)
            }
            let overflow = max(0, sorted.count - (aggressively ? 0 : Self.maxWarmAgentTabs))
            let store = normalWindowModels(over: targetSpace).first?.browser ?? activeBrowser
            var closedAny = false
            for (idx, tab) in sorted.enumerated() {
                let touched = Self.lastTouchedByTab[tab.id]
                let isFresh = touched.map { now - $0 < Self.freshAgentTabGrace } ?? false
                let isExpired = touched.map { now - $0 > Self.idleAgentTabTTL } ?? false
                guard aggressively || isExpired || (idx < overflow && !isFresh) else { continue }
                if store?.closeSessionTab(tab.id, in: targetSpace.id) == true {
                    Self.lastTouchedByTab.removeValue(forKey: tab.id)
                    forget(tab.id)
                    application.vault.clearTrackedSecrets(forTab: tab.id)
                    closedAny = true
                }
            }
            if closedAny { application.pages.reconcile() }
        }
    }

    private func touchAgentTab(_ id: UUID) {
        Self.lastTouchedByTab[id] = .now
    }

    /// Opens `url` among the agent's own tabs, which takes nothing from the person: the core shows it in no window. A
    /// command's becomes theirs once it loads.
    /// Only a request to see it, which the dispatcher checks, shows it.
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        guard !hasEnded, let space = workingSpace, !application.spaceAccess.isLocked(space),
            let store = normalWindowModels(over: space).first?.browser ?? activeBrowser
        else { throw BrowserBridgeError.navigationFailed(url.absoluteString) }
        // Reuse an existing idle background agent tab at the same URL instead of opening a duplicate.
        if background,
            let reusable = space.tabs.models.first(where: {
                $0.placement == .agent && $0.agentID == agentID && $0.url == url.absoluteString
                    && !isShown($0.id) && desks[$0.id]?.question == nil
            })
        {
            touchAgentTab(reusable.id)
            reapIdleAgentTabs(in: space, keeping: reusable.id)
            return summary(of: reusable, in: space, activeID: await activeTabID())
        }
        guard let id = store.openAgentTab(url, for: agentID, in: space.id) else {
            throw BrowserBridgeError.navigationFailed(url.absoluteString)
        }
        touchAgentTab(id)
        opening.insert(id)
        defer { opening.remove(id) }
        if !background { _ = await focusTab(id: id) }
        // No window loads a tab behind the one shown, so the agent's page does.
        if let page = try? page(id) {
            await settle(page)
            // A tab that never showed a document has no title or text to ask for.
            if background, page.committedNavigationCount == 0, page.live.failure != nil {
                _ = await closeTab(id: id)
                throw BrowserBridgeError.navigationFailed("\(url.absoluteString) did not load.")
            }
        }
        if opensForPerson, !isRunningScript, !background { keep(id, in: space) }
        if background { reapIdleAgentTabs(in: space, keeping: id) }
        guard let (space, tab) = locate(id) else { throw BrowserBridgeError.tabNotFound(id) }
        return summary(of: tab, in: space, activeID: await activeTabID())
    }

    /// Opens `url` in a hidden copy with the profile, Space and engine of the
    /// tab `source`, or of the tab shown. A copy whose Space locks stays out of
    /// reach like any page there.
    func openHiddenCopy(of url: URL, like source: UUID?) async throws -> AgentTabSummary {
        let space = source.flatMap(self.space(of:)) ?? workingSpace
        guard !hasEnded, let space, !application.spaceAccess.isLocked(space),
            !frontmostWindowIsPrivate || source != nil,
            let id = hiddenCopies.open(
                url, in: space, pool: normalWindowModels(over: space).first?.pages ?? application.pages,
                like: source.flatMap { application.pages.residentPage(ofTab: $0) })
        else { throw BrowserBridgeError.navigationFailed(url.absoluteString) }
        do {
            let copy = try page(id)
            await settle(copy)
            await silence(copy)
            guard copy.committedNavigationCount > 0 || copy.live.failure == nil else {
                throw BrowserBridgeError.navigationFailed("\(url.absoluteString) did not load.")
            }
        } catch {
            hiddenCopies.close(id)
            throw error
        }
        guard let summary = copySummary(id) else { throw BrowserBridgeError.tabNotFound(id) }
        return summary
    }

    /// Closes tab `id`, but never one of the agent's own that a window shows: the person is looking at it.
    func closeTab(id: UUID) async -> Bool {
        if hiddenCopies.close(id) {
            forget(id)
            held[id] = nil
            observed[id] = nil
            return true
        }
        guard let (space, tab) = locate(id), !(tab.agentID == agentID && isShown(id)),
            let target = normalWindowModels(over: space).first?.browser ?? activeBrowser,
            !target.isPrivateBrowsing,
            // A page of the agent's own goes without asking the person whether it may.
            tab.agentID == agentID ? target.closeSessionTab(id, in: space.id) : target.closeTab(id, in: space.id)
        else { return false }
        application.pages.reconcile()
        forget(id)
        application.vault.clearTrackedSecrets(forTab: id)
        return true
    }

    func focusTab(id: UUID) async -> Bool {
        guard let (space, _) = locate(id) else { return false }
        if let shown = await activeTabID(), shown != id, let page = application.pages.residentPage(ofTab: shown),
            (try? await takeTurn(on: page, tabID: shown)) == nil
        {
            return false
        }
        if let shown = await activeTabID() { gates[shown]?.end() }
        let window = normalWindowModels(over: space).first
        guard let target = window?.browser ?? activeBrowser, !target.isPrivateBrowsing else { return false }
        // Keep the user in their current Sub-Space when focusing a shared pinned tab shown there.
        let targetSpaceID: UUID
        if let shown = target.shownSpace, !application.spaceAccess.isLocked(shown), shown.shownTab(id) != nil {
            targetSpaceID = shown.id
        } else {
            targetSpaceID = space.id
        }
        target.selectSpace(targetSpaceID)
        target.selectTab(id)
        window?.pages.select()
        return true
    }

    /// Moves tab `tabID`'s page to another engine than the default for
    /// `compatibility`, or back to the default; true once it runs there.
    /// False when only one engine is registered or the core keeps the page.
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool {
        guard let page = try? page(tabID), let current = page.corePage.state?.engine else { return false }
        let standard = defaultEngine
        let target: EngineKind? =
            compatibility ? core.state.engines?.engines.map(\.kind).first(where: { $0 != standard }) : standard
        guard let target else { return false }
        if current == target {
            guard !page.enginePage.closed,
                page.enginePage.pages.request(ReloadPage(pageID: page.enginePage.id, bypassesCache: false))
            else { return false }
            forget(tabID)
            await settle(page)
            return true
        }
        guard await page.move(to: target) else { return false }
        forget(tabID)
        // The other engine neither renders the page for the agent yet nor keeps its console.
        held[tabID] = nil
        observed[tabID] = nil
        if let reloaded = try? self.page(tabID) {
            await settle(reloaded)
            // The page counts as loaded from its last engine until this one shows the document.
            for _ in 0..<60 {
                let state = try? await probe(reloaded, timeout: .milliseconds(500)).evaluate(
                    "location.href === 'about:blank' ? 'loading' : document.readyState")
                if state == "interactive" || state == "complete" { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        return true
    }

    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        let page = try page(tabID)
        try await takeTurn(on: page, tabID: tabID)
        defer { endTurn(tabID) }
        desk(tabID, page).touch()
        switch action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "goto":
            guard let url, Self.isReadable(url) else { throw BrowserBridgeError.navigationFailed("Missing URL") }
            page.load(URLRequest(url: url))
        case "back":
            page.refreshNavigationState()
            guard !page.corePage.history.back.isEmpty else {
                return try await summary(ofTab: tabID)
            }
            page.goBack()
        case "forward":
            page.refreshNavigationState()
            guard !page.corePage.history.forward.isEmpty else {
                return try await summary(ofTab: tabID)
            }
            page.goForward()
        case "reload":
            guard !page.enginePage.closed,
                page.enginePage.pages.request(ReloadPage(pageID: page.enginePage.id, bypassesCache: false))
            else {
                throw BrowserBridgeError.navigationFailed("Page is unavailable to reload.")
            }
        default: throw BrowserBridgeError.unsupportedAction("navigate(\(action))")
        }
        forget(tabID)
        await settle(page)
        if hiddenCopies.page(tabID) != nil { await silence(page) }
        return try await summary(ofTab: tabID)
    }

    private func summary(ofTab tabID: UUID) async throws -> AgentTabSummary {
        if let copy = copySummary(tabID) { return copy }
        guard let (space, tab) = locate(tabID) else { throw BrowserBridgeError.tabNotFound(tabID) }
        return summary(of: tab, in: space, activeID: await activeTabID())
    }

    // MARK: - Actions - Computer

    func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String {
        try await OhmMacComputer.shared.execute(action: action, arguments: arguments)
    }

    func computerTarget(
        action: BrowserComputerAction, arguments: [String: JSONValue]
    ) async throws -> ComputerTarget? {
        try await OhmMacComputer.shared.target(of: action, arguments: arguments)
    }

    func showComputerUse(_ use: ComputerUse) async {
        let stop = use.stop
        OhmUsedApps.shared.use(use.app, by: agentID) { Task { await stop() } }
    }

    func endComputerUse(chatID: UUID) async {
        OhmUsedApps.shared.rest(agentID)
    }

    /// Stops the chat `threadID`'s turn, as its own Stop button does.
    func stopChat(_ threadID: UUID) { application.intelligence?.ask.stop(threadID) }

    func grantComputerPermission(_ permission: ComputerPermission) async -> Bool {
        await BrowserPermissionGuide.shared.grant(.init(permission))
    }

    // MARK: - Actions - Ohm Vault (Blind Agentic Credentials)

    /// The page a vault call works on, as it showed when the call began: a tab's, or a window's it opened to sign in.
    struct VaultTarget {
        let tabID: UUID
        /// The tab that opened the window, or the tab itself.
        let ownerID: UUID
        let space: SpaceModel
        let page: BrowserPage
        let url: URL
        let origin: String
    }

    func committedVaultTarget(tabID: UUID, in window: BrowserPage? = nil) throws -> VaultTarget {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        guard let (space, _) = locate(tabID), !application.spaceAccess.isLocked(space) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        let own = try page(tabID)
        let page = window ?? own
        guard !page.isPrivateBrowsing, page.spaceID == own.spaceID else { throw OhmVaultError.privateSpaceBlocked }
        guard let committedURL = page.live.documentURL,
            let expectedOrigin = ProbeScript.originString(for: committedURL),
            expectedOrigin != "null"
        else {
            throw OhmVaultError.insecureOrigin("")
        }
        return VaultTarget(
            tabID: page === own ? tabID : page.corePage.id, ownerID: tabID, space: space, page: page,
            url: committedURL, origin: expectedOrigin)
    }

    func audit(
        _ action: VaultAuditEntry.Action, _ outcome: VaultAuditEntry.Outcome, credentialID: UUID? = nil,
        in spaceID: UUID, origin: String, detail: String? = nil
    ) async {
        await application.vault.auditLog.record(
            VaultAuditEntry(
                spaceID: spaceID, origin: origin, credentialID: credentialID, actor: agentClient ?? agentName,
                action: action, outcome: outcome, detail: detail))
    }

    /// The refusal of a page whose document ran an agent's own script, which `action` is logged as denied for.
    private func customScriptRefusal(
        _ action: VaultAuditEntry.Action, credentialID: UUID, in spaceID: UUID, origin: String
    ) async -> OhmVaultError {
        await audit(
            action, .denied, credentialID: credentialID, in: spaceID, origin: origin,
            detail: "Custom script previously ran in document")
        return .fillFailed(Self.customScriptMessage)
    }

    private func rejectIfCustomScriptRan(
        on target: VaultTarget, origin: String, credentialID: UUID, action: VaultAuditEntry.Action
    ) async throws {
        // Check Swift's per-page/document set and the isolated `.agent`-world marker first (async),
        // then check shared native conflict state last so nothing suspends between the final native
        // check and `markVaultFilled`.
        let documentToken = target.page.committedNavigationCount
        let swiftRecorded = customScriptDocuments[target.page.enginePage.id]?.contains(documentToken) == true
        let domCustomFlag =
            (try? await probe(target.page, world: .agent).evaluateJSON(Self.customScriptMarkerCheckScript)) as? Bool
        let customScriptDetected =
            swiftRecorded
            || domCustomFlag != false
            || application.vault.hasCustomEvaluationConflict(
                forTab: target.tabID, documentToken: documentToken)
        guard customScriptDetected else { return }
        throw await customScriptRefusal(action, credentialID: credentialID, in: target.space.id, origin: origin)
    }

    func verifyVaultTargetAfterApproval(
        _ target: VaultTarget, credentialID: UUID, action: VaultAuditEntry.Action, under policy: VaultAgentPolicy,
        kept: VaultAgentPolicy? = nil
    ) async throws {
        let page = target.page
        let spaceID = target.space.id
        try await rejectIfCustomScriptRan(
            on: target, origin: ProbeScript.originString(for: page.live.documentURL) ?? "",
            credentialID: credentialID, action: action)
        // Re-check all synchronous invariants AFTER the marker probe await so nothing suspends
        // between this guard and the caller's synchronous `markVaultFilled` reservation.
        guard !browser.isPrivateBrowsing, !page.isPrivateBrowsing else {
            throw OhmVaultError.privateSpaceBlocked
        }
        guard let (currentSpace, _) = locate(target.ownerID),
            currentSpace.id == spaceID,
            !application.spaceAccess.isLocked(currentSpace)
        else {
            throw BrowserBridgeError.tabNotFound(target.tabID)
        }
        let currentOrigin = ProbeScript.originString(for: page.live.documentURL)
        guard currentOrigin == target.origin else {
            await audit(
                action, .denied, credentialID: credentialID, in: spaceID, origin: currentOrigin ?? "",
                detail: "Origin changed during approval")
            throw OhmVaultError.originMismatch(tabOrigin: currentOrigin ?? "", expectedOrigin: target.origin)
        }
        guard
            !application.vault.hasCustomEvaluationConflict(
                forTab: target.tabID, documentToken: page.committedNavigationCount)
        else {
            throw OhmVaultError.fillFailed(Self.customScriptMessage)
        }
        // The person may have left Full Access, or chosen Never, since this was allowed.
        guard
            application.vault.stillAllows(
                credentialID, under: policy, asker: vaultAsker, kept: kept)
        else {
            throw OhmVaultError.deniedByPolicy(.never)
        }
    }

    /// Runs `script`, which types something from the vault into `page`, with
    /// Ohm's credential suggestions shut.
    private func fill(_ page: BrowserPage, with script: String) async throws -> [String: Any]? {
        try await page.whileAgentActs { () async throws -> [String: Any]? in
            try await probe(page).evaluateJSON(script) as? [String: Any]
        }
    }

    /// The login `id` of the target's Space, once one of its sites is the page's.
    private func credential(
        _ id: UUID, for target: VaultTarget, action: VaultAuditEntry.Action
    ) async throws -> BrowserCredential {
        guard let credential = try await browser.credentialVault.credential(id: id) else {
            throw OhmVaultError.credentialNotFound(id)
        }
        let originMatched = credential.descriptor.origins.contains { origin in
            guard let credURL = URL(string: origin.description) else { return false }
            return VaultOriginMatcher.matchesForAgentFill(credentialURL: credURL, pageURL: target.url)
        }
        guard originMatched else {
            await audit(
                action, .denied, credentialID: id, in: target.space.id, origin: target.origin,
                detail: "Origin mismatch")
            throw OhmVaultError.originMismatch(
                tabOrigin: target.origin, expectedOrigin: credential.descriptor.origin.description)
        }
        return credential
    }

    /// Refuses a sign-in this Mac would ask its owner about while they write from another device.
    private func refuseUnseenQuestion(about id: UUID, kept: VaultAgentPolicy? = nil) async throws {
        guard isAsk, !isPersonHere else { return }
        try await application.vault.refuseUnseenQuestion(about: id, asker: vaultAsker, kept: kept)
    }

    /// Fills one secret of `credential` into the target's page once its policy allows it. `secret` makes it only
    /// then, since a code lasts seconds, and `script` types it.
    private func fill(
        _ credential: BrowserCredential, into target: VaultTarget, action: VaultAuditEntry.Action, asking: String,
        secret: () -> String, script: (String) -> String
    ) async throws -> Bool {
        let id = credential.descriptor.id
        let (page, spaceID) = (target.page, target.space.id)
        try await rejectIfCustomScriptRan(on: target, origin: target.origin, credentialID: id, action: action)
        try await refuseUnseenQuestion(about: id)
        let policy = try await application.vault.enforceAgentPolicy(
            credentialID: id, in: spaceID, origin: target.origin, actionDescription: asking,
            actor: agentClient ?? agentName, action: action, asker: vaultAsker)
        try await verifyVaultTargetAfterApproval(target, credentialID: id, action: action, under: policy)

        let secret = secret()
        application.vault.markVaultFilled(forTab: target.tabID, documentToken: page.committedNavigationCount)
        application.vault.trackFilledSecret(secret, forTab: target.tabID)
        let raw = try await fill(page, with: script(secret))
        switch raw?["error"] as? String {
        case "custom_script_ran":
            throw await customScriptRefusal(action, credentialID: id, in: spaceID, origin: target.origin)
        case "origin_mismatch":
            let observedOrigin = ProbeScript.originString(for: page.live.documentURL) ?? ""
            await audit(
                action, .denied, credentialID: id, in: spaceID, origin: observedOrigin, detail: "Origin mismatch")
            throw OhmVaultError.originMismatch(tabOrigin: observedOrigin, expectedOrigin: target.origin)
        default: break
        }
        let ok = (raw?["ok"] as? Bool) ?? false
        let filled = (raw?["filled"] as? [String]) ?? []
        await audit(
            action, ok ? .allowed : .failed, credentialID: id, in: spaceID, origin: target.origin,
            detail: "filled=\(filled.joined(separator: ","))")
        return ok
    }

    /// Fills the login `id` into the target's form. False when the page has no field for it.
    func fillLogin(_ id: UUID, into target: VaultTarget) async throws -> Bool {
        let credential = try await credential(id, for: target, action: .fillPassword)
        let descriptor = credential.descriptor
        return try await fill(
            credential, into: target, action: .fillPassword,
            asking: String(localized: "Allow \(agentName) to sign in to \(descriptor.origin.description)"),
            secret: { credential.password },
            script: {
                ProbeScript.vaultFillLoginScript(
                    username: descriptor.username, password: $0, expectedOrigin: target.origin)
            })
    }

    private func codes(of id: UUID) async -> VaultTOTPConfiguration? {
        guard let extras = try? await browser.credentialVault.extras(id: id) else { return nil }
        return extras.codeLink.flatMap(VaultTOTPConfiguration.init(otpauthURI:))
    }

    func makesCodes(_ id: UUID) async -> Bool { await codes(of: id) != nil }

    /// Fills the code the login `id` makes now. False when it makes none, or the page has no field for one.
    func fillCode(_ id: UUID, into target: VaultTarget) async throws -> Bool {
        guard let codes = await codes(of: id) else { return false }
        let credential = try await credential(id, for: target, action: .fillTOTP)
        let site = credential.descriptor.origin.description
        return try await fill(
            credential, into: target, action: .fillTOTP,
            asking: String(localized: "Allow \(agentName) to fill a verification code on \(site)"),
            secret: { codes.generateCode(at: Date()) },
            script: { ProbeScript.vaultFillTOTPScript(code: $0, expectedOrigin: target.origin) })
    }

    /// Lets the target's page go on at a provider with the account `id`.
    func allowAccount(_ id: UUID, on target: VaultTarget) async throws {
        try await refuseUnseenQuestion(about: id)
        try await application.vault.enforceAgentPolicy(
            credentialID: id, in: target.space.id, origin: target.origin,
            actionDescription: String(localized: "Allow \(agentName) to sign in to \(target.origin)"),
            actor: agentClient ?? agentName, action: .useAccount, asker: vaultAsker)
        _ = try committedVaultTarget(tabID: target.ownerID)
        await audit(.useAccount, .allowed, credentialID: id, in: target.space.id, origin: target.origin)
    }

    /// Lets the page's next request for a passkey have `id`, once.
    func armPasskey(_ id: UUID, on target: VaultTarget) async throws {
        let (space, expectedOrigin) = (target.space, target.origin)
        guard let record = try await application.vault.passkeyStore.passkeyRecord(id: id) else {
            throw OhmVaultError.credentialNotFound(id)
        }
        try VaultOriginMatcher.validateRPID(record.metadata.rpId, forTabOrigin: expectedOrigin)

        final class VerificationFlag: Sendable {
            private let verified = Atomic<Bool>(false)
            func markVerified() { verified.store(true, ordering: .releasing) }
            var isVerified: Bool { verified.load(ordering: .acquiring) }
        }
        let kept = record.metadata.agentPolicy
        try await refuseUnseenQuestion(about: id, kept: kept)
        let policy = await application.vault.agentPolicy(for: id, asker: vaultAsker, kept: kept)
        let didVerifyUser = VerificationFlag()
        let context = VirtualAuthenticatorContext(
            spaceID: space.id,
            isPrivateSpace: false,
            isSpaceLocked: false,
            spaceDefaultPolicy: .never,
            policyOverride: { $0 == id ? policy : nil },
            actor: agentClient ?? agentName,
            isAgentInitiated: true,
            isDeviceUnlocked: { OhmAgentVaultController.isSessionUnlocked() },
            requestConfirmation: { [agentName] rpId, userName in
                let reason = String(localized: "Allow \(agentName) to sign in to \(rpId) as \(userName) with passkey")
                let approved = await Self.authenticateDeviceOwner(reason: reason)
                if approved {
                    didVerifyUser.markVerified()
                }
                return approved
            }
        )

        // Validate origin/rpId, key integrity, and policy once (prompting Touch ID at most once for `.ask`)
        // without burning a signCount on a dummy challenge; the real page `navigator.credentials.get`
        // consumes this short-lived pre-authorization and signs the real challenge once.
        let authorized = try await application.vault.authenticator.authorizePasskey(
            rpId: record.metadata.rpId,
            tabOrigin: expectedOrigin,
            recordID: id,
            context: context
        )
        try await verifyVaultTargetAfterApproval(
            target, credentialID: id, action: .signPasskey, under: policy, kept: kept)
        await target.page.installWebAuthnPageBridgeIfNeeded()
        try await verifyVaultTargetAfterApproval(
            target, credentialID: id, action: .signPasskey, under: policy, kept: kept)
        guard
            application.vault.armPasskeyAssertion(
                tabID: target.page.corePage.id,
                credentialID: id,
                rpId: authorized.rpId,
                origin: expectedOrigin,
                preAuthorized: true,
                preAuthorizedUserVerified: didVerifyUser.isVerified,
                asker: vaultAsker,
                under: policy
            )
        else {
            throw OhmVaultError.insecureOrigin(expectedOrigin)
        }
    }

    /// Makes a strong password for a sign-up or change form, saves it, then fills it into the form's new
    /// password fields. It is saved first, so no form ever holds one the person can't find again, and beside
    /// a password the account already has, which a site that refuses the new one still takes.
    func vaultNewPassword(tabID: UUID, account: String?) async throws -> VaultFillResult {
        let target = try committedVaultTarget(tabID: tabID)
        let (space, page, expectedOrigin) = (target.space, target.page, target.origin)
        let id = UUID()
        try await rejectIfCustomScriptRan(on: target, origin: expectedOrigin, credentialID: id, action: .savePassword)
        let form =
            try await probe(page).evaluateJSON(
                ProbeScript.vaultNewPasswordScript(password: nil, expectedOrigin: expectedOrigin)) as? [String: Any]
        guard form?["ok"] as? Bool == true else {
            throw OhmVaultError.fillFailed("No visible new password field found on the active page.")
        }
        // Outside Full Access the person was asked for this, the password it replaces included.
        let wasAsked = trust(of: agentID).dial != .handsFree
        if wasAsked { application.vault.allow(id) }
        try await refuseUnseenQuestion(about: id)
        let policy = try await application.vault.enforceAgentPolicy(
            credentialID: id, in: space.id, origin: expectedOrigin,
            actionDescription: String(localized: "Allow \(agentName) to save a new password for \(expectedOrigin)"),
            actor: agentClient ?? agentName, action: .savePassword, asker: vaultAsker)
        guard
            let password = try browser.core.query(StrongPassword(requirements: .none, style: .grouped)).drawPassword()
        else { throw OhmVaultError.fillFailed("No password could be made.") }
        try await verifyVaultTargetAfterApproval(target, credentialID: id, action: .savePassword, under: policy)
        var username = account?.nilIfEmpty ?? (form?["account"] as? String) ?? ""
        // A form that changes a password asks for the one it replaces, which is filled before the new one exists.
        if form?["asksForCurrent"] as? Bool == true,
            let current = try await savedSignIns(at: target.url, named: username.nilIfEmpty).first(where: {
                if case .login = $0 { $0.fits(target.url) } else { false }
            })
        {
            username = current.account
            if wasAsked { application.vault.allow(current.id) }
            _ = try await fillLogin(current.id, into: target)
        }
        let saved = try await browser.saveCredential(
            username: username, password: password, for: target.url, in: space.id)
        try await verifyVaultTargetAfterApproval(target, credentialID: id, action: .savePassword, under: policy)
        application.vault.markVaultFilled(forTab: tabID, documentToken: page.committedNavigationCount)
        application.vault.trackFilledSecret(password, forTab: tabID)
        let filled = try await fill(
            page, with: ProbeScript.vaultNewPasswordScript(password: password, expectedOrigin: expectedOrigin))
        let ok = filled?["ok"] as? Bool == true
        await audit(
            .savePassword, ok ? .allowed : .failed, credentialID: saved.id, in: space.id, origin: expectedOrigin)
        guard ok else {
            throw OhmVaultError.fillFailed(
                "The new password is saved in Ohm for \(username), but the form didn't take it. Tell the person.")
        }
        return VaultFillResult(
            ok: true, filled: ["new_password"],
            detail: "Saved in Ohm. Submit the form, then tell the person a new password was made and saved.",
            site: target.url.host(), account: username)
    }

    private static func authenticateDeviceOwner(reason: String) async -> Bool {
        let auth = SystemBrowserDeviceAuthenticator()
        return (try? await auth.authenticate(reason: reason)) ?? false
    }

    // MARK: - Actions - Memory

    /// The memory a turn asked now may reach: the Space its thread was bound
    /// to when sent, else the one the window shows, the page the prompt
    /// carries or else the tab shown there, and the thread's project folder.
    /// A locked Space, a private or borrowed one, or none gives private
    /// access, which reads no memory at all; a bound Space that is no longer
    /// unlocked never falls back to another.
    func memoryOrigin(for request: BrowserAskTurnRequest) -> (spaceID: UUID?, access: MemoryAccessContext) {
        let active = activeBrowser
        let space =
            if let requestedID = request.spaceID {
                spaces().first { $0.id == requestedID }
            } else {
                active?.shownSpace.flatMap { shown in spaces().first { $0.id == shown.id } }
            }
        // Only a page the prompt goes with names a site: notes for any other would give that page away.
        let tab = request.boundTabID.flatMap { tabMetadata(for: $0, in: space?.id).address }
        let page = (request.page?.address ?? tab).flatMap(URL.init(string:)).flatMap { $0.webScheme == nil ? nil : $0 }
        let folder = request.workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        return (
            space?.id,
            MemoryAccessContext(
                spaceID: space?.id.memorySpaceID, isPrivateSpace: space == nil, origin: page?.absoluteString,
                projectSlug: folder?.lastPathComponent.lowercased(), projectPath: folder?.path,
                turnID: request.turnID)
        )
    }

    /// The pages the chat's own Space keeps, as its agent is told of them. Nothing while the Space is locked or private,
    /// or when the chat names none: another Space's pages are never a guess.
    func spaceContext(for request: BrowserAskTurnRequest) -> String? {
        spaces().first { $0.id == request.spaceID }.flatMap { OhmContextLayer.keptPages(keptPages(in: $0)) }
    }

    /// The pinned and saved pages of `space`, files by their path.
    func keptPages(in space: SpaceModel) -> [String] {
        (space.shownPins + space.tabs.models.filter { $0.placement == .saved })
            .compactMap { $0.nativeView == nil ? $0.savedURL ?? $0.url : nil }.map(SpaceSetup.path(of:))
    }

    /// What agents may do on their own in chat `id`.
    func trust(of id: UUID) -> OhmAskTrust {
        var trust = OhmAskTrust.saved
        if let ask = application.ohm.intelligence?.ask { trust.dial = ask.dial(of: id) }
        return trust
    }

    /// Metadata for an unlocked, non-private web tab without loading or reading its page.
    func tabMetadata(for tabID: UUID, in spaceID: UUID?) -> (title: String?, address: String?) {
        let resolved: (SpaceModel, TabStateModel)?
        if let spaceID {
            resolved = spaces().first(where: { $0.id == spaceID }).flatMap { space in
                space.shownTab(tabID).flatMap { $0.nativeView == nil ? (space, $0) : nil }
            }
        } else {
            resolved = locate(tabID)
        }
        guard let (_, tab) = resolved else { return (nil, nil) }
        let address = tab.url.flatMap { URL(string: $0)?.webScheme != nil || $0 == "about:blank" ? $0 : nil }
        let title = tab.displayTitle.isEmpty ? nil : tab.displayTitle
        return (title, address)
    }

    /// The page of tab `tabID` as a prompt names it: only a web page, which the chat shows as a chip too.
    func pageToName(ofTab tabID: UUID, in spaceID: UUID?) -> (title: String?, address: String?) {
        let page = tabMetadata(for: tabID, in: spaceID)
        return page.address.flatMap(URL.init(string:))?.webScheme == nil ? (nil, nil) : page
    }

    /// Whether `access` may reach its Space's memory right now. Private and
    /// global access carry no Space lock to revoke; a Space-scoped access
    /// fails closed if its ID isn't a UUID or that Space is locked or gone.
    func allowsMemory(_ access: MemoryAccessContext) -> Bool {
        if access.isPrivateSpace { return true }
        guard let rawID = access.spaceID else { return true }
        guard let spaceID = UUID(uuidString: rawID) else { return false }
        return spaces().contains { $0.id == spaceID }
    }

    func recall(query: String, sources: Set<RecallHit.Source>, access: MemoryAccessContext, limit: Int) async
        -> [[RecallHit]]
    {
        guard !access.isPrivateSpace, let spaceID = access.spaceID.flatMap(UUID.init(uuidString:)),
            let space = spaces().first(where: { $0.id == spaceID })
        else { return [] }
        let words = Set(query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        var lists: [[RecallHit]] = []
        if sources.contains(.browserHistory) {
            let pages = space.groupHistory.compactMap { entry -> (entry: HistoryEntryState, score: Int)? in
                guard URL(string: entry.url)?.webScheme != nil else { return nil }
                let text = (entry.url + " " + entry.title).lowercased()
                let score = words.count { text.contains($0) }
                return score > 0 ? (entry, score) : nil
            }
            lists.append(
                pages.sorted {
                    $0.score != $1.score ? $0.score > $1.score : $0.entry.lastVisitedAt > $1.entry.lastVisitedAt
                }.prefix(limit).map { page in
                    RecallHit(
                        id: "history:\(page.entry.id.uuidString.lowercased())", source: .browserHistory,
                        title: Self.scrubbed(page.entry.title, limit: 200), snippet: "",
                        pathOrURL: Self.scrubbed(page.entry.url, limit: 2_000), spaceID: access.spaceID,
                        score: Double(page.score), updatedAt: page.entry.lastVisitedAt)
                })
        }
        if sources.contains(.askTurn), let ask = application.intelligence?.ask {
            // Only the prompt and the final reply: never reasoning, tool steps or their results.
            lists.append(
                ask.finishedTurns(in: spaceID, matching: query, limit: limit).map { turn in
                    RecallHit(
                        id: "ask:\(turn.id.uuidString.lowercased())", source: .askTurn,
                        title: Self.scrubbed(turn.prompt, limit: 200), snippet: Self.scrubbed(turn.reply, limit: 600),
                        pathOrURL: Self.scrubbed(turn.attachedPage?.address ?? "", limit: 2_000),
                        spaceID: access.spaceID, score: 0, updatedAt: turn.startedAt)
                })
        }
        return lists
    }

    /// `text` with its credentials redacted, cut to `limit` characters.
    private static func scrubbed(_ text: String, limit: Int) -> String {
        let clean = MemoryRiskScanner.scrubSecrets(SecretRedactor.redact(text)).scrubbed
        return clean.count > limit ? String(clean.prefix(limit - 1)) + "…" : clean
    }

    // MARK: - Actions - Pages

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        try await snapshot(
            tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector, rootRef: nil)
    }

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        let page = try page(tabID, reading: true)
        await settle(page)
        Self.nextSnapshotGeneration += 1
        let requestedGeneration = Self.nextSnapshotGeneration
        var snapshot = try await probe(page).snapshot(
            generation: requestedGeneration, interactiveOnly: interactiveOnly, showHidden: showHidden,
            selector: selector, rootRef: rootRef, previousTree: trees[tabID], editors: "[]")
        // Only run the extra DOM editor-model query when the snapshot actually contains a code editor.
        if snapshot.refs.contains(where: { $0.role == "editor" }) {
            let modelJSON = await editors(of: page, tabID: tabID)
            if modelJSON != "[]" {
                snapshot = try await probe(page).snapshot(
                    generation: requestedGeneration, interactiveOnly: interactiveOnly, showHidden: showHidden,
                    selector: selector, rootRef: rootRef, previousTree: trees[tabID], editors: modelJSON)
            }
        }
        if rootRef == nil, selector == nil {
            snapshot = await addingFrames(
                to: snapshot, of: page, tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden)
        }
        if let current = Self.latestGenerationByTab[tabID], snapshot.generation < current {
            return AgentSnapshotResult(snapshot: snapshot)
        }
        if rootRef != nil, Self.latestGenerationByTab[tabID] == snapshot.generation, let known = refs[tabID] {
            let scoped = Set(snapshot.refs.map(\.raw))
            refs[tabID] = known.filter { !scoped.contains($0.raw) } + snapshot.refs
        } else {
            refs[tabID] = snapshot.refs
        }
        Self.latestGenerationByTab[tabID] = snapshot.generation
        trees[tabID] = snapshot.tree
        return AgentSnapshotResult(snapshot: snapshot)
    }

    /// What the page's code editors hold, as JSON, from the editors themselves: one draws only the lines on screen, in any
    /// order. Only the page's own scripts reach them, so nothing is asked where an agent's script may not run either.
    private func editors(of page: BrowserPage, tabID: UUID) async -> String {
        guard await mayAskEditors(of: page, tabID: tabID),
            let held = try? await probe(page, world: .page).evaluateJSON(PageEditors.readScript),
            JSONSerialization.isValidJSONObject(held), let json = try? JSONSerialization.data(withJSONObject: held)
        else { return "[]" }
        return String(decoding: json, as: UTF8.self)
    }

    /// Whether Ohm may ask and change the page's code editors among the page's own scripts: never where the vault filled
    /// something in, as for an agent's own script.
    private func mayAskEditors(of page: BrowserPage, tabID: UUID) async -> Bool {
        guard !page.isPrivateBrowsing, !application.vault.hasTrackedSecrets(forTab: tabID),
            !application.vault.isVaultFilledDocument(forTab: tabID, documentToken: page.committedNavigationCount)
        else { return false }
        return (try? await probe(page).evaluateJSON(PageEditors.mayAskScript)) as? Bool == true
    }

    /// `snapshot` with what the page's frames of other sites show, which its own scripts can't see.
    private func addingFrames(
        to snapshot: OhmPageProbe.PageSnapshot, of page: BrowserPage, tabID: UUID, interactiveOnly: Bool,
        showHidden: Bool
    ) async -> OhmPageProbe.PageSnapshot {
        let found = await page.enginePage.agentFrames()
        frames[tabID] = found
        guard !found.isEmpty else { return snapshot }
        var (lines, refs) = ([snapshot.tree], snapshot.refs)
        for (index, frame) in found.enumerated() {
            let part = try? await OhmPageProbeExecutor(page: OhmFrameScripts(frame: frame)).snapshot(
                generation: snapshot.generation, interactiveOnly: interactiveOnly, showHidden: showHidden,
                selector: nil, rootRef: nil, previousTree: nil, frameBase: (index + 1) * PageRef.otherSiteFrames)
            guard let part, !part.tree.isEmpty else { continue }
            lines.append("# frame from \(frame.origin)\n\(part.tree)")
            refs += part.refs
        }
        let tree = lines.joined(separator: "\n")
        return OhmPageProbe.PageSnapshot(
            generation: snapshot.generation, url: snapshot.url, title: snapshot.title, origin: snapshot.origin,
            tree: tree, diff: ProbeScript.computeLineDiff(previous: trees[tabID], current: tree), refs: refs,
            truncated: snapshot.truncated)
    }

    /// The scripts of the frame of another site that `ref` is in, or nil for one in the page's own documents.
    private func frameScripts(of ref: PageRef?, tabID: UUID) -> OhmFrameScripts? {
        guard let ref, ref.isInOtherSite, let found = frames[tabID],
            found.indices.contains(ref.frameID / PageRef.otherSiteFrames - 1)
        else { return nil }
        return OhmFrameScripts(frame: found[ref.frameID / PageRef.otherSiteFrames - 1])
    }

    func ref(at point: CGPoint?, tabID: UUID) async throws -> PageRef {
        let page = try page(tabID)
        guard
            let answer = try await probe(page).evaluateJSON(ProbeScript.refAtPointScript(point))
                as? [String: Any]
        else { throw BrowserBridgeError.scriptError("Nothing is at that point of the page.") }
        if let known = answer["known"] as? String, let listed = refs[tabID]?.first(where: { $0.raw == known }) {
            return listed
        }
        guard let made = ProbeScript.decodeRef(answer) else {
            throw BrowserBridgeError.scriptError("Nothing is at that point of the page.")
        }
        if made.tag == "iframe", frames[tabID]?.isEmpty == false {
            throw BrowserBridgeError.scriptError(
                "That is inside another site's frame. Use the refs the snapshot lists under “frame from”.")
        }
        refs[tabID, default: []].append(made)
        return made
    }

    func pageQuestion(tabID: UUID) async -> String? { desks[tabID]?.question?.message }

    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        try await readPage(tabID: tabID, options: AgentPageReadOptions())
    }

    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        let page = try page(tabID, reading: true)
        await settle(page)
        if let document = try await pdfText(of: page, options: options) { return document }
        var content = try await probe(page).read(
            offset: options.offset, maxChars: options.maxChars, includesHidden: options.includesHidden,
            fromTop: options.fromTop, editors: await editors(of: page, tabID: tabID))
        if content.nextOffset == nil {
            for frame in await page.enginePage.agentFrames() {
                let part = try? await OhmPageProbeExecutor(page: OhmFrameScripts(frame: frame)).read(
                    maxChars: options.maxChars, includesHidden: options.includesHidden)
                guard let part, !part.blocks.isEmpty else { continue }
                content.blocks += ["[Frame from \(frame.origin)]"] + part.blocks
                content.links += part.links
            }
        }
        let known = application.vault.recentSecrets(forTab: tabID)
        return AgentPageReadResult(
            title: content.title, url: page.live.url ?? "",
            paragraphs: known.isEmpty
                ? content.blocks : content.blocks.map { SecretRedactor.redact($0, knownSecrets: known) },
            links: content.links.map { AgentPageLink(text: $0.text, url: $0.url) }, nextOffset: content.nextOffset,
            startsAtFragment: content.startsAtFragment, media: content.media, metadata: content.metadata)
    }

    func transcript(tabID: UUID, language: String?, offset: Int, maxChars: Int) async throws -> PageTranscript {
        let page = try page(tabID, reading: true)
        await settle(page)
        return try await probe(page).transcript(language: language, offset: offset, maxChars: maxChars)
    }

    func show(_ target: AgentShowTarget, tabID: UUID) async throws -> PageShowOutcome {
        let page = try page(tabID)
        try await takeTurn(on: page, tabID: tabID)
        defer { endTurn(tabID) }
        let probe = probe(page)
        let outcome =
            switch target {
            case .place(let place): try await probe.show(place)
            case .ref(let ref): try await probe.reveal(ref)
            case .top: PageShowOutcome(decoding: try await probe.evaluateJSON(PageShowScript.script(toTop: true)))
            case .bottom: PageShowOutcome(decoding: try await probe.evaluateJSON(PageShowScript.script(toTop: false)))
            }
        if outcome == .interrupted { gates[tabID]?.personTouched() }
        return outcome
    }

    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        try await act(tabID: tabID, ref: ref, action: action, text: text, clearFirst: false)
    }

    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws
        -> AgentActResult
    {
        try await act(
            tabID: tabID, ref: ref, action: action, text: text, clearFirst: clearFirst, expectedGeneration: nil)
    }

    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?
    ) async throws -> AgentActResult {
        try await act(
            tabID: tabID, ref: ref, action: action, text: text, clearFirst: clearFirst,
            expectedGeneration: expectedGeneration, place: AgentActPlace())
    }

    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        if action == "accept" || action == "dismiss" {
            guard let desk = desks[tabID], desk.answer(action == "accept", text: text) else {
                throw BrowserBridgeError.scriptError("The page shows no dialog.")
            }
            // What the page does next can be another dialog.
            try? await Task.sleep(for: .milliseconds(200))
            return AgentActResult(ok: true, ref: "", action: action, detail: desk.report)
        }
        let page = try page(tabID)
        try ensureSnapshotGeneration(expectedGeneration, for: tabID, ref: ref)
        try await takeTurn(on: page, tabID: tabID)
        defer { endTurn(tabID) }
        let currentRefs = refs[tabID]
        let known =
            currentRefs?.first { $0.raw == ref }
            ?? currentRefs?.first {
                ($0.frameID == 0 && "e\($0.elementIndex)" == ref)
                    || ($0.frameID > 0 && "f\($0.frameID)e\($0.elementIndex)" == ref)
            }
        if let expectedGeneration, known == nil {
            throw BrowserBridgeError.scriptError(
                "Snapshot reference \(ref) was not found in generation \(expectedGeneration). Take a fresh snapshot."
            )
        }
        let kind = Self.action(action, text: text, clearFirst: clearFirst, place: place)
        let scripts = frameScripts(of: known, tabID: tabID)
        let probe = scripts.map { OhmPageProbeExecutor(page: $0) } ?? probe(page)
        let desk = desk(tabID, page)
        let target = known?.raw ?? ref
        let began = ContinuousClock.now
        let revealed = place.at == nil ? try await probe.reveal(target) : .shown
        let touched = Self.isOnScreen(page) && personActivity.lastUse(of: page).map { $0 >= began } ?? false
        guard revealed != .interrupted, !touched else {
            gates[tabID]?.personTouched()
            throw BrowserBridgeError.scriptError(Self.interruptedMessage)
        }
        let document = page.committedNavigationCount
        let files = kind == .upload ? Self.files(text) : []
        // The page script focuses fields and types into plain ones itself, so
        // Ohm's credential suggestions stay shut for the whole action.
        let outcome = try await desk.whileActing { [self] in
            try await page.whileAgentActs { () async throws -> (PageActionResult, Bool) in
                if kind == .click, page.corePage.state?.engine != .webKit {
                    if known?.actions.contains("upload") == true {
                        return (PageActionResult(succeeded: false, error: OhmPageDesk.fileHint), true)
                    }
                    _ = try await self.probe(page, world: .agent).evaluate(ProbeScript.catchFileField(opens: false))
                }
                if kind == .upload {
                    let result = try await upload(
                        files, to: target, hasField: known?.actions.contains("upload") == true, origin: known?.origin,
                        tabID: tabID, page: page, probe: probe, desk: desk)
                    return (result, true)
                }
                if let native = try await actNatively(
                    kind, on: target, origin: known?.origin, tabID: tabID, expectedGeneration: expectedGeneration,
                    page: page, probe: probe, point: place.at, frame: scripts?.frame)
                {
                    return native
                }
                try ensureSnapshotGeneration(expectedGeneration, for: tabID, ref: ref)
                let result = try await probe.act(
                    ref: target, action: kind, expectedOrigin: known?.origin, point: place.at)
                if let rect = result.rect { await mark(kind, at: rect, on: page, tabID: tabID) }
                return (result, false)
            }
        }
        guard let (result, trusted) = outcome else {
            return AgentActResult(ok: true, ref: ref, action: action, detail: desk.report)
        }
        if page.committedNavigationCount != document { forget(tabID) }
        if kind == .click, page.corePage.state?.engine != .webKit,
            (try? await self.probe(page, world: .agent).evaluate(ProbeScript.hasCaughtFileField)) == "yes"
        {
            desk.note(OhmPageDesk.fileHint)
        }
        let note: String
        switch kind {
        case .upload: note = Self.uploadNote
        case .select: note = ""
        default: note = trusted ? "" : Self.untrustedNote
        }
        let detail = [result.error ?? note, desk.report].filter { !$0.isEmpty }
        return AgentActResult(ok: result.succeeded, ref: ref, action: action, detail: detail.joined(separator: " "))
    }

    /// Gives `files` to the chooser that pressing `ref` opens, or to the file field it is or labels where the engine
    /// opens a chooser of its own.
    private func upload(
        _ files: [URL], to ref: String, hasField: Bool, origin: String?, tabID: UUID, page: BrowserPage,
        probe: OhmPageProbeExecutor, desk: OhmPageDesk
    ) async throws -> PageActionResult {
        // Keep file-input catch state strictly inside the isolated agent world so `.page` never sees `__ohm` globals.
        let agentScripts = self.probe(page, world: .agent)
        var isMade = false
        if page.corePage.state?.engine == .webKit {
            desk.give(files)
            defer { desk.takeBackFiles() }
            let pressed: PageActionResult
            if let native = try await actNatively(
                .click, on: ref, origin: origin, tabID: tabID, expectedGeneration: nil,
                page: page, probe: probe, point: nil, frame: nil)
            {
                pressed = native.0
            } else {
                pressed = try await probe.act(ref: ref, action: .click, expectedOrigin: origin)
            }
            guard pressed.succeeded else { return pressed }
            for _ in 0..<40 where desk.hasFiles { try await Task.sleep(for: .milliseconds(50)) }
            if !desk.hasFiles { return pressed }
        } else if !hasField {
            _ = try await agentScripts.evaluate(ProbeScript.catchFileField(opens: false))
            _ = try await probe.act(ref: ref, action: .click, expectedOrigin: origin)
            isMade = try await agentScripts.evaluate(ProbeScript.hasCaughtFileField) == "yes"
        }
        let maxJSFallbackBytes: Int64 = 100 * 1024 * 1024
        for file in files {
            let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if size > maxJSFallbackBytes {
                return PageActionResult(
                    succeeded: false,
                    error:
                        "File '\(file.lastPathComponent)' (\(size / (1024 * 1024)) MB) is too large for JS upload fallback; target the button or file input that opens the browser file chooser."
                )
            }
        }
        let uploadProbe = isMade ? agentScripts : probe
        for (index, file) in files.enumerated() {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            var isStart = true
            repeat {
                let part = try handle.read(upToCount: 3_000_000) ?? Data()
                if part.isEmpty, !isStart { break }
                _ = try await uploadProbe.evaluate(
                    ProbeScript.filePartScript(
                        part.base64EncodedString(), name: file.lastPathComponent, type: type, startsFile: isStart,
                        startsUpload: isStart && index == 0))
                isStart = false
            } while true
        }
        guard isMade else { return try await uploadProbe.act(ref: ref, action: .upload, expectedOrigin: origin) }
        _ = try await uploadProbe.evaluate(ProbeScript.fillCaughtFileField)
        return PageActionResult(succeeded: true)
    }

    private static func files(_ text: String?) -> [URL] {
        let named = (try? JSONSerialization.jsonObject(with: Data((text ?? "").utf8))) as? [String: [String]]
        return (named?["paths"] ?? []).map { URL(fileURLWithPath: $0) }
    }

    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async {
        guard let page = try? page(tabID) else { return }
        await settle(page, timeout: .milliseconds(max(0, timeoutMs)))
        if hiddenCopies.page(tabID) != nil { await silence(page) }
    }

    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        let queries = [
            "title", "url", "selection", "headings", "status_text", "visible_text", "links_count", "payment_page",
            "sign_in_page", "viewport", "signs_of_sign_in",
        ]
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe =
            AgentToolDispatcher.safeEvaluateExpression(for: trimmed.lowercased())
            ?? queries.compactMap(AgentToolDispatcher.safeEvaluateExpression(for:)).first { $0 == trimmed }
        guard let safe else {
            throw BrowserBridgeError.scriptError("Only Ohm's read-only page queries run here.")
        }
        let page = try page(tabID, reading: true)
        if page.committedNavigationCount == 0 { await settle(page) }
        var raw = try await probe(page).evaluate(safe)
        if safe == AgentToolDispatcher.paymentPageQuery {
            for frame in frames[tabID] ?? [] {
                let part = try? await OhmPageProbeExecutor(page: OhmFrameScripts(frame: frame)).evaluate(safe)
                raw = AgentPaymentCheck.joining(raw, part ?? "")
            }
        }
        return SecretRedactor.redact(raw, knownSecrets: application.vault.recentSecrets(forTab: tabID))
    }

    func evaluateScript(tabID: UUID, expression: String) async throws -> String {
        try await evaluateScript(tabID: tabID, expression: expression, inPageWorld: false, expectedOrigin: nil)
    }

    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String {
        try await evaluateScript(tabID: tabID, expression: expression, inPageWorld: inPageWorld, expectedOrigin: nil)
    }

    private func validateCustomScriptTarget(
        tabID: UUID,
        expectedOrigin: String?,
        expectedDocumentToken: Int? = nil,
        blocked: BrowserBridgeError,
        originMismatch: BrowserBridgeError
    ) throws -> BrowserPage {
        guard !browser.isPrivateBrowsing else {
            throw BrowserBridgeError.scriptError("Custom JavaScript evaluation is blocked in Private browsing.")
        }
        guard let space = self.space(of: tabID), !application.spaceAccess.isLocked(space) else {
            throw expectedDocumentToken == nil
                ? BrowserBridgeError.tabNotFound(tabID)
                : BrowserBridgeError.scriptError("Custom JavaScript evaluation is blocked in locked Spaces.")
        }
        if application.vault.hasTrackedSecrets(forTab: tabID) { throw blocked }
        let targetPage = try page(tabID)
        guard !targetPage.isPrivateBrowsing else {
            throw BrowserBridgeError.scriptError("Custom JavaScript evaluation is blocked in Private browsing.")
        }
        if let expectedDocumentToken, targetPage.committedNavigationCount != expectedDocumentToken {
            throw originMismatch
        }
        if let expectedOrigin {
            guard let documentURL = targetPage.live.documentURL,
                let liveOrigin = ProbeScript.originString(for: documentURL),
                liveOrigin != "null",
                liveOrigin.lowercased() == expectedOrigin.lowercased()
            else {
                throw originMismatch
            }
        }
        if application.vault.isVaultFilledDocument(forTab: tabID, documentToken: targetPage.committedNavigationCount) {
            throw blocked
        }
        return targetPage
    }

    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool, expectedOrigin: String?) async throws
        -> String
    {
        let blocked = BrowserBridgeError.scriptError(
            "Custom JavaScript evaluation is blocked on tabs with Vault-filled credentials.")
        let originMismatch = BrowserBridgeError.scriptError(
            "The page navigated to a different origin during approval. Request approval again.")
        let targetPage = try validateCustomScriptTarget(
            tabID: tabID, expectedOrigin: expectedOrigin, blocked: blocked, originMismatch: originMismatch)
        let documentToken = targetPage.committedNavigationCount
        customScriptDocuments[targetPage.enginePage.id, default: []].insert(documentToken)
        application.vault.beginCustomEvaluation(forTab: tabID, documentToken: documentToken)
        defer { application.vault.endCustomEvaluation(forTab: tabID) }

        let knownSecretsBefore = application.vault.recentSecrets(forTab: tabID)
        if inPageWorld {
            // Check untamperable `.agent`-world Vault markers and stamp `window.__ohmCustomScriptRan`
            // strictly in `.agent` (never in `.page`) BEFORE executing in `.page`. Vault fills on
            // `tabID` remain blocked for the entire `beginCustomEvaluation`..`endCustomEvaluation`
            // critical section, and a post-eval `.agent` stamp closes any same-origin document
            // replacement that raced before `.page`.
            let preflightWrapped =
                "(async () => {\n"
                + Self.agentWorldPreflightBody(expectedOrigin: expectedOrigin)
                + "\n})()"
            let preflightRaw: Any?
            do {
                preflightRaw = try await probe(targetPage, world: .agent).evaluateJSON(preflightWrapped)
            } catch {
                throw BrowserBridgeError.scriptError(
                    SecretRedactor.redact(error.localizedDescription, knownSecrets: knownSecretsBefore))
            }
            guard let preflightDict = preflightRaw as? [String: Any] else { throw blocked }
            if preflightDict["ok"] as? Bool != true {
                if preflightDict["error"] as? String == "origin_mismatch" { throw originMismatch }
                throw blocked
            }
            // Re-validate privacy, Space lock, Vault state, document identity, and canonical origin after preflight.
            _ = try validateCustomScriptTarget(
                tabID: tabID, expectedOrigin: expectedOrigin, expectedDocumentToken: documentToken,
                blocked: blocked, originMismatch: originMismatch)
        }

        let wrapped =
            "(async () => {\n"
            + Self.atomicEvaluateBody(
                expectedOrigin: expectedOrigin,
                scriptBody: ProbeScript.redactedEvaluateScript(expression),
                isExpression: true,
                stampMarker: !inPageWorld
            )
            + "\n})()"
        let raw: Any?
        let evalError: Error?
        do {
            raw = try await probe(
                targetPage, world: inPageWorld ? .page : .agent, timeout: Self.customScriptTimeout
            ).evaluateJSON(wrapped)
            evalError = nil
        } catch {
            raw = nil
            evalError = error
        }
        if inPageWorld {
            // While `inFlightEvalCountByTab` still blocks Vault fills, stamp `.agent` on the live
            // document and verify document identity did not shift across eval or post-stamping;
            // fail closed by tainting the tab if stamping failed or navigation occurred.
            let postEvalToken = targetPage.committedNavigationCount
            let postStamped =
                (try? await probe(targetPage, world: .agent).evaluateJSON(
                    "(async () => {\n" + Self.agentWorldPostStampBody + "\n})()"
                )) as? Bool
            let postStampToken = targetPage.committedNavigationCount
            customScriptDocuments[targetPage.enginePage.id, default: []].insert(postEvalToken)
            customScriptDocuments[targetPage.enginePage.id, default: []].insert(postStampToken)
            application.vault.finalizePageWorldEvaluation(
                forTab: tabID,
                expectedDocumentToken: documentToken,
                postEvalDocumentToken: postEvalToken,
                postStampDocumentToken: postStampToken,
                postStampSucceeded: postStamped == true
            )
        }
        if let evalError {
            let knownSecrets = application.vault.recentSecrets(forTab: tabID)
            throw BrowserBridgeError.scriptError(
                SecretRedactor.redact(evalError.localizedDescription, knownSecrets: knownSecrets))
        }
        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        guard let dict = raw as? [String: Any] else { throw blocked }
        if dict["ok"] as? Bool == true {
            guard let value = dict["value"], !(value is NSNull) else { return "" }
            let formatted: String
            if let text = value as? String {
                formatted = text
            } else if JSONSerialization.isValidJSONObject(value),
                let data = try? JSONSerialization.data(withJSONObject: value)
            {
                formatted = String(decoding: data, as: UTF8.self)
            } else {
                formatted = String(describing: value)
            }
            return SecretRedactor.redact(formatted, knownSecrets: knownSecrets)
        }
        switch dict["error"] as? String {
        case "origin_mismatch":
            throw originMismatch
        case "script_error":
            let message = dict["message"] as? String ?? "JavaScript evaluation failed."
            throw BrowserBridgeError.scriptError(SecretRedactor.redact(message, knownSecrets: knownSecrets))
        default:
            throw blocked
        }
    }

    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data {
        try await screenshot(tabID: tabID, annotated: annotated, fullPage: false)
    }

    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        let page = try page(tabID, reading: true)
        await settle(page)
        let enginePage = page.enginePage
        let image: Data?
        if fullPage {
            image = try? await enginePage.export(.png)
        } else {
            image = await withCheckedContinuation { continuation in
                enginePage.capture { continuation.resume(returning: $0) }
            }
        }
        guard let image, !image.isEmpty else {
            throw BrowserBridgeError.scriptError("The page shows nothing to capture.")
        }
        guard !(await showsFilledSecret(tabID, on: page)) else {
            throw BrowserBridgeError.scriptError("The page shows a saved password or code, so it isn't captured.")
        }
        guard annotated, !fullPage else { return image }
        let outline = try await snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
        let size = await viewportSize(of: page) ?? .zero
        return Self.annotate(image, with: outline.annotatedOverlays, viewport: size) ?? image
    }

    /// Whether the page shows in plain sight something Ohm filled into its tab, as one with a button that
    /// reveals a password can. The page's text comes to Ohm to be compared; no secret goes to the page.
    func showsFilledSecret(_ tabID: UUID, on page: BrowserPage) async -> Bool {
        let secrets = application.vault.recentSecrets(forTab: tabID)
        guard !secrets.isEmpty else { return false }
        guard let text = try? await probe(page).evaluate(ProbeScript.plainlyVisibleText) else { return true }
        return secrets.contains { text.contains($0) }
    }

    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    {
        let log = try page(tabID, reading: true).enginePage.console(after: consoleRead[tabID] ?? 0)
        if clear, let last = log.messages.last { consoleRead[tabID] = last.sequence }
        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        return log.messages.map { message in
            let source = message.source.map { message.line > 0 ? "\($0):\(message.line)" : $0 }
            return AgentConsoleEntry(
                level: Self.level(message.level),
                message: SecretRedactor.redact(message.text, knownSecrets: knownSecrets),
                source: source.map { SecretRedactor.redact($0, knownSecrets: knownSecrets) },
                timestampMs: message.at.timeIntervalSince1970 * 1000)
        }
    }

    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    {
        let log = try page(tabID, reading: true).enginePage.network(after: networkRead[tabID] ?? 0)
        if clear, let last = log.requests.last { networkRead[tabID] = last.sequence }
        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        return log.requests.map { request in
            AgentNetworkEntry(
                method: request.method.isEmpty ? "GET" : request.method,
                url: SecretRedactor.redact(request.url, knownSecrets: knownSecrets),
                status: request.status == 0 ? nil : request.status,
                resourceType: request.resourceType,
                mimeType: request.mimeType,
                durationMs: request.duration,
                transferSize: Int(request.bytes),
                errorText: request.failure.map { SecretRedactor.redact($0, knownSecrets: knownSecrets) },
                timestampMs: request.started.timeIntervalSince1970 * 1000)
        }
    }

    // MARK: - Actions - Input

    /// Acts on `ref` with the engine's trusted input when the action is a
    /// click, hover, typing or keys: the page checks the ref, scrolls it into
    /// view and focuses a field, then the engine delivers the input there,
    /// as editors such as ProseMirror and Google Docs need. Nil leaves the
    /// action to the page script, as for a picker input or a key Ohm
    /// doesn't know; the flag says whether the engine's input was trusted.
    private struct FrameTransform {
        let origin: CGPoint
        let scale: CGPoint
        let bounds: CGRect
    }

    /// Resolves `frame`'s accumulated content-box offset, scale, and clipped bounds in the top-level viewport.
    private func resolveFrameTransform(
        for frame: any EnginePageFrame, on page: BrowserPage, scrollIntoView: Bool
    ) async -> FrameTransform? {
        let chain = frame.ancestors + [frame]
        var origin = CGPoint.zero
        var scale = CGPoint(x: 1, y: 1)
        var clip: CGRect?
        var parentProbe = self.probe(page)
        for child in chain {
            guard
                let raw = try? await parentProbe.evaluateJSON(
                    ProbeScript.frameViewportOffsetScript(
                        origin: child.origin, url: child.url, scrollIntoView: scrollIntoView)) as? [String: Any],
                let x = (raw["x"] as? NSNumber)?.doubleValue,
                let y = (raw["y"] as? NSNumber)?.doubleValue,
                let width = (raw["width"] as? NSNumber)?.doubleValue,
                let height = (raw["height"] as? NSNumber)?.doubleValue
            else { return nil }
            let stepSX = (raw["scaleX"] as? NSNumber)?.doubleValue ?? 1
            let stepSY = (raw["scaleY"] as? NSNumber)?.doubleValue ?? 1
            let safeSX = stepSX.isFinite && stepSX > 0 ? stepSX : 1
            let safeSY = stepSY.isFinite && stepSY > 0 ? stepSY : 1
            let stepOrigin = CGPoint(x: origin.x + x * scale.x, y: origin.y + y * scale.y)
            let frameRect = CGRect(
                x: stepOrigin.x, y: stepOrigin.y, width: width * scale.x, height: height * scale.y)
            let nextClip = clip?.intersection(frameRect) ?? frameRect
            guard !nextClip.isNull, nextClip.width > 1, nextClip.height > 1 else { return nil }
            clip = nextClip
            origin = stepOrigin
            scale = CGPoint(x: scale.x * safeSX, y: scale.y * safeSY)
            parentProbe = OhmPageProbeExecutor(page: OhmFrameScripts(frame: child))
        }
        guard let clip else { return nil }
        return FrameTransform(origin: origin, scale: scale, bounds: clip)
    }

    private func actNatively(
        _ kind: PageActionKind, on ref: String, origin: String?, tabID: UUID, expectedGeneration: Int?,
        page: BrowserPage, probe: OhmPageProbeExecutor, point: CGPoint?, frame: (any EnginePageFrame)?
    ) async throws -> (PageActionResult, Bool)? {
        let inputs: (PagePoint) -> [EnginePageInput]
        let preparing: PageActionKind
        switch kind {
        case .click:
            (preparing, inputs) = (kind, { [.click(at: $0)] })
        case .doubleClick:
            (preparing, inputs) = (kind, { [.click(at: $0, count: 2)] })
        case .rightClick:
            (preparing, inputs) = (kind, { [.click(at: $0, button: .secondary)] })
        case .hover:
            (preparing, inputs) = (kind, { [.hover(at: $0)] })
        case .type(let text, _):
            (preparing, inputs) = (kind, { _ in text.isEmpty ? [] : [.type(text)] })
        case .press(let keys):
            guard let presses = Self.presses(keys) else { return nil }
            (preparing, inputs) = (.press(keys: ""), { _ in presses })
        default:
            return nil
        }
        var frameTransform: FrameTransform?
        var preparePoint = point
        if let frame, let point {
            guard let resolved = await resolveFrameTransform(for: frame, on: page, scrollIntoView: true) else {
                return nil
            }
            frameTransform = resolved
            preparePoint = CGPoint(
                x: (point.x - resolved.origin.x) / resolved.scale.x,
                y: (point.y - resolved.origin.y) / resolved.scale.y)
        }
        let prepared = try await probe.act(
            ref: ref, action: preparing, expectedOrigin: origin, prepareOnly: true, point: preparePoint)
        guard prepared.succeeded, let rawRect = prepared.rect else { return (prepared, true) }
        var rect = rawRect
        if let frame {
            let resolved: FrameTransform
            if let frameTransform {
                resolved = frameTransform
            } else if let found = await resolveFrameTransform(for: frame, on: page, scrollIntoView: true) {
                resolved = found
            } else {
                return nil
            }
            rect = ProbeScript.offsetRect(rawRect, by: resolved.origin, scale: resolved.scale)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            guard resolved.bounds.contains(center) else { return nil }
            if let viewport = await viewportSize(of: page),
                !CGRect(origin: .zero, size: viewport).contains(center)
            {
                return nil
            }
        }
        await mark(kind, at: rect, on: page, tabID: tabID)
        // The person sees where it goes before anything changes there.
        if Self.isOnScreen(page) { try await Task.sleep(for: OhmAgentPointerView.lead) }
        if frame == nil, case .type(let text, let clearFirst) = kind, let editor = prepared.editor {
            guard await mayAskEditors(of: page, tabID: tabID) else { return nil }
            try ensureSnapshotGeneration(expectedGeneration, for: tabID, ref: ref)
            let answer =
                try await self.probe(page, world: .page).evaluateJSON(
                    PageEditors.writeScript(text, at: editor, replacingAll: clearFirst)) as? [String: Any]
            // The page script types it as a paste where the editor can't be asked.
            guard answer?["asked"] as? Bool == true else { return nil }
            let error = answer?["error"] as? String
            return (PageActionResult(succeeded: error == nil, error: error, rect: rect), true)
        }
        if case .type = kind {
            let focused: String
            if let inline = prepared.focusedField {
                focused = inline
            } else {
                focused = try await probe.evaluate(Self.focusedFieldScript)
            }
            // Non-text inputs (range, date/time, color) and non-editable ARIA sliders/spinbuttons
            // need atomic value coercion in probe.act; standard text inputs, textareas, contentEditable,
            // and iframes receive native trusted input.
            let atomicOnlyTypes: Set<String> = [
                "none", "range", "date", "time", "datetime-local", "month", "week", "color",
            ]
            guard !atomicOnlyTypes.contains(focused) else { return nil }
        }
        try ensureSnapshotGeneration(expectedGeneration, for: tabID, ref: ref)
        let targetPoint = PagePoint(x: rect.midX, y: rect.midY)
        if case .type = kind, frame != nil || point != nil {
            // Another site's frame takes the keyboard once it is pressed.
            guard await deliver([.click(at: targetPoint)], to: page) == true else { return nil }
        }
        guard let trusted = await deliver(inputs(targetPoint), to: page, paced: kind.isPress) else { return nil }
        return (PageActionResult(succeeded: true, rect: rect, navigatedURL: page.live.url), trusted)
    }

    /// Moves the agent's pointer over the page to `rect`, for the person to see.
    private func mark(_ kind: PageActionKind, at rect: CGRect, on page: BrowserPage, tabID: UUID) async {
        guard hiddenCopies.page(tabID) == nil, let size = await viewportSize(of: page) else { return }
        let gesture: ComputerGesture =
            switch kind {
            case .type, .press: .type
            case .hover: .move
            default: .press
            }
        guard let mark = OhmAgentMark(gesture, at: rect, in: size) else { return }
        OhmPageMarks.shared.marks[tabID] = mark
        marked.insert(tabID)
    }

    /// Delivers `inputs` to `page` in order; answers whether all were
    /// trusted, or nil when the engine refused the first.
    private func deliver(_ inputs: [EnginePageInput], to page: BrowserPage, paced: Bool = false) async -> Bool? {
        var trusted = true
        for (index, input) in inputs.enumerated() {
            guard let delivered = await page.enginePage.deliver(input, timeout: Self.inputTimeout),
                delivered.delivered
            else { return index == 0 ? nil : trusted }
            trusted = trusted && delivered.trusted
            // As fast as a person presses keys. What still answers the last one, such as a game, drops the next.
            if paced, index + 1 < inputs.count { try? await Task.sleep(for: .milliseconds(35)) }
        }
        return trusted
    }

    /// `keys`, space-separated key names each with optional modifiers such
    /// as `Shift+Tab`, as the engine's key presses; nil when one names a key
    /// Ohm doesn't know.
    private static func presses(_ keys: String) -> [EnginePageInput]? {
        var presses: [EnginePageInput] = []
        for token in keys.split(whereSeparator: \.isWhitespace) {
            var parts = token.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
            // "Control++" presses Control and the plus key.
            if token.hasSuffix("++") { parts = parts.dropLast(2) + ["+"] }
            guard let name = parts.popLast(), let key = BrowserAgentKey.named(name) else { return nil }
            var modifiers: KeyModifiers = []
            for modifier in parts {
                switch modifier.lowercased() {
                case "shift": modifiers.insert(.shift)
                case "control", "ctrl": modifiers.insert(.control)
                case "alt", "option": modifiers.insert(.option)
                case "meta", "cmd", "command": modifiers.insert(.command)
                default: return nil
                }
            }
            presses.append(.press(key.pageKey, modifiers: modifiers))
        }
        return presses.isEmpty ? nil : presses
    }

    // MARK: - Actions - Reach

    var browser: BrowserStore { application.browser }
    private var core: OhmKernel { application.browser.core }

    private var frontmostWindowIsPrivate: Bool {
        application.stackedWindowIDs.first == application.privatePages.windowID
    }

    /// The frontmost non-temporary, non-private window's store, or `nil` when
    /// the private window is frontmost. Falls back to `application.browser`
    /// only when no normal window is open yet (for example in headless tests).
    var activeBrowser: BrowserStore? {
        if frontmostWindowIsPrivate { return nil }
        if let front = normalWindowModels().first { return front.browser }
        return application.browser.isPrivateBrowsing ? nil : application.browser
    }

    func normalWindowModels(over space: SpaceModel? = nil) -> [BrowserMacWindowModel] {
        application.normalWindowModels(over: space?.id)
    }

    /// The engine pages open on unless a person moves them.
    private var defaultEngine: EngineKind {
        core.state.engines?.engines.first(where: \.isDefault)?.kind ?? .webKit
    }

    /// `page`'s viewport in CSS pixels, or nil when it doesn't answer.
    private func viewportSize(of page: BrowserPage) async -> CGSize? {
        guard let size = try? await probe(page).evaluateJSON("[innerWidth, innerHeight]") as? [Double], size.count == 2,
            size[0] > 0, size[1] > 0
        else { return nil }
        return CGSize(width: size[0], height: size[1])
    }

    /// The person's own Spaces that aren't locked, in which Ask may work.
    func spaces() -> [SpaceModel] {
        core.state.workspaces.values.filter(\.kind.keepsAppPreferences)
            .flatMap(\.spaces.models)
            .filter { !application.spaceAccess.isLocked($0) }
    }

    /// The Space the agent works in: its own, or nothing while that one is locked. Without one, the Space the front
    /// window shows.
    var workingSpace: SpaceModel? {
        guard let homeSpaceID else { return activeBrowser?.shownSpace }
        return spaces().first { $0.id == homeSpaceID }
    }

    /// Whether some window has tab `tabID` as the one it shows in its Space.
    private func isShown(_ tabID: UUID) -> Bool {
        normalWindowModels().contains { model in
            model.browser.spaceModels.contains { model.browser.selectedTabID(in: $0.id) == tabID }
        }
    }

    func locate(_ tabID: UUID) -> (SpaceModel, TabStateModel)? {
        guard !takenOut().contains(tabID) else { return nil }
        for space in spaces() {
            if let tab = space.tabs.model(tabID), tab.nativeView == nil { return (space, tab) }
        }
        return nil
    }

    /// The unlocked Space of the tab or hidden copy `tabID`.
    private func space(of tabID: UUID) -> SpaceModel? {
        if let spaceID = hiddenCopies.spaceID(tabID) { return spaces().first { $0.id == spaceID } }
        return locate(tabID)?.0
    }

    /// Tab `tabID`'s live page, or the hidden copy's, loaded for Ask when no
    /// window shows it, which renders and keeps its console and network for Ask
    /// this turn. A page on screen already renders, and holding it would make a
    /// page the person isn't typing in believe it has the keyboard, so `reading`
    /// leaves that alone.
    func page(_ tabID: UUID, reading: Bool = false) throws -> BrowserPage {
        // A step that outlives its turn must not wake the pages the turn let go.
        guard !isReleased, !Task.isCancelled else { throw CancellationError() }
        // Asked again as each step reaches the page, which the person may have taken out since it was allowed.
        guard !takenOut().contains(tabID) else { throw AgentDispatchError.tabTakenOut }
        personActivity.start()
        guard let space = self.space(of: tabID),
            let page = hiddenCopies.page(tabID)
                ?? locate(tabID).flatMap({ application.pages.agentPage(for: $0.1, in: $0.0) })
        else { throw BrowserBridgeError.tabNotFound(tabID) }
        touchAgentTab(tabID)
        guard page.live.url.map({ URL(string: $0).map(Self.isReadable) ?? true }) ?? true else {
            throw BrowserBridgeError.scriptError("This is one of Ohm's own pages, which agents can't use.")
        }
        if let question = desk(tabID, page).question { throw BrowserBridgeError.scriptError(question.agentPrompt) }
        if hiddenCopies.page(tabID) == nil { onWork?(tabID) }
        // It works in one thing at a time.
        OhmUsedApps.shared.rest(agentID)
        let enginePage = page.enginePage
        if held[tabID] != enginePage.id, !(reading && Self.isOnScreen(page)),
            enginePage.holdRendering(
                true,
                size: normalWindowModels(over: space).first?.pages.presentationWindow?.contentLayoutRect.size
                    ?? NSApp.mainWindow?.contentLayoutRect.size ?? CGSize(width: 1280, height: 800))
        {
            held[tabID] = enginePage.id
        }
        if observed[tabID] != enginePage.id, enginePage.observeActivity(true) {
            observed[tabID] = enginePage.id
            consoleRead[tabID] = nil
            networkRead[tabID] = nil
        }
        return page
    }

    /// The desk that takes what tab `tabID`'s page asks.
    private func desk(_ tabID: UUID, _ page: BrowserPage) -> OhmPageDesk {
        let desk = desks[tabID] ?? OhmPageDesk { [weak page] in page.map { !Self.isOnScreen($0) } ?? true }
        desks[tabID] = desk
        page.agentDesk = desk
        return desk
    }

    /// Whether agents may read what is at `url`: the web, and files on this Mac.
    static func isReadable(_ url: URL) -> Bool {
        url.webScheme != nil || url.isFileURL || url.absoluteString == "about:blank"
    }

    private func agentEnginePage(_ tabID: UUID) -> EnginePage? {
        (hiddenCopies.page(tabID) ?? application.pages.residentPage(ofTab: tabID))?.enginePage
    }

    // MARK: - Actions - Sharing the page

    private static let interruptedMessage =
        "The person started using the page, so this stopped where it was. Leave their tab to them: finish in a browser_copy, or tell them what is left."

    /// Whether a window shows `page` now.
    static func isOnScreen(_ page: BrowserPage) -> Bool {
        let view = page.nativeView
        guard let window = view.window else { return false }
        return window.isVisible && !window.isMiniaturized && !view.isHiddenOrHasHiddenAncestor
    }

    /// Waits until the person pauses before a page they can see moves, and says
    /// in the window that it will. Throws, having moved nothing, when they are
    /// watching full screen, go on using the page, or took it back since the
    /// agent last moved it. A page out of sight needs no turn.
    func takeTurn(on page: BrowserPage, tabID: UUID) async throws {
        guard hiddenCopies.page(tabID) == nil, Self.isOnScreen(page) else { return }
        var gate = gates[tabID] ?? VisiblePageGate()
        defer { gates[tabID] = gate }
        if let moved = lastMoved[tabID], let used = personActivity.lastUse(of: page), used > moved {
            lastMoved[tabID] = nil
            gate.acknowledgeInterruption()
            throw BrowserBridgeError.scriptError(Self.interruptedMessage)
        }
        let deadline = ContinuousClock.now + Self.patience
        while true {
            gate.fullScreenChanged(entered: page.isContentFullscreen)
            let isUsing = personActivity.lastUse(of: page).map { $0 + OhmPersonActivity.pause > .now } ?? false
            if isUsing { gate.personTouched() } else { gate.personPaused() }
            gate.acknowledgeInterruption()
            gate.begin()
            if gate.agentMoving { break }
            guard !gate.isFullScreen else {
                throw BrowserBridgeError.scriptError(
                    "The person is watching this page full screen, so nothing was done to it. Ask before you change it."
                )
            }
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                throw BrowserBridgeError.scriptError(
                    "The person is using this page, so nothing was done to it. Work in a browser_copy, or ask them.")
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        announce(on: page)
    }

    func endTurn(_ tabID: UUID) {
        guard gates[tabID] != nil else { return }
        gates[tabID]?.end()
        lastMoved[tabID] = .now
    }

    /// Says in the window showing `page` that the agent is using it.
    private func announce(on page: BrowserPage) {
        if let lastNotice, lastNotice + Self.noticeInterval > .now { return }
        guard
            let model = normalWindowModels().first(where: {
                $0.pages.presentationWindow != nil && $0.pages.presentationWindow === page.nativeView.window
            })
        else { return }
        lastNotice = .now
        model.chrome.showNotice(
            BrowserNotice(
                message: String(localized: "\(agentName) is using this page"), systemImage: "cursorarrow.rays",
                action: stopAgents.map { BrowserNoticeAction(title: String(localized: "Stop"), perform: $0) }))
    }

    /// Keeps a hidden copy silent where its engine's documents take no script
    /// of Ohm's before they start; a silent document stays as it is.
    private func silence(_ page: BrowserPage) async {
        _ = try? await probe(page).evaluateJSON(PageMediaScript.silenceScript)
    }

    func probe(_ page: BrowserPage, world: PageScriptWorld = .agent, timeout: Duration = scriptTimeout)
        -> OhmPageProbeExecutor
    {
        OhmPageProbeExecutor(page: OhmEnginePageScripts(page: page.enginePage, timeout: timeout, world: world))
    }

    /// Waits until `page` shows a document and stops loading, or fails to, for
    /// up to `timeout`. Polls at 10 ms and exits early once a committed page is
    /// interactive/complete so trailing analytics/ad pixels never stall agents.
    func settle(_ page: BrowserPage, timeout: Duration = loadTimeout) async {
        let deadline = ContinuousClock.now + timeout
        var committedSince: ContinuousClock.Instant?
        var lastReadyCheck: ContinuousClock.Instant?
        while page.committedNavigationCount == 0 || page.live.isLoading || page.live.pendingURL != nil,
            ContinuousClock.now < deadline, !Task.isCancelled
        {
            // A page closed while it loads never arrives.
            if page.enginePage.closed { break }
            if page.live.failure != nil, !page.live.isLoading, page.live.pendingURL == nil { break }
            let now = ContinuousClock.now
            if page.committedNavigationCount > 0 && page.live.pendingURL == nil {
                if let since = committedSince {
                    if now - since >= .milliseconds(120),
                        lastReadyCheck.map({ now - $0 >= .milliseconds(60) }) ?? true
                    {
                        lastReadyCheck = now
                        if let rs = try? await probe(page, timeout: .milliseconds(250)).evaluate("document.readyState"),
                            rs == "complete" || rs == "interactive"
                        {
                            break
                        }
                    }
                } else {
                    committedSince = now
                }
            } else {
                committedSince = nil
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func ensureSnapshotGeneration(_ expectedGeneration: Int?, for tabID: UUID, ref: String) throws {
        guard let expectedGeneration else { return }
        let currentGeneration = Self.latestGenerationByTab[tabID]
        guard currentGeneration == expectedGeneration else {
            let currentText = currentGeneration.map(String.init) ?? "none"
            throw BrowserBridgeError.scriptError(
                "Snapshot reference \(ref) is stale (expected generation \(expectedGeneration), current is \(currentText)). Take a fresh snapshot."
            )
        }
    }

    func forget(_ tabID: UUID) {
        refs[tabID] = nil
        frames[tabID] = nil
        Self.latestGenerationByTab[tabID] = nil
        trees[tabID] = nil
    }

    private func copySummary(_ id: UUID) -> AgentTabSummary? {
        guard let page = hiddenCopies.page(id), let space = self.space(of: id) else { return nil }
        let engine = page.corePage.state?.engine
        return AgentTabSummary(
            id: id, title: page.live.title, urlString: page.live.url ?? page.live.pendingURL ?? "", isBackground: true,
            engine: engine.map { $0 == defaultEngine ? .webkit : .compatibility } ?? .webkit, spaceID: space.id,
            spaceName: space.settings.name, isMuted: true, isAgentTab: true, isHiddenCopy: true)
    }

    private func summary(of tab: TabStateModel, in space: SpaceModel, activeID: UUID?) -> AgentTabSummary {
        let engine = application.pages.residentPage(ofTab: tab.id)?.corePage.state?.engine
        let isPrivate =
            core.state.workspaces.values.first { $0.spaces.model(space.id) != nil }?.kind.isPrivate ?? true
        let copiedURLString: String? =
            isPrivate
            ? nil
            : tab.url.flatMap(URL.init(string:)).flatMap {
                $0.webScheme != nil ? core.linkToCopy($0, title: tab.displayTitle).url?.absoluteString : nil
            }
        return AgentTabSummary(
            id: tab.id, title: tab.displayTitle, urlString: tab.url ?? "", isPrivate: isPrivate,
            isActive: tab.id == activeID, isBackground: tab.placement == .agent && tab.id != activeID,
            engine: engine.map { $0 == defaultEngine ? .webkit : .compatibility } ?? .webkit,
            spaceID: space.id, spaceName: space.settings.name, isPinned: tab.placement == .pinned,
            customTitle: tab.customTitle, isAgentTab: tab.agentID == agentID, copiedURLString: copiedURLString)
    }

    // MARK: - Actions - Parsing

    /// The probe action `name` asks for; a name it doesn't know, such as
    /// submit, clicks.
    private static func action(_ name: String, text: String?, clearFirst: Bool, place: AgentActPlace)
        -> PageActionKind
    {
        let text = text ?? ""
        switch name.lowercased() {
        case "press": return .press(keys: text)
        case "type": return .type(text: text, clearFirst: clearFirst)
        case "select": return .select(value: text)
        case "focus": return .focus
        case "hover": return .hover
        case "upload": return .upload
        case "doubleclick": return .doubleClick
        case "rightclick": return .rightClick
        case "drag": return .drag(to: place.to, toRef: place.toRef)
        case "scroll":
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "bottom", "end": return .scroll(deltaX: 0, deltaY: 100_000)
            case "top", "start": return .scroll(deltaX: 0, deltaY: -100_000)
            case "up": return .scroll(deltaX: 0, deltaY: -400)
            case let amount: return .scroll(deltaX: 0, deltaY: Double(amount) ?? 400)
            }
        default: return .click
        }
    }

    private static func level(_ level: PageConsoleLevel) -> AgentConsoleLevel {
        switch level {
        case .debug: .debug
        case .log: .log
        case .info: .info
        case .warning: .warn
        case .error: .error
        }
    }

    /// Encodes `value` as a JSON string literal, or `"null"` when absent.
    private static func jsonStringLiteralOrNull(_ value: String?) -> String {
        guard let value,
            let data = try? JSONSerialization.data(withJSONObject: [value]),
            let array = String(data: data, encoding: .utf8),
            array.count >= 2
        else {
            return "null"
        }
        return String(array.dropFirst().dropLast())
    }

    private static let stampCustomScriptRanJS = """
        try {
          if (window.__ohmCustomScriptRan !== true) {
            Object.defineProperty(window, '__ohmCustomScriptRan', {
              value: true, writable: false, configurable: false
            });
          }
        } catch (_) {}
        """

    /// What every script of an agent's runs behind: the page still at `expectedOrigin`, nothing the vault filled in
    /// it, and (when `stampMarker` is true, reserved strictly for the isolated `.agent` world) the mark that keeps
    /// the vault from filling it afterwards.
    private static func agentScriptGuard(expectedOrigin: String?, stampMarker: Bool) -> String {
        let markerCheck =
            stampMarker
            ? """
            \(stampCustomScriptRanJS)
            if (window.__ohmCustomScriptRan !== true) {
              return { ok: false, error: 'vault_filled' };
            }
            """ : ""
        return """
            const __ohmExpectedOrigin = \(jsonStringLiteralOrNull(expectedOrigin?.lowercased()));
            if (__ohmExpectedOrigin !== null) {
              const __ohmActualOrigin = String(window.location.origin || '').toLowerCase();
              if (__ohmActualOrigin !== __ohmExpectedOrigin) {
                return { ok: false, error: 'origin_mismatch' };
              }
            }
            if (window.__ohmVaultDocumentFilled === true) {
              return { ok: false, error: 'vault_filled' };
            }
            const __ohmHasFilled = (root) => {
              if (!root || typeof root.querySelector !== 'function') return false;
              if (root.querySelector('[data-ohm-vault-filled]')) return true;
              for (const node of root.querySelectorAll('*')) {
                if (node.shadowRoot && __ohmHasFilled(node.shadowRoot)) return true;
                if (node.tagName === 'IFRAME') {
                  try {
                    if (node.contentDocument && __ohmHasFilled(node.contentDocument)) return true;
                  } catch (_) {}
                }
              }
              return false;
            };
            if (__ohmHasFilled(document)) {
              return { ok: false, error: 'vault_filled' };
            }
            \(markerCheck)
            """
    }

    static func atomicEvaluateBody(
        expectedOrigin: String?,
        scriptBody: String,
        isExpression: Bool,
        stampMarker: Bool = false
    ) -> String {
        let invoke =
            isExpression
            ? "const __ohmValue = await (\(scriptBody));"
            : "const __ohmValue = await (async () => {\n\(scriptBody)\n})();"
        return """
            \(agentScriptGuard(expectedOrigin: expectedOrigin, stampMarker: stampMarker))
            try {
              \(invoke)
              return { ok: true, value: __ohmValue ?? null };
            } catch (__ohmError) {
              return {
                ok: false,
                error: 'script_error',
                message: String(__ohmError && __ohmError.message ? __ohmError.message : __ohmError)
              };
            }
            """
    }

    /// `.agent`-world preflight body that checks origin, checks untamperable Vault DOM/window markers,
    /// and stamps immutable `window.__ohmCustomScriptRan = true` in `.agent` before any `.page`-world eval.
    static func agentWorldPreflightBody(expectedOrigin: String?) -> String {
        """
        \(agentScriptGuard(expectedOrigin: expectedOrigin, stampMarker: true))
        return { ok: true };
        """
    }

    /// `.agent`-world post-eval stamp run before releasing `endCustomEvaluation`, ensuring any same-origin
    /// document replacement that raced between preflight and `.page` execution is also stamped in `.agent`.
    static let agentWorldPostStampBody = "\(stampCustomScriptRanJS)\nreturn window.__ohmCustomScriptRan === true;"

    private static let customScriptMarkerCheckScript = """
        (() => window.__ohmCustomScriptRan === true)()
        """

    /// What the focused element takes: an input's type, `text` for a text
    /// area, an editable element or a frame, or `none`.
    private static let focusedFieldScript = """
        (() => {
          let el = document.activeElement;
          while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
          if (!el || el === document.body) return 'none';
          if (el.isContentEditable) return 'contenteditable';
          if (el.tagName === 'IFRAME') return 'iframe';
          if (el.tagName === 'INPUT') return (el.type || 'text').toLowerCase();
          return el.tagName === 'TEXTAREA' ? 'textarea' : 'none';
        })()
        """

    // MARK: - Actions - Annotation

    /// `png` with each element of `overlays` boxed and labelled with its
    /// ref, never its value; `viewport` is the page's size in CSS pixels.
    private static func annotate(_ png: Data, with overlays: [AnnotatedOverlayDescriptor], viewport: CGSize) -> Data? {
        guard let base = NSBitmapImageRep(data: png), let cgImage = base.cgImage, viewport.width > 0,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: cgImage.width, pixelsHigh: cgImage.height, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let scale = size.width / viewport.width
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.draw(cgImage, in: CGRect(origin: .zero, size: size))
        let accent = NSColor.controlAccentColor
        let font = NSFont.monospacedSystemFont(ofSize: 11 * scale, weight: .bold)
        for overlay in overlays {
            let box = CGRect(
                x: overlay.rect.minX * scale, y: size.height - overlay.rect.maxY * scale,
                width: overlay.rect.width * scale, height: overlay.rect.height * scale)
            guard box.width > 1, box.height > 1 else { continue }
            accent.setStroke()
            let outline = NSBezierPath(roundedRect: box, xRadius: 3 * scale, yRadius: 3 * scale)
            outline.lineWidth = 2 * scale
            outline.stroke()
            let label = NSAttributedString(
                string: overlay.shortRef, attributes: [.font: font, .foregroundColor: NSColor.white])
            let labelSize = label.size()
            let tag = CGRect(
                x: box.minX, y: min(box.maxY, size.height - labelSize.height - 2 * scale),
                width: labelSize.width + 6 * scale, height: labelSize.height + 2 * scale)
            accent.setFill()
            NSBezierPath(roundedRect: tag, xRadius: 2 * scale, yRadius: 2 * scale).fill()
            label.draw(at: CGPoint(x: tag.minX + 3 * scale, y: tag.minY + scale))
        }
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// Runs Ohm's probes in a page's agent world, or its own world when asked,
/// through Ohm's engine, so they work the same on WebKit and Chromium.
@MainActor
struct OhmEnginePageScripts: OhmPageScriptRunning {
    let page: EnginePage
    let timeout: Duration
    var world: PageScriptWorld = .agent

    func runProbe(_ body: String) async throws -> Any? {
        guard let evaluated = await page.evaluate(body, in: world, timeout: timeout) else {
            throw OhmPageScriptFailure(message: "The page didn’t answer in time.")
        }
        if let error = evaluated.error { throw OhmPageScriptFailure(message: error) }
        guard let json = evaluated.json else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    }
}

/// Runs Ohm's probes in one frame of another site.
@MainActor
struct OhmFrameScripts: OhmPageScriptRunning {
    let frame: any EnginePageFrame

    func runProbe(_ body: String) async throws -> Any? { try await frame.evaluate(body) }
}
