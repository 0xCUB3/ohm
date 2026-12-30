import Foundation
import OSLog

/// A page the core opened for this platform. Its identity is made here and
/// never depends on the engine. Giving it a new owner, loading an address in
/// it or releasing it goes through the core; a page is released once, and the
/// core then asks its engine to close what it holds. Its live state is the
/// core's, read from `CoreState`.
@MainActor
final class CorePage {
    // MARK: - Static Variables

    private static let logger = DiagnosticLog.pages.logger

    /// Times each step through a page's history, from the person's input to
    /// the command the core hands its engine, for Instruments.
    static let historySignposter = DiagnosticLog.pageHistory.signposter

    // MARK: - Types

    /// Each consumer owns a separate token, independent of engine rendering.
    @MainActor
    final class ResidencyHold {
        // MARK: - Variables

        let page: CorePage
        private let token: UUID
        private var isReleased = false

        // MARK: - Initializers

        fileprivate init(page: CorePage, token: UUID) {
            self.page = page
            self.token = token
        }

        // MARK: - Actions

        func release() {
            guard !isReleased else { return }
            isReleased = true
            page.releaseResidencyHold(token)
        }

        isolated deinit { release() }
    }

    // MARK: - Variables

    let id: UUID
    private weak var core: OhmKernel?
    private(set) var isReleased = false
    /// The owner kept what it needs to bring the page back when it released it.
    private var keptState = false
    /// Runs when the core moved the page to another engine, so its owner
    /// hosts it there; `movedHost(from:)` answers what it hosts. Set by the
    /// page's owner.
    var engineMoved: (@MainActor () -> Void)?

    /// The core's model of the page, until the page is gone.
    var state: PageStateModel? { core?.state.pages[id] }

    /// What the page shows now as the core holds it: its engine's latest
    /// report and why its latest navigation failed. Blank until the core
    /// holds the page.
    var live: PageLiveStateModel { state?.live ?? .blank }

    /// What the content filter stopped of the document the page shows.
    var blocking: PageBlocking { core?.state.pageBlocking[id] ?? .none }

    /// The rows that say which engine this page and its site use, the same
    /// wherever Ohm offers them. Empty on a device with one engine. Read as
    /// state, so a view follows what the rows are made from.
    var engineRows: [BrowserEngineRow] {
        guard !isReleased, let core, let state, (engines?.engines.count ?? 0) > 1 else { return [] }
        _ = (state.engine, live.address, core.state.enginePreferences)
        return (try? core.query(PageEngineMenu(pageID: id)))?.rows.compactMap(BrowserEngineRow.init) ?? []
    }

    /// The page's engine, while it is not the one new pages open on.
    var unusualEngine: EngineKind? {
        guard let engine = state?.engine, engines?.badged.contains(engine) == true else { return nil }
        return engine
    }

    // MARK: - Initializers

    init(id: UUID = UUID(), core: OhmKernel) {
        self.id = id
        self.core = core
    }

    // MARK: - Actions - Residency

    func acquireResidencyHold() -> ResidencyHold? {
        let token = UUID()
        guard send(AcquirePageResidency(pageID: id, token: token), refusal: "holding page \(id)") else { return nil }
        return ResidencyHold(page: self, token: token)
    }

    private func releaseResidencyHold(_ token: UUID) {
        send(ReleasePageResidency(pageID: id, token: token), refusal: "releasing the hold on page \(id)")
    }

    // MARK: - Actions - Zoom

    /// What the core keeps as the zoom of `url`'s site in the page's profile;
    /// nil once the page is released, or while the core refuses to say, as
    /// for a page it does not host yet.
    func siteZoom(for url: URL) -> SiteZoomPreference? {
        guard !isReleased else { return nil }
        return try? core?.query(SavedSiteZoom(pageID: id, url: url.absoluteString))
    }

    /// Has the core keep `factor` as the zoom of `url`'s site in the page's
    /// profile, or none when nil. False when it refused.
    func setSiteZoom(_ factor: Double?, for url: URL) -> Bool {
        send(SetSiteZoom(pageID: id, url: url.absoluteString, factor: factor), refusal: "the site zoom")
    }

    /// Calls `handler` with each site zoom a profile keeps that changed, for
    /// as long as `owner` lives.
    func followSiteZoom(_ owner: AnyObject, _ handler: @escaping @MainActor (SiteZoomChanged) -> Void) {
        core?.followSiteZoom(owner, handler)
    }

    // MARK: - Actions - Content blocking

    /// Has the core count the requests the content filter stopped of the
    /// page's document, from nothing when the document is new.
    func recordBlocked(_ hosts: [BlockedHost], startsDocument: Bool) {
        guard !isReleased else { return }
        _ = try? core?.send(RecordBlockedRequests(pageID: id, startsDocument: startsDocument, hosts: hosts))
    }

    // MARK: - Actions - Sign-ins

    /// Where the page stands in signing in with an account the person has elsewhere.
    var signInStage: SignInStage { state?.signIn ?? .none }

    /// Tells the core the person pressed `control` in the document or a frame at `origin`.
    func pressed(_ control: String?, at origin: CredentialOrigin, showing sight: SignInSight) {
        guard !isReleased else { return }
        _ = try? core?.send(PressSignIn(pageID: id, frame: origin, sight: sight, control: control))
    }

    /// Tells the core what the page shows while it signs in.
    func saw(_ sight: SignInSight) {
        guard !isReleased else { return }
        _ = try? core?.send(SeeSignIn(pageID: id, sight: sight))
    }

    /// Calls `handler` with each sign-in with an account from elsewhere that
    /// worked, for as long as `owner` lives.
    func followProviderSignIns(_ owner: AnyObject, _ handler: @escaping @MainActor (SignedInWithProvider) -> Void) {
        core?.followProviderSignIns(owner, handler)
    }

    // MARK: - Actions - Engines

    /// What the platform hosts for the page now that the core moved it off
    /// engine `current`; nil when it did not move.
    func movedHost(from current: EngineKind) -> (any EngineHostedPage)? {
        core?.engines.movedHost(for: self, from: current)
    }

    // MARK: - Actions - Data

    /// Erases what the sites of `hosts` keep in `categories` from every
    /// engine's store for profile `profileID`, the page's, and answers whether
    /// each engine erased all of it.
    func eraseSiteData(
        hosts: [String], categories: [BrowsingDataCategory], profileID: UUID, ephemeral: Bool
    ) async -> Bool {
        guard let core else { return false }
        return await core.deleteData(
            DeleteSiteData(
                requestID: UUID(), profileID: profileID, ephemeral: ephemeral, hosts: hosts, categories: categories))
    }

    // MARK: - Actions - Ownership

    /// Gives the page to `tabID` in a Space of `workspaceID`, or to a transient
    /// request when `tabID` is nil, hosted by `windowID`. False when a rule
    /// refuses it, such as a window that already hosts a page for the tab or a
    /// Space with another profile.
    func move(to workspaceID: UUID, spaceID: UUID, tabID: UUID?, windowID: UUID) -> Bool {
        send(
            MovePage(pageID: id, workspaceID: workspaceID, spaceID: spaceID, tabID: tabID, windowID: windowID),
            refusal: "moving page \(id)")
    }

    /// Tells the core the page is gone. `keepingState` says its owner kept what
    /// it needs to bring the page back. A page unloaded that way may be
    /// released again for good, so the core forgets what it showed; any other
    /// call after the first changes nothing.
    func release(keepingState: Bool) {
        guard !isReleased || (keptState && !keepingState) else { return }
        let isFirst = !isReleased
        isReleased = true
        keptState = keepingState
        _ = try? core?.send(ReleasePage(pageID: id, keepsState: keepingState))
        if isFirst { core?.engines.forget(id) }
    }

    /// The core unloaded the page under memory pressure and already asked its
    /// engine to close it, keeping what brings it back; the page is released
    /// without telling the core again.
    func unloaded() {
        guard !isReleased else { return }
        isReleased = true
        core?.engines.forget(id)
    }

    // MARK: - Actions - Navigation

    /// Asks the core to load what the person typed or chose, an address or
    /// words to search for, which the core resolves by the rules of the
    /// page's Space and engine. False when a rule refuses it, such as a locked
    /// Space or input that names nothing a page can load.
    @discardableResult
    func navigate(to input: String) -> Bool {
        send(Navigate(pageID: id, input: input), refusal: "navigating page \(id)")
    }

    /// Asks the core to load `url`, an address Ohm already holds such as
    /// the tab's stored location, as it is rather than as typed words. False
    /// when a rule refuses it.
    @discardableResult
    func load(_ url: URL) -> Bool {
        send(LoadAddress(pageID: id, url: url.absoluteString), refusal: "loading address in page \(id)")
    }

    /// This device's link preferences, as the core last published them.
    var linkPreferences: LinkPreferences? { core?.state.linkPreferences }

    /// Whether a window the page opened with `gesture`, which its engine
    /// accepted, comes to the front. A core that cannot answer brings it
    /// forward, as an ordinary new-window request does.
    func selectsOpenedWindow(gesture: LinkGesture) -> Bool {
        (try? core?.query(OpenedWindowSelection(gesture: gesture)))?.selects ?? true
    }

    /// Tells the core no page will load a link the page's engine staged, so
    /// the engine forgets it. A link its engine keeps itself needs nothing.
    func discardStagedLink(_ link: BrowserEngineNavigation) {
        guard link.sourcePageID == id else { return }
        _ = try? core?.send(DiscardStagedLink(sourcePageID: id, stagedLinkID: link.linkID))
    }

    /// How this page's still-waiting question is presented.
    func promptSurface(for promptID: UUID) -> PromptSurface? {
        guard !isReleased else { return nil }
        return try? core?.query(PreparedPagePrompt(pageID: id, promptID: promptID))
    }

    func scriptDialogDisplay(for promptID: UUID) -> PromptDisplay? {
        guard let surface = promptSurface(for: promptID) else { return nil }
        switch surface {
        case .buttonPrompt(let prompt): return prompt.display
        case .scriptTextPrompt(let prompt): return prompt.display
        case .signInPrompt, .anchoredPermissionPrompt, .fileDestinationPrompt, .extensionConsentPrompt: return nil
        }
    }

    /// Sends the person's answer to a question the core asked about the page.
    /// An answer to a question that no longer waits changes nothing.
    func answer(_ intent: some PromptIntent) {
        _ = try? core?.send(intent)
    }

    /// The entries the page can go back and forward to, nearest first, as the
    /// core keeps its history. Empty before the core holds the page.
    var history: PageHistoryList {
        (try? core?.query(PageHistoryEntries(pageID: id))) ?? PageHistoryList(back: [], forward: [])
    }

    /// The page's back and forward history as its tab's archive keeps it
    /// across a relaunch, opaque here; nil for none.
    var archivedHistory: Data? {
        (try? core?.query(ArchivedPageHistory(pageID: id)))?.archive
    }

    /// Moves the page `offset` entries through its history: back when
    /// negative. Going back from a failed navigation leaves the failure first.
    func stepHistory(by offset: Int) {
        guard !isReleased, offset != 0, let core else { return }
        let interval = Self.historySignposter.beginInterval("Step History")
        defer { Self.historySignposter.endInterval("Step History", interval) }
        _ = try? core.send(StepHistory(pageID: id, offset: offset))
    }

    /// Moves the page to the history entry `entryID` names, as a menu offered it.
    func showHistoryEntry(_ entryID: UUID) {
        guard !isReleased, let core else { return }
        let interval = Self.historySignposter.beginInterval("Show History Entry")
        defer { Self.historySignposter.endInterval("Show History Entry", interval) }
        _ = try? core.send(ShowHistoryEntry(pageID: id, entryID: entryID))
    }

    // MARK: - Actions - Engines

    /// The engines this device registered, as the core last published them,
    /// or nil before one registered.
    var engines: EngineRoster? { core?.state.engines }

    /// Runs `choice`, one of the page's `engineRows`.
    func choose(_ choice: MenuChoice) {
        let context = CommandContext(
            windowID: state?.windowID, pageID: id, layoutDirection: .leftToRight, pageFacts: nil,
            selectionRevision: nil)
        send(ChooseMenuEntry(choice: choice, context: context), refusal: "choosing engine menu entry for page \(id)")
    }

    /// Moves this page alone to `engine`, which loads what it showed; the
    /// site's other pages keep opening where they did. False when a rule
    /// refuses it, such as a locked Space or an engine this device did not
    /// register.
    @discardableResult
    func move(to engine: EngineKind) -> Bool {
        send(
            RehostPage(pageID: id, engine: engine, remembersSite: false),
            refusal: "rehosting page \(id)")
    }

    @discardableResult
    private func send(_ intent: some Intent, refusal: @autoclosure () -> String) -> Bool {
        guard !isReleased, let core else { return false }
        do {
            _ = try core.send(intent)
            return true
        } catch {
            let reason = refusal()
            Self.logger.debug("The core refused \(reason, privacy: .public): \(String(describing: error))")
            return false
        }
    }

    // MARK: - Actions - Picture in Picture

    func returnPictureInPictureToSource(explicit: Bool = false) {
        guard !isReleased, let core else { return }
        _ = try? core.send(FocusPictureInPictureSource(pageID: id, explicit: explicit))
    }

    // MARK: - Actions - Reports

    /// Reports what the page's engine saw it do, through that engine. `icon`
    /// is the image a `PageIconChanged` names. A released page reports nothing.
    func report(_ event: some EngineEvent, icon: Data? = nil) {
        guard !isReleased else { return }
        core?.engines.report(event, for: id, icon: icon)
    }
}
