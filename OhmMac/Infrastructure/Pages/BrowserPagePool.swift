import AppKit
import Foundation
import Observation
import os

@Observable
@MainActor
final class BrowserPagePool:
    BrowserPageOwner,
    BrowserDefaultPageZoomObserving
{
    // MARK: - Types

    struct Card {
        let tab: BrowserPageTab
        let page: BrowserPage
        let restoration: BrowserTabStateCoordinator.Restoration?
    }

    /// A presented card whose page waits for its archived history. Only the
    /// opening the pool still holds for a tab may open that tab's page.
    @MainActor
    private final class Opening {
        let read: BrowserTabStateCoordinator.Read
        var task: Task<Void, Never>?

        init(read: BrowserTabStateCoordinator.Read) { self.read = read }

        func cancel() {
            task?.cancel()
            read.cancel()
        }
    }

    /// An accepted navigation queued for a cold tab while its archived history is being read.
    private struct PendingNavigation {
        let spaceID: UUID
        let profileID: UUID
        let run: (BrowserPage) -> Bool
    }

    // MARK: - Static Variables

    private static let popupWindowWait: Duration = .seconds(30)
    @ObservationIgnored private static let lifecycleSignposter = DiagnosticLog.webKitLifecycle.signposter

    // MARK: - Variables

    private(set) var activeTabID: UUID? {
        willSet {
            if let activeTabID, activeTabID != newValue,
                tabRuntimes[activeTabID]?.presentationWindowID == windowID,
                !runtimeStore.isPresented(activeTabID, outside: windowID)
            {
                activePage?.translation.suspend()
            }
        }
    }

    /// Observable cards currently presented in column order, derived from the core.
    private(set) var presentedTabIDs: [UUID] = [] {
        didSet {
            for tabID in openings.keys where !presentedTabIDs.contains(tabID) { cancelOpening(of: tabID) }
            if presentedTabIDs != oldValue { runtimeStore.updatePresentation(of: self) }
        }
    }
    @ObservationIgnored private var openings: [UUID: Opening] = [:]
    @ObservationIgnored private var pendingNavigations: [UUID: PendingNavigation] = [:]
    @ObservationIgnored var lastPresentationKey: PresentationKey?
    var residencyRevision: Int { runtimeStore.revision }
    let runtimeStore: BrowserPageRuntimeStore
    @ObservationIgnored let browser: BrowserStore
    var windowID: UUID { browser.windowID }
    var isWindowOpen: Bool { !browser.isClosed }
    @ObservationIgnored private(set) weak var presentationWindow: NSWindow?
    private(set) var isWindowFocused = true
    var publishesPageMetadataCentrally: Bool { runtimeStore.publishesPageMetadataCentrally }
    let downloadCenter: BrowserDownloadCenter
    let permissionCenter: BrowserSitePermissionCenter
    private var tabRuntimes: [UUID: BrowserTabRuntime] { runtimeStore.runtimes }
    @ObservationIgnored let serverTrustOverrides: BrowserServerTrustOverrideStore
    @ObservationIgnored private let workspaceKind: WorkspaceKind
    @ObservationIgnored let usesEphemeralWebsiteDataStores: Bool
    @ObservationIgnored private let pageZoomPreferences: BrowserDefaultPageZoomStore
    @ObservationIgnored private let dialogPresenter: BrowserDialogPresenter
    @ObservationIgnored var popupWindowPresenter: ((BrowserQuickWindowRequest) -> Void)?
    @ObservationIgnored var isPeekOpen: (BrowserPeekRequest) -> Bool = { _ in false }
    @ObservationIgnored var dismissPeek: (BrowserPeekRequest) -> Void = { _ in }
    @ObservationIgnored private let openModifiedLink: ModifiedLinkOpener
    @ObservationIgnored private let openPeek: (BrowserPeekRequest) -> Void
    @ObservationIgnored private let handleLinkDrag: (BrowserPeekInteractionEvent) -> Void
    @ObservationIgnored private let splitLinkHost: BrowserSplitLinkHost
    @ObservationIgnored let linkDestinationHost: BrowserLinkDestinationHost
    @ObservationIgnored private let hostedNotificationCenter: (any BrowserHostedWebNotificationCentering)?
    @ObservationIgnored let mediaSessionStore: BrowserMediaSessionStore?
    @ObservationIgnored private let activateHostedNotificationSource: (UUID, UUID) -> Void
    @ObservationIgnored private let loadHTTPAuthenticationCredential: HTTPAuthenticationCredentialLoader
    @ObservationIgnored private let saveHTTPAuthenticationCredential: HTTPAuthenticationCredentialSaver
    @ObservationIgnored let contentBlocking: BrowserContentBlockingController
    var host: BrowserPageHost { runtimeStore.host }

    // MARK: - Initializers

    init(
        browser: BrowserStore, runtimeStore: BrowserPageRuntimeStore? = nil,
        serverTrustOverrides: BrowserServerTrustOverrideStore? = nil, workspaceKind: WorkspaceKind = .persistent,
        usesEphemeralWebsiteDataStores: Bool = BrowserLaunchEnvironment.current.usesEphemeralProfileStorage,
        pageZoomPreferences: BrowserDefaultPageZoomStore = .shared,
        permissionCenter: BrowserSitePermissionCenter = BrowserSitePermissionCenter(),
        hostedNotificationCenter: (any BrowserHostedWebNotificationCentering)? = nil,
        mediaSessionStore: BrowserMediaSessionStore? = nil, downloadCenter: BrowserDownloadCenter? = nil,
        loadHTTPAuthenticationCredential: @escaping HTTPAuthenticationCredentialLoader = { _, _ in nil },
        saveHTTPAuthenticationCredential: @escaping HTTPAuthenticationCredentialSaver = { _, _ in },
        tabStateArchive: (any BrowserTabStateArchiving)? = nil,
        openModifiedLink: @escaping ModifiedLinkOpener = { _, _, _ in nil },
        openPeek: @escaping (BrowserPeekRequest) -> Void = { _ in },
        handleLinkDrag: @escaping (BrowserPeekInteractionEvent) -> Void = { _ in },
        splitLinkHost: BrowserSplitLinkHost = .unavailable,
        linkDestinationHost: BrowserLinkDestinationHost = .unavailable,
        activateHostedNotificationSource: @escaping (UUID, UUID) -> Void = { _, _ in }
    ) {
        let dialogPresenter = BrowserDialogPresenter()
        let core = browser.core
        self.browser = browser
        self.workspaceKind = workspaceKind
        self.usesEphemeralWebsiteDataStores = usesEphemeralWebsiteDataStores || workspaceKind.isPrivate
        self.pageZoomPreferences = pageZoomPreferences
        let owner =
            runtimeStore
            ?? BrowserPageRuntimeStore(archive: self.usesEphemeralWebsiteDataStores ? nil : tabStateArchive)
        self.runtimeStore = owner
        self.serverTrustOverrides = serverTrustOverrides ?? BrowserServerTrustOverrideStore()
        self.permissionCenter = permissionCenter
        self.hostedNotificationCenter = hostedNotificationCenter
        self.mediaSessionStore = workspaceKind.isPrivate ? nil : mediaSessionStore
        self.dialogPresenter = dialogPresenter
        self.loadHTTPAuthenticationCredential = loadHTTPAuthenticationCredential
        self.saveHTTPAuthenticationCredential = saveHTTPAuthenticationCredential
        contentBlocking = BrowserContentBlockingController(rules: core.engines.webKit?.contentRules)
        self.openModifiedLink = openModifiedLink
        self.openPeek = openPeek
        self.handleLinkDrag = handleLinkDrag
        self.splitLinkHost = splitLinkHost
        self.linkDestinationHost = linkDestinationHost
        self.activateHostedNotificationSource = activateHostedNotificationSource
        self.downloadCenter =
            downloadCenter
            ?? BrowserDownloadCenter(
                core: core,
                approveRiskyDownload: { assessment, sourceURL, spaceName, _ in
                    await dialogPresenter.approveRiskyDownload(
                        assessment: assessment, sourceURL: sourceURL, spaceName: spaceName)
                },
                permissionCenter: permissionCenter)
        pageZoomPreferences.register(self)
        owner.register(self)
        core.engines.observeRecords(self) { [weak self] in self?.restyleVisitedLinks(after: $0) }
        core.followUnloadedPages(self) { [weak self] in self?.host.pageUnloaded($0) }
        core.followStartedDownloads(self) { [weak self] started in
            self?.host.livePages.first { $0.corePage.id == started.pageID }?.showDownloadStarted(started)
        }
        followAdoptedPages()
        followPutAwayPages()
        core.followWindowsBroughtForward(self) { [weak self] brought in
            guard let self, self.browser.isOpen(as: brought.windowID) else { return }
            bringForward()
        }
        core.followAdoptedWindows(self) { [weak self] in self?.popupWindowAdopted($0) }
        core.followClosedTransientPages(self) { [weak self] in self?.transientPageClosed($0) }
        host.showsTab = { [weak browser] spaceID, tabID in browser?.spaceModel(spaceID)?.shownTab(tabID) != nil }
    }

    // MARK: - Actions - Window presentation

    var nativeTabs: BrowserNativeTabStore { runtimeStore.nativeTabs }
    var presentedTabIDsAcrossWindows: Set<UUID> { runtimeStore.presentedTabIDs }
    func bindNativeWindow(_ window: NSWindow?) { presentationWindow = window }

    func setWindowFocused(_ focused: Bool) {
        isWindowFocused = focused
        if focused { runtimeStore.focus(self) }
    }

    func releaseWindowPresentation() {
        presentationWindow = nil
        invalidatePresentation()
        activeTabID = nil
        presentedTabIDs = []
        runtimeStore.unregister(self)
    }

    func isMirroringPage(for tabID: UUID) -> Bool {
        guard presentedTabIDs.contains(tabID), host.residentTabIDs.contains(tabID),
            let runtime = tabRuntimes[tabID]
        else { return false }
        return runtime.presentationWindowID != nil && runtime.presentationWindowID != windowID
    }

    func removeTransferredPresentation(_ tabID: UUID) {
        invalidatePresentation()
        presentedTabIDs.removeAll { $0 == tabID }
        if activeTabID == tabID { activeTabID = nil }
    }

    /// Transfers a tab runtime in the same main-actor turn as the model move (no load, teardown, or archive).
    func transferTabRuntime(
        from source: BrowserPagePool, matching assignment: BrowserTabRuntimeAssignment,
        as tab: BrowserPageTab, in space: SpaceModel
    ) -> Bool {
        guard canTransferTabRuntime(from: source, matching: assignment, in: space) else { return false }
        guard source.runtimeStore !== runtimeStore else { return true }
        if source.nativeTabs.contains(assignment) {
            guard source.nativeTabs.transfer(matching: assignment, to: nativeTabs) else { return false }
            source.runtimeStore.removePresentation(of: tab.id)
            return true
        }
        if let runtime = source.tabRuntimes[tab.id] {
            guard browser.adoptPage(runtime.page.corePage, in: space.id, as: tab.id) else { return false }
            source.host.takeRuntime(for: tab.id)
            runtime.presentationWindowID = nil
            runtimeStore.install(runtime, for: tab.id, from: self)
            for page in runtime.allPages { page.updateNavigationContext(tab: tab) }
        } else if let url = tab.url {
            let restoration = source.host.tabState.beginReading(for: assignment, expecting: url)?.restoration()
            let state = source.host.tabState.consume(restoration, for: assignment, expecting: url)
            host.tabState.prepareCopy(state, url: url, history: restoration?.envelope?.history, for: assignment)
        }
        source.host.discardArchivedTabState(matching: assignment)
        source.runtimeStore.removePresentation(of: tab.id)
        return true
    }

    func canTransferTabRuntime(
        from source: BrowserPagePool, matching assignment: BrowserTabRuntimeAssignment, in space: SpaceModel
    ) -> Bool {
        guard assignment.spaceID == space.id, assignment.profileID == space.profileID else { return false }
        guard source.runtimeStore !== runtimeStore else { return true }
        let tabID = assignment.tabID
        guard tabRuntimes[tabID] == nil, !nativeTabs.tabIDs.contains(tabID) else { return false }
        if source.nativeTabs.tabIDs.contains(tabID) { return source.nativeTabs.contains(assignment) }
        guard let runtime = source.tabRuntimes[tabID] else { return true }
        return runtime.page.spaceID == space.id && runtime.page.profileID == space.profileID
    }

    func closeWindowWorkspace() {
        releaseWindowPresentation()
        reconcile(validTabIDs: [])
        host.releaseAllTransientPages()
    }

    func bindRuntimeRouting(_ runtime: BrowserTabRuntime, tabID: UUID) {
        for page in runtime.allPages {
            page.setPrivateBrowsing(workspaceKind.isPrivate)
            page.host = self
            page.windowRouting?.pool = self
            page.downloadCenter = downloadCenter
            page.splitLinkHost = pageSplitLinkHost
            page.linkDestinationHost = linkDestinationHost
        }
    }

    func makeWindowPool(
        browser: BrowserStore, sharesRuntimes: Bool,
        transientBrowsing: BrowserTransientBrowsingCoordinator, spaceAccess: BrowserSpaceAccessController
    ) -> BrowserPagePool {
        let owner = sharesRuntimes ? runtimeStore : BrowserPageRuntimeStore()
        owner.publishesPageMetadataCentrally = true
        let pool = BrowserPagePool(
            browser: browser, runtimeStore: owner, serverTrustOverrides: serverTrustOverrides,
            workspaceKind: workspaceKind, usesEphemeralWebsiteDataStores: usesEphemeralWebsiteDataStores,
            pageZoomPreferences: pageZoomPreferences, permissionCenter: permissionCenter,
            hostedNotificationCenter: hostedNotificationCenter, mediaSessionStore: mediaSessionStore,
            downloadCenter: downloadCenter,
            loadHTTPAuthenticationCredential: { [weak browser] protectionSpace, spaceID in
                try await browser?.httpAuthenticationCredential(for: protectionSpace, in: spaceID)
            },
            saveHTTPAuthenticationCredential: { [weak browser] request, spaceID in
                try await browser?.saveHTTPAuthenticationCredential(
                    username: request.username, password: request.password, protectionSpace: request.protectionSpace,
                    in: spaceID, replacing: request.replacing)
            },
            openModifiedLink: { [weak browser] url, spaceID, selecting in
                browser?.openModifiedLink(url, in: spaceID, selecting: selecting)
            },
            openPeek: { [weak transientBrowsing] in transientBrowsing?.presentPeek($0) },
            handleLinkDrag: { [weak transientBrowsing] in transientBrowsing?.handleLinkDrag($0) },
            splitLinkHost: browser.splitLinkHost,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: spaceAccess),
            activateHostedNotificationSource: { [weak browser] spaceID, tabID in
                browser?.selectSpace(spaceID)
                browser?.selectTab(tabID)
            })
        browser.tabCopying = pool
        pool.setWindowFocused(false)
        return pool
    }

    var retainedTabIDs: Set<UUID> {
        _ = residencyRevision
        return host.residentTabIDs.members
    }

    func residentPage(matching assignment: BrowserTabRuntimeAssignment) -> BrowserPage? {
        host.residentTabIDs.contains(assignment.tabID) ? host.page(matching: assignment) : nil
    }

    var livePages: [BrowserPage] {
        _ = residencyRevision
        return host.livePages
    }

    var activePage: BrowserPage? {
        guard let activeTabID, host.residentTabIDs.contains(activeTabID) else { return nil }
        return tabRuntimes[activeTabID]?.page
    }

    /// The address the location field opens on: the shown page's, or none where the tab shows no page.
    var shownAddress: String {
        guard let tab = browser.shownTab, tab.surface.showsPage else { return "" }
        let page = browser.shownTabAssignment.flatMap { activePage(matching: $0) }
        return page?.live.displayURL?.absoluteString ?? tab.url ?? ""
    }

    func presentedPage(for tabID: UUID) -> BrowserPage? {
        guard presentedTabIDs.contains(tabID), host.residentTabIDs.contains(tabID),
            let runtime = tabRuntimes[tabID], runtime.presentationWindowID == windowID
        else { return nil }
        return runtime.page
    }

    var peekPage: BrowserPage? { activeTabID.flatMap { host.peekPage(over: $0, where: isPeekOpen) } }
    var commandPage: BrowserPage? { peekPage ?? activePage }

    func hasPendingNavigation(for tabID: UUID) -> Bool {
        pendingNavigations[tabID] != nil
    }

    func hasMatchingOpening(for member: TabStateModel, assignment: BrowserTabRuntimeAssignment) -> Bool {
        let url = member.url.flatMap(URL.init(address:))
        return openings[member.id]?.read.answers(assignment, expecting: url) == true
    }

    func presentCards(
        tab: TabStateModel?, space: SpaceModel?, at time: Date
    ) -> [Card] {
        guard let space else {
            deactivatePagePresentation()
            return []
        }
        guard let tab else {
            leavePagePresentation()
            return []
        }
        let members = presentedMembers(for: tab, in: space)
        let memberIDs = members.map(\.id)
        let key = PresentationKey(
            windowID: windowID, spaceID: space.id, profileID: space.profileID,
            cardIDs: memberIDs, activeTabID: tab.id)
        if isPresentationCurrent(key, members: members, space: space) { return [] }
        let interval = Self.lifecycleSignposter.beginInterval("Select Browser Page")
        defer { Self.lifecycleSignposter.endInterval("Select Browser Page", interval) }
        let pageMembers = members.filter { $0.nativeContent == nil }
        // Every read starts before any page opens, so a split's cards load together.
        var immediateReads: [UUID: BrowserTabStateCoordinator.Read] = [:]
        var awaitedTabIDs: Set<UUID> = []
        for member in pageMembers {
            let assignment = BrowserTabRuntimeAssignment(
                tabID: member.id, spaceID: space.id, profileID: space.profileID)
            guard host.page(matching: assignment) == nil else { continue }
            let url = member.url.flatMap(URL.init(address:))
            if openings[member.id]?.read.answers(assignment, expecting: url) == true {
                awaitedTabIDs.insert(member.id)
                continue
            }
            cancelOpening(of: member.id)
            host.releaseMismatchedPage(of: member.id)
            guard let read = beginReading(for: assignment, expecting: url) else { continue }
            if read.isImmediate {
                immediateReads[member.id] = read
            } else {
                awaitedTabIDs.insert(member.id)
                open(after: read)
            }
        }
        // Ask the departing engine for PiP while its view is still attached.
        requestAutomaticPictureInPicture(forDeparturesBefore: memberIDs)
        for member in members { nativeTabs.load(tab: member, space: space, at: time) }
        var memberPages: [Card] = []
        if pageMembers.count > awaitedTabIDs.count {
            let images = browser.core.state.favicons
            memberPages.reserveCapacity(pageMembers.count)
            for member in pageMembers where !awaitedTabIDs.contains(member.id) {
                let pageTab = BrowserPageTab(member, images: images)
                if let card = card(for: pageTab, space: space, read: immediateReads[member.id]) {
                    memberPages.append(card)
                }
            }
        }
        activate(tab.id, presenting: memberIDs, checksDepartures: false)
        lastPresentationKey = key
        return memberPages
    }

    // MARK: - Actions - Cold cards

    /// A new tab has nothing to read, so its page opens in the same turn.
    private func beginReading(
        for assignment: BrowserTabRuntimeAssignment, expecting url: URL?
    ) -> BrowserTabStateCoordinator.Read? {
        guard !host.tabState.hasNothingKept(for: assignment) else { return nil }
        return host.tabState.beginReading(for: assignment, expecting: url)
    }

    private func open(after read: BrowserTabStateCoordinator.Read) {
        let opening = Opening(read: read)
        openings[read.assignment.tabID] = opening
        opening.task = Task { [weak self] in
            await read.finished()
            self?.finish(opening)
        }
    }

    private func cancelOpening(of tabID: UUID) { openings.removeValue(forKey: tabID)?.cancel() }

    /// Opens the card's page with the history its read found, when the window
    /// still shows the card. A card that changed meanwhile is read again.
    private func finish(_ opening: Opening) {
        let read = opening.read
        let tabID = read.assignment.tabID
        guard openings[tabID] === opening else { return }
        openings.removeValue(forKey: tabID)
        guard let space = browser.shownSpace, space.id == read.assignment.spaceID, let shown = browser.shownTab,
            let tab = presentedMembers(for: shown, in: space).first(where: { $0.id == tabID })
        else { return }
        let assignment = BrowserTabRuntimeAssignment(tabID: tabID, spaceID: space.id, profileID: space.profileID)
        guard tab.nativeContent == nil, host.tabState.isCurrent(read),
            read.answers(assignment, expecting: tab.url.flatMap(URL.init(address:)))
        else {
            invalidatePresentation()
            select()
            if openings[tabID] == nil, let page = host.page(matching: assignment) {
                _ = consumePendingNavigation(for: tabID, spaceID: space.id, profileID: space.profileID, on: page)
            }
            return
        }
        let pageTab = BrowserPageTab(tab, images: browser.core.state.favicons)
        guard let card = card(for: pageTab, space: space, read: read) else { return }
        // Another window may have opened the page first; the focused one shows it.
        runtimeStore.updatePresentation(of: self)
        if activeTabID == tabID { card.page.awaitInputSincePresented() }
        loadInitialURL(for: card)
        _ = consumePendingNavigation(for: tabID, spaceID: space.id, profileID: space.profileID, on: card.page)
    }

    /// Navigates the focused card, once its page opens when it is still cold.
    private func navigateActivePage(_ navigation: @escaping (BrowserPage) -> Bool) -> Bool {
        if let activePage { return navigation(activePage) }
        guard let activeTabID, let opening = openings[activeTabID] else { return false }
        let assignment = opening.read.assignment
        pendingNavigations[activeTabID] = PendingNavigation(
            spaceID: assignment.spaceID, profileID: assignment.profileID, run: navigation)
        return true
    }

    private func consumePendingNavigation(
        for tabID: UUID, spaceID: UUID, profileID: UUID, on page: BrowserPage
    ) -> Bool {
        guard let pending = pendingNavigations.removeValue(forKey: tabID),
            pending.spaceID == spaceID, pending.profileID == profileID
        else { return false }
        return pending.run(page)
    }

    /// Counts a page still waiting for its history, so entering its Space goes
    /// on to show it rather than a Start Page.
    func containsResidentPage(matching assignment: BrowserTabRuntimeAssignment) -> Bool {
        openings[assignment.tabID]?.read.assignment == assignment
            || host.residentTabIDs.contains(assignment.tabID) && host.page(matching: assignment) != nil
    }

    // MARK: - Actions - Opening pages

    func startInitialNavigations(_ cards: [Card]) {
        for card in cards {
            loadInitialURL(for: card)
            _ = consumePendingNavigation(
                for: card.tab.id, spaceID: card.page.spaceID, profileID: card.page.profileID, on: card.page)
        }
    }

    private var pageSplitLinkHost: BrowserSplitLinkHost {
        BrowserSplitLinkHost(
            canOpenLink: splitLinkHost.canOpenLink,
            openLink: { [weak self] url, tabID, assignment in
                self?.openLinkInSplit(url, joining: tabID, matching: assignment)
            })
    }

    private func openLinkInSplit(
        _ url: URL, joining tabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment
    ) -> UUID? {
        let opener = tabRuntimes[tabID]?.page.corePage.id
        guard let openedID = splitLinkHost.openLink(url, tabID, assignment) else { return nil }
        if let space = browser.spaceModel(matching: assignment), let tab = space.shownTab(openedID) {
            let pageTab = BrowserPageTab(tab, images: browser.core.state.favicons)
            if let card = card(for: pageTab, space: space, opener: opener) { loadInitialURL(for: card) }
        }
        return openedID
    }

    func residentPage(ofTab tabID: UUID) -> BrowserPage? { tabRuntimes[tabID]?.page }

    func agentPage(for tab: TabStateModel, in space: SpaceModel) -> BrowserPage? {
        let pageTab = BrowserPageTab(tab, images: browser.core.state.favicons)
        guard let card = card(for: pageTab, space: space) else { return nil }
        loadInitialURL(for: card)
        reconcileCredentialAccess()
        return card.page
    }

    private func openModifiedLink(_ request: URLRequest, in spaceID: UUID, selecting: Bool, opener: UUID) {
        guard let url = request.url, let registration = openModifiedLink(url, spaceID, selecting),
            let card = card(
                for: BrowserPageTab(registration.tab, images: browser.core.state.favicons), space: registration.space,
                opener: opener)
        else { return }
        card.page.load(request)
        if selecting { select() }
        reconcileCredentialAccess()
    }

    func presentedMembers(for tab: TabStateModel, in space: SpaceModel) -> [TabStateModel] {
        let members = browser.cards(in: space)
        return members.contains { $0.id == tab.id } ? members : [tab]
    }

    var showsOnlyNativeContent: Bool {
        guard let space = browser.shownSpace, let tab = browser.shownTab else { return true }
        return presentedMembers(for: tab, in: space).allSatisfy { !$0.surface.showsPage }
    }

    func leavePagePresentation() {
        invalidatePresentation()
        activate(nil, presenting: [])
    }

    /// Clears all presented cards at once (so locking a split never leaves half of it on screen).
    func deactivatePagePresentation() {
        invalidatePresentation()
        for runtime in tabRuntimes.values where runtime.presentationWindowID == windowID {
            runtime.page.pictureInPicture?.invalidate()
        }
        guard activeTabID != nil || !presentedTabIDs.isEmpty else { return }
        for tabID in presentedTabIDs where tabRuntimes[tabID]?.presentationWindowID == windowID {
            tabRuntimes[tabID]?.page.focusRestoration.invalidate()
        }
        activeTabID = nil
        presentedTabIDs = []
    }

    func reconcile(validTabIDs: Set<UUID>) {
        host.reconcile(validTabIDs: validTabIDs)
        pendingNavigations = pendingNavigations.filter { validTabIDs.contains($0.key) }
        if let activeTabID, !validTabIDs.contains(activeTabID) {
            invalidatePresentation()
            self.activeTabID = nil
        }
        let filtered = presentedTabIDs.filter(validTabIDs.contains)
        if filtered.count != presentedTabIDs.count {
            invalidatePresentation()
            presentedTabIDs = filtered
        }
    }

    func archiveResidentTabStates() {
        host.archiveResidentTabStates { [windowID, publishesPageMetadataCentrally] runtime in
            runtime.routingWindowID == windowID || !publishesPageMetadataCentrally
        }
    }

    func closePrivateBrowsingSession(_ spaces: [BrowserSpaceRuntimeAssignment]) {
        guard workspaceKind.isPrivate else { return }
        releasePrivateBrowsingData(in: spaces)
    }

    @discardableResult
    func navigate(to input: String) -> Bool { navigateActivePage { $0.corePage.navigate(to: input) } }

    @discardableResult
    func load(_ url: URL) -> Bool { navigateActivePage { $0.corePage.load(url) } }

    func visitedLinkStylingTabIDs(in space: SpaceModel) -> [UUID] {
        _ = residencyRevision
        var seen: Set<UUID> = []
        var tabIDs: [UUID] = []
        func appendIfServed(_ tabID: UUID) {
            guard seen.insert(tabID).inserted, let page = tabRuntimes[tabID]?.page,
                host.serves(page, tabID: tabID, spaceID: space.id, profileID: space.profileID)
            else { return }
            tabIDs.append(tabID)
        }
        for tabID in presentedTabIDs { appendIfServed(tabID) }
        if let activeTabID { appendIfServed(activeTabID) }
        return tabIDs
    }

    func styleVisitedLinks(in space: SpaceModel) async {
        let history = space.groupHistory
        for tabID in visitedLinkStylingTabIDs(in: space) {
            await tabRuntimes[tabID]?.page.styleVisitedLinks(history: history)
        }
    }

    private func restyleVisitedLinks(after records: Engines.PageRecords) {
        let workspace = browser.window.workspaceID
        for spaceID in Set(records.navigations.filter { $0.workspaceID == workspace }.map(\.spaceID)) {
            guard let space = browser.spaceModel(spaceID) else { continue }
            Task { @MainActor [weak self] in await self?.styleVisitedLinks(in: space) }
        }
    }

    func makeTransientPageLease(
        url: URL, in space: SpaceModel, presentation: TransientPresentation = .quickWindow,
        engineNavigation: BrowserEngineNavigation? = nil, opener: UUID? = nil,
        onUserActivity: @escaping () -> Void = {}, onDownloadOnlyNavigation: (() -> Void)? = nil
    ) -> BrowserTransientPageLease? {
        host.makeTransientPageLease(
            url: url, in: space, presentation: presentation, engineNavigation: engineNavigation,
            contentBlockingPolicy: browser.core.state.contentBlockingPolicy,
            balancedContentRuleLists: contentBlocking.balancedRuleLists ?? [], onUserActivity: onUserActivity,
            onDownloadOnlyNavigation: onDownloadOnlyNavigation
        ) { [weak self] in self?.makePage(space: space, presentation: presentation, opener: opener) }
    }

    @discardableResult
    func adoptTransientPage(_ lease: BrowserTransientPageLease, as tabID: UUID, in space: SpaceModel) -> Bool {
        guard
            let page = host.adoptTransientPage(
                lease, as: tabID, in: space, through: browser,
                prepare: { [windowID] page in
                    page.pageEngine.registration.supports(.workspaceTransfer) && page.enginePage.move(to: windowID)
                })
        else { return false }
        retainResidentPage(page, for: tabID)
        activate(tabID)
        if let tab = space.shownTab(tabID) {
            page.updateNavigationContext(tab: BrowserPageTab(tab, images: browser.core.state.favicons))
        }
        return true
    }

    func releaseEngineClosedPage(_ page: BrowserPage) {
        guard let tabID = host.tabID(for: page) else { return }
        host.unloadPage(for: tabID, preservingTabState: false)
    }

    // MARK: - Actions - Peek

    func closePeek() -> Bool {
        guard let request = activeTabID.flatMap({ host.peekRequest(over: $0, where: isPeekOpen) }) else { return false }
        if let peekPage { returnFocus(fromPeek: peekPage) }
        dismissPeek(request)
        return true
    }

    func returnFocus(fromPeek peek: BrowserPage) {
        guard let page = activePage, page !== peek,
            let responder = peek.nativeView.window?.firstResponder as? NSView,
            responder.isDescendant(of: peek.nativeView)
        else { return }
        page.focusRestoration.requestPageFocus(displacing: peek.nativeView)
    }

    // MARK: - Actions - Popup windows

    private func transientPageClosed(_ closed: TransientPageClosed) {
        guard closed.workspaceID == browser.window.workspaceID, let parked = host.takePopupWindowPage(closed.pageID)
        else { return }
        parked.release(keepingState: false)
    }

    private func popupWindowAdopted(_ adopted: OfferedWindowAdopted) {
        guard adopted.workspaceID == browser.window.workspaceID, routesPopupWindow(of: adopted),
            let opened = browser.core.engines.host(adopted.pageID)
        else { return }
        guard let space = browser.spaceModel(adopted.spaceID), let present = popupWindowPresenter,
            let url = URL(address: adopted.url),
            let page = makePage(space: space, presentation: .quickWindow, opened: opened)
        else {
            DiagnosticLog.popups.notice("No Quick Window can show popup page \(adopted.pageID) over window \(windowID)")
            opened.page.release(keepingState: false)
            return
        }
        page.markOpenedAsPopup()
        guard host.keepPopupWindowPage(page) else {
            page.release(keepingState: false)
            return
        }
        present(
            BrowserQuickWindowRequest(
                url: url, spaceAssignment: BrowserSpaceRuntimeAssignment(space: space), targetWindowID: windowID,
                openedPageID: adopted.pageID, geometry: (opened.built as? WebKitEnginePage)?.popupWindowGeometry))
        Task { @MainActor [weak host] in
            try? await Task.sleep(for: Self.popupWindowWait)
            guard let page = host?.takePopupWindowPage(adopted.pageID) else { return }
            DiagnosticLog.popups.notice("No Quick Window took popup page \(adopted.pageID); it goes")
            page.release(keepingState: false)
        }
    }

    func takePopupWindowPageLease(pageID: UUID, url: URL) -> BrowserTransientPageLease? {
        guard let page = host.takePopupWindowPage(pageID) else { return nil }
        let lease = BrowserTransientPageLease(
            page: page, url: url, contentBlockingPolicy: browser.core.state.contentBlockingPolicy,
            balancedContentRuleLists: contentBlocking.balancedRuleLists ?? [], rebuild: { nil },
            userActivity: {}, onDownloadOnlyNavigation: nil, loadsURL: false)
        lease.setActive(true)
        host.keep(lease)
        return lease
    }

    private func routesPopupWindow(of adopted: OfferedWindowAdopted) -> Bool {
        guard let source = host.livePages.first(where: { $0.corePage.id == adopted.sourcePageID }),
            let router = source.host
        else { return browser.isOpen(as: adopted.windowID) }
        return router === self
    }

    private func bringForward() {
        guard let window = presentationWindow else { return }
        setWindowFocused(true)
        select()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func activateNotificationSourcePage(_ page: BrowserPage) {
        guard let tabID = host.tabID(for: page) else { return }
        activateHostedNotificationSource(page.spaceID, tabID)
    }

    func prepareRelock(of space: SpaceModel) {
        invalidatePresentation()
        pendingNavigations = pendingNavigations.filter { $0.value.spaceID != space.id }
        if openings.values.contains(where: { $0.read.assignment.spaceID == space.id }) {
            deactivatePagePresentation()
        }
        for page in host.livePages where page.spaceID == space.id {
            page.focusRestoration.invalidate()
            page.pictureInPicture?.invalidate()
        }
    }

    func reload(_ mode: BrowserPageReloadMode) {
        guard canReloadShownPage() else { return }
        activePage?.performReload(mode)
    }

    func reloadOrStop() { reload(.standard) }

    func hostAdoptedPage(_ opened: Engines.OpenedPage, as tab: BrowserPageTab, in space: SpaceModel, shows: Bool) {
        guard let page = makePage(space: space, tabID: tab.id, opened: opened) else { return }
        page.markOpenedAsPopup()
        page.updateNavigationContext(tab: tab)
        retainResidentPage(page, for: tab.id)
        if shows { activate(tab.id) }
    }

    private func card(
        for tab: BrowserPageTab, space: SpaceModel, opener: UUID? = nil, read: BrowserTabStateCoordinator.Read? = nil
    ) -> Card? {
        if let existingPage = tabRuntimes[tab.id]?.page {
            if host.serves(existingPage, tabID: tab.id, spaceID: space.id, profileID: space.profileID) {
                existingPage.setCredentialAccessEnabled(space.settings.credentialPreferences.isEnabled)
                existingPage.updateNavigationContext(tab: tab)
                return Card(tab: tab, page: existingPage, restoration: nil)
            }
            host.releaseMismatchedPage(of: tab.id)
        }
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        let restoration =
            opener == nil
            ? host.tabState.restoreHistory(
                read ?? beginReading(for: assignment, expecting: tab.url),
                for: assignment, expecting: tab.url, in: browser) : nil
        guard let page = makePage(space: space, tabID: tab.id, opener: opener) else { return nil }
        page.updateNavigationContext(tab: tab)
        retainResidentPage(page, for: tab.id)
        return Card(tab: tab, page: page, restoration: restoration)
    }

    private func makePage(
        space: SpaceModel, tabID: UUID? = nil, presentation: TransientPresentation? = nil,
        opener: UUID? = nil, opened alreadyOpened: Engines.OpenedPage? = nil
    ) -> BrowserPage? {
        let interval = Self.lifecycleSignposter.beginInterval("Create Browser Page")
        defer { Self.lifecycleSignposter.endInterval("Create Browser Page", interval) }
        guard
            let opened = alreadyOpened
                ?? browser.openPage(in: space.id, for: tabID, presenting: presentation, opener: opener)
        else { return nil }
        let routing = BrowserPageWindowRouting(pool: self)
        let page = BrowserPage(
            corePage: opened.page, engine: opened.built.makeDesktopAdapter(),
            dialogPresenter: dialogPresenter, downloadCenter: downloadCenter,
            permissionCenter: permissionCenter, hostedNotificationCenter: hostedNotificationCenter,
            serverTrustOverrides: serverTrustOverrides, mediaSessionStore: tabID == nil ? nil : mediaSessionStore,
            spaceID: space.id, profileID: space.profileID, spaceName: space.settings.name,
            allowsCredentialAccess: !workspaceKind.isPrivate,
            isCredentialAccessEnabled: space.settings.credentialPreferences.isEnabled,
            defaultPageZoom: pageZoomPreferences.defaultZoom,
            loadHTTPAuthenticationCredential: { [weak routing] in
                try await routing?.pool?.loadHTTPAuthenticationCredential($0, space.id)
            },
            saveHTTPAuthenticationCredential: { [weak routing] in
                try await routing?.pool?.saveHTTPAuthenticationCredential($0, space.id)
            },
            openModifiedLink: { [weak routing, pageID = opened.page.id] in
                routing?.pool?.openModifiedLink($0, in: $1, selecting: $2, opener: pageID)
            },
            openPeek: { [weak routing] in routing?.pool?.openPeek($0) },
            handleLinkDrag: { [weak routing] in routing?.pool?.handleLinkDrag($0) },
            splitLinkHost: pageSplitLinkHost, linkDestinationHost: linkDestinationHost)
        page.setPrivateBrowsing(workspaceKind.isPrivate)
        page.host = self
        page.windowRouting = routing
        return page
    }

    private func retainResidentPage(_ page: BrowserPage, for tabID: UUID) {
        if tabRuntimes[tabID] != nil {
            host.retain(page, for: tabID)
        } else {
            runtimeStore.install(BrowserTabRuntime(page: page), for: tabID, from: self)
        }
    }

    private func loadInitialURL(for card: Card) {
        let (tab, page) = (card.tab, card.page)
        guard !page.isAwaitingPopupNavigation, page.pageEngine.currentURL == nil,
            page.navigationReporter?.pendingURL == nil, page.live.pendingURL == nil, let url = tab.url
        else { return }
        let interval = Self.lifecycleSignposter.beginInterval("Start Initial Navigation")
        defer { Self.lifecycleSignposter.endInterval("Start Initial Navigation", interval) }
        if let state = host.tabState.consume(
            card.restoration,
            for: BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: page.spaceID, profileID: page.profileID),
            expecting: url, in: browser
        ), page.restoreInteractionState(state, expecting: url) {
            return
        }
        page.corePage.load(url)
    }

    private func canReloadShownPage() -> Bool {
        guard let tab = browser.shownTab, let space = browser.shownSpace else { return false }
        let residentPage = tabRuntimes[tab.id]?.page
        let canReload =
            residentPage.map { host.serves($0, tabID: tab.id, spaceID: space.id, profileID: space.profileID) } == true
            && residentPage?.live.documentURL != nil
        select()
        return canReload
    }

    private func activate(_ tabID: UUID) {
        activate(tabID, presenting: presentedTabIDs.contains(tabID) ? presentedTabIDs : presentedTabIDs + [tabID])
    }

    private func activate(_ tabID: UUID?, presenting presentedTabIDs: [UUID], checksDepartures: Bool = true) {
        guard tabID != activeTabID || presentedTabIDs != self.presentedTabIDs else { return }
        DiagnosticLog.pages.notice(
            "Window \(windowID) presents \(presentedTabIDs.map(\.uuidString)), focusing \(tabID?.uuidString ?? "none")")
        let destination = tabID.flatMap { tabRuntimes[$0]?.page }
        destination?.awaitInputSincePresented()
        prepareFocusTransition(to: destination, destinationTabID: tabID)
        if checksDepartures { requestAutomaticPictureInPicture(forDeparturesBefore: presentedTabIDs) }
        for arrivingTabID in presentedTabIDs where !self.presentedTabIDs.contains(arrivingTabID) {
            if let page = tabRuntimes[arrivingTabID]?.page {
                if let controller = page.pictureInPicture {
                    BrowserAutomaticPictureInPictureCoordinator.shared.sourceDidAppear(controller)
                }
                reconcileLatePictureInPictureEntry(page, tabID: arrivingTabID)
            }
        }
        activeTabID = tabID
        self.presentedTabIDs = presentedTabIDs
    }

    private func requestAutomaticPictureInPicture(forDeparturesBefore arriving: [UUID]) {
        guard !presentedTabIDs.isEmpty else { return }
        let arrivingSet = Set(arriving)
        var requested: Set<UUID> = []
        func request(_ tabID: UUID) {
            guard !arrivingSet.contains(tabID), requested.insert(tabID).inserted,
                let page = tabRuntimes[tabID]?.page, let pictureInPicture = page.pictureInPicture
            else { return }
            if page.isContentFullscreen, let shown = browser.shownSpace,
                !host.serves(page, tabID: tabID, spaceID: shown.id, profileID: shown.profileID)
            {
                return
            }
            DiagnosticLog.pages.notice(
                "Tab \(tabID) leaves window \(windowID); its video may float in Picture in Picture")
            pictureInPicture.requestAutomaticEntry(for: .tabSwitch) { [weak self, weak page] in
                guard let self, let page, !runtimeStore.isPresented(tabID, outside: windowID) else { return false }
                return allowsAutomaticPictureInPicture(page, tabID: tabID)
            }
        }
        if let activeTabID, presentedTabIDs.contains(activeTabID) { request(activeTabID) }
        for tabID in presentedTabIDs { request(tabID) }
    }

    func requestAutomaticPictureInPicture(
        for trigger: BrowserAutomaticPictureInPictureCoordinator.Trigger,
        access: BrowserSpaceAccessController
    ) {
        guard let focused = activeTabID else { return }
        for tabID in [focused] + presentedTabIDs.filter({ $0 != focused }) {
            guard let page = presentedPage(for: tabID) else { continue }
            page.pictureInPicture?.requestAutomaticEntry(for: trigger) { [weak self, weak page, weak access] in
                guard let self, let page, let access,
                    activeTabID == focused, browser.shownTab?.id == focused, presentedPage(for: tabID) === page,
                    let shown = browser.shownSpace, !access.isLocked(shown),
                    let source = browser.spaceModel(page.spaceID), !access.isLocked(source),
                    host.serves(page, tabID: tabID, spaceID: shown.id, profileID: shown.profileID)
                else { return false }
                return allowsAutomaticPictureInPicture(page, tabID: tabID)
            }
        }
    }

    func returnPictureInPictureToVisibleSources() {
        for tabID in presentedTabIDs {
            guard let page = presentedPage(for: tabID), let controller = page.pictureInPicture else { continue }
            // Restore automatic entry even if the player has already closed.
            BrowserAutomaticPictureInPictureCoordinator.shared.sourceDidAppear(controller)
            guard controller.protectsPageResidency else { continue }
            reconcileLatePictureInPictureEntry(page, tabID: tabID)
            page.corePage.returnPictureInPictureToSource()
        }
    }

    private func reconcileLatePictureInPictureEntry(_ page: BrowserPage, tabID: UUID) {
        guard BrowserAppPreferenceStore.shared.redocksVideoOnFocus else { return }
        page.pictureInPicture?.returnToTab { [weak self, weak page] in
            guard let self, let page, BrowserAppPreferenceStore.shared.redocksVideoOnFocus,
                presentedPage(for: tabID) === page, NSApp.isActive, presentationWindow?.isKeyWindow == true,
                presentationWindow?.isOnActiveSpace == true
            else { return }
            page.corePage.returnPictureInPictureToSource()
        }
    }

    private func allowsAutomaticPictureInPicture(_ page: BrowserPage, tabID: UUID) -> Bool {
        guard isWindowOpen, host.residentTabIDs.contains(tabID), tabRuntimes[tabID]?.page === page,
            !browser.family.activeSpaceDeletions.contains(page.spaceID)
        else { return false }
        guard let origin = page.live.displayURL.flatMap(SiteOrigin.init(url:)) else { return true }
        return page.permissionCenter.decision(for: .automaticPictureInPicture, origin: origin, in: page.spaceID)
            .verdict != .deny
    }

    private func prepareFocusTransition(to destination: BrowserPage?, destinationTabID: UUID?) {
        let source = activePage
        guard source !== destination else { return }
        if let destinationTabID, destination != nil, !isWindowFocused,
            let owner = tabRuntimes[destinationTabID]?.presentationWindowID, owner != windowID
        {
            return
        }
        guard activeTabID.flatMap({ tabRuntimes[$0]?.presentationWindowID }) == windowID || source == nil else {
            return
        }
        guard let source, let destination else {
            // A cold card has no page yet, but focus still leaves and returns as it would with one.
            if destinationTabID.flatMap({ openings[$0] }) != nil {
                source?.focusRestoration.captureBeforeDeparture()
            } else {
                source?.focusRestoration.invalidate()
            }
            guard let destination else { return }
            if activeTabID.flatMap({ openings[$0] }) == nil {
                destination.focusRestoration.invalidate()
            } else if !destination.focusRestoration.adoptCurrentFocus() {
                destination.focusRestoration.requestRestoration()
            }
            return
        }
        guard !destination.focusRestoration.adoptCurrentFocus() else { return }
        source.focusRestoration.captureBeforeDeparture()
        destination.focusRestoration.requestRestoration(displacing: source.nativeView)
    }
}
