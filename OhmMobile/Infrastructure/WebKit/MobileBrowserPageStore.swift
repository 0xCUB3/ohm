import Observation
import UIKit
import WebKit

@Observable
@MainActor
final class MobileBrowserPageStore: BrowserPageOwner, BrowserDefaultPageZoomObserving {
    // MARK: - Types

    /// A presented tab whose page waits for its archived state off the main
    /// thread. Only the opening still held for a tab may open that tab's page.
    @MainActor
    private final class Opening {
        let read: BrowserTabStateCoordinator.Read
        let openerTab: UUID?
        var task: Task<Void, Never>?

        init(read: BrowserTabStateCoordinator.Read, openerTab: UUID?) {
            self.read = read
            self.openerTab = openerTab
        }

        func cancel() {
            task?.cancel()
            read.cancel()
        }
    }

    /// An accepted navigation queued for a cold tab while its archive is read.
    private struct PendingNavigation {
        let spaceID: UUID
        let profileID: UUID
        let run: (MobileBrowserPage) -> Bool
    }

    /// Snapshot of what `select()` last presented so duplicate calls become O(1) no-ops.
    private struct PresentedSelection: Equatable {
        let spaceID: UUID?
        let profileID: UUID?
        let cardTabIDs: [UUID]
        let activeTabID: UUID?
        let isLocked: Bool
        let isNativeContent: Bool
        let residencyRevision: Int
    }

    // MARK: - Variables

    private(set) var activePage: MobileBrowserPage? {
        willSet { if activePage !== newValue { activePage?.translation.suspend() } }
    }
    /// Presented cards in column order; observed so iPad columns re-render on membership changes.
    private(set) var presentedTabIDs: [UUID] = [] {
        didSet {
            for tabID in openings.keys where !presentedTabIDs.contains(tabID) { cancelOpening(of: tabID) }
        }
    }
    @ObservationIgnored private var activeTabID: UUID?
    @ObservationIgnored private var lastSelection: PresentedSelection?
    @ObservationIgnored private var openings: [UUID: Opening] = [:]
    @ObservationIgnored private var pendingNavigations: [UUID: PendingNavigation] = [:]
    let host: BrowserPageHost
    var nativeTabs: BrowserNativeTabStore { host.nativeTabs }
    var presentedTabIDsAcrossWindows: Set<UUID> { Set(presentedTabIDs) }
    var residencyRevision: Int { host.revision }
    let notices = BrowserNotices()
    @ObservationIgnored var openPasswords: (() -> Void)?
    let downloadCenter: BrowserDownloadCenter
    let downloadRiskConfirmation: MobileDownloadRiskConfirmationCoordinator
    @ObservationIgnored private let downloadPrompts: BrowserDownloadPrompts
    let permissionCenter: BrowserSitePermissionCenter
    @ObservationIgnored let serverTrustOverrides = BrowserServerTrustOverrideStore()
    @ObservationIgnored let mediaSessionStore: BrowserMediaSessionStore?
    @ObservationIgnored let linkDestinationHost: BrowserLinkDestinationHost
    @ObservationIgnored let transientBrowsing: BrowserTransientBrowsingCoordinator?
    @ObservationIgnored private let workspaceKind: WorkspaceKind
    @ObservationIgnored let usesEphemeralWebsiteDataStores: Bool
    @ObservationIgnored private let pageZoomPreferences: BrowserDefaultPageZoomStore
    @ObservationIgnored let contentBlocking: BrowserContentBlockingController
    @ObservationIgnored let browser: BrowserStore
    @ObservationIgnored weak var boundWindow: UIWindow?

    var windowID: UUID { browser.windowID }
    var presentationWindow: UIWindow? { boundWindow ?? activePage?.webView.window }

    func residentPage(ofTab tabID: UUID) -> MobileBrowserPage? { host.page(for: tabID) }

    // MARK: - Initializers

    init(
        browser: BrowserStore, workspaceKind: WorkspaceKind = .persistent,
        usesEphemeralWebsiteDataStores: Bool = BrowserLaunchEnvironment.current.requiresIsolation,
        pageZoomPreferences: BrowserDefaultPageZoomStore = .shared,
        permissionCenter: BrowserSitePermissionCenter = BrowserSitePermissionCenter(),
        mediaSessionStore: BrowserMediaSessionStore? = nil, downloads: MobileBrowserDownloads? = nil,
        tabStateArchive: (any BrowserTabStateArchiving)? = nil,
        linkDestinationHost: BrowserLinkDestinationHost = .unavailable,
        transientBrowsing: BrowserTransientBrowsingCoordinator? = nil
    ) {
        self.browser = browser
        self.workspaceKind = workspaceKind
        self.usesEphemeralWebsiteDataStores = usesEphemeralWebsiteDataStores || workspaceKind.isPrivate
        self.pageZoomPreferences = pageZoomPreferences
        host = BrowserPageHost(archive: self.usesEphemeralWebsiteDataStores ? nil : tabStateArchive)
        host.showsTab = { [weak browser] spaceID, tabID in browser?.spaceModel(spaceID)?.shownTab(tabID) != nil }
        self.mediaSessionStore = workspaceKind.isPrivate ? nil : mediaSessionStore
        self.permissionCenter = permissionCenter
        self.linkDestinationHost = linkDestinationHost
        self.transientBrowsing = transientBrowsing
        let downloads =
            downloads
            ?? MobileBrowserDownloads(
                core: browser.core, workspaceKind: workspaceKind, permissionCenter: permissionCenter)
        downloadRiskConfirmation = downloads.riskConfirmation
        downloadCenter = downloads.center
        downloadPrompts = downloads.prompts
        contentBlocking = BrowserContentBlockingController(rules: browser.core.engines.webKit?.contentRules)
        pageZoomPreferences.register(self)
        host.dropPresentation = { [weak self] in self?.dropPresentation(of: $0) }
        browser.core.engines.observeRecords(self) { [weak self] in self?.restyleVisitedLinks(after: $0) }
        browser.core.followUnloadedPages(self) { [weak self] in self?.host.pageUnloaded($0) }
        followAdoptedPages()
        followPutAwayPages()
    }

    // MARK: - Actions - Selection and presentation

    var residentPageCount: Int { host.runtimes.count }

    func select(at time: Date = .now) { select(openedFrom: nil, at: time) }

    /// Opens `url` in a new tab, which goes back to the Ask tab (or active page beside the side panel) past its first page.
    func openFromAsk(_ url: URL) -> Bool {
        let opener = browser.shownCards.first { $0.nativeView == .ask }?.id ?? browser.shownTab?.id
        guard browser.openNewTab(url: url) != nil else { return false }
        select(openedFrom: opener, at: .now)
        return true
    }

    private func select(openedFrom openerTab: UUID?, at time: Date) {
        let selection = currentSelection()
        if openerTab == nil, lastSelection == selection { return }
        if !prepareSelectedPage(at: time, openerTab: openerTab) { deactivatePagePresentation() }
        reconcileCredentialAccess()
        lastSelection = currentSelection()
    }

    private func currentSelection() -> PresentedSelection {
        guard let space = browser.shownSpace else {
            return PresentedSelection(
                spaceID: nil, profileID: nil, cardTabIDs: [], activeTabID: nil, isLocked: false, isNativeContent: false,
                residencyRevision: host.revision)
        }
        let locked = isLocked(space)
        guard !locked else {
            return PresentedSelection(
                spaceID: space.id, profileID: space.profileID, cardTabIDs: [], activeTabID: nil, isLocked: true,
                isNativeContent: false, residencyRevision: host.revision)
        }
        let tab = browser.shownTab
        return PresentedSelection(
            spaceID: space.id,
            profileID: space.profileID,
            cardTabIDs: tab.map { presentedMemberIDs(for: $0, in: space) } ?? [],
            activeTabID: tab?.id,
            isLocked: false,
            isNativeContent: tab?.nativeContent != nil,
            residencyRevision: host.revision
        )
    }

    @discardableResult
    func selectAndNavigate(to input: String, at time: Date = .now) -> Bool {
        defer {
            reconcileCredentialAccess()
            lastSelection = currentSelection()
        }
        guard let space = browser.shownSpace, !isLocked(space), let tab = browser.shownTab else {
            deactivatePagePresentation()
            return false
        }
        let presented = presentedMemberIDs(for: tab, in: space)
        if tab.nativeContent != nil {
            nativeTabs.load(tab: tab, space: space, at: time)
            deactivatePagePresentation()
            presentedTabIDs = presented
            return false
        }
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        if let existing = host.page(matching: assignment) {
            existing.setCredentialAccessEnabled(space.settings.credentialPreferences.isEnabled)
            existing.updateNavigationContext(tab: BrowserPageTab(tab, images: browser.core.state.favicons))
            activate(existing, presenting: presented)
            return existing.corePage.navigate(to: input)
        }
        let url = tab.url.flatMap(URL.init(address:))
        if openings[tab.id]?.read.answers(assignment, expecting: url) == true {
            queuePendingNavigation(for: tab.id, space: space) { $0.corePage.navigate(to: input) }
            holdColdSelection(tabID: tab.id, presenting: presented)
            return true
        }
        cancelOpening(of: tab.id)
        host.releaseMismatchedPage(of: tab.id)
        let read = host.tabState.beginReading(for: assignment, expecting: url)
        if let read, !read.isImmediate {
            queuePendingNavigation(for: tab.id, space: space) { $0.corePage.navigate(to: input) }
            holdColdSelection(tabID: tab.id, presenting: presented)
            open(after: read, openerTab: nil)
            return true
        }
        let pageTab = BrowserPageTab(tab, images: browser.core.state.favicons)
        guard let page = makeResidentPage(for: pageTab, in: space, loadsInitialURL: false, read: read) else {
            deactivatePagePresentation()
            return false
        }
        host.retain(page, for: tab.id)
        activate(page, presenting: presented)
        return page.corePage.navigate(to: input)
    }

    func loadOpenedLink(
        _ registration: BrowserModifiedLinkRegistration, request: URLRequest, selecting: Bool, opener: UUID
    ) {
        guard registration.tab.nativeContent == nil,
            let page = makeResidentPage(
                for: BrowserPageTab(registration.tab, images: browser.core.state.favicons), in: registration.space,
                loadsInitialURL: false, opener: opener)
        else { return }
        host.retain(page, for: registration.tab.id)
        page.load(request)
        if selecting { select() }
    }

    private func prepareSelectedPage(at time: Date, loadsInitialURL: Bool = true, openerTab: UUID? = nil) -> Bool {
        guard let space = browser.shownSpace, !isLocked(space), let tab = browser.shownTab else { return false }
        let presented = presentedMemberIDs(for: tab, in: space)
        if tab.nativeContent != nil {
            nativeTabs.load(tab: tab, space: space, at: time)
            activeTabID = tab.id
            if activePage != nil { activePage = nil }
            if presentedTabIDs != presented { presentedTabIDs = presented }
            return true
        }
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        if let existing = host.page(matching: assignment) {
            existing.setCredentialAccessEnabled(space.settings.credentialPreferences.isEnabled)
            existing.updateNavigationContext(tab: BrowserPageTab(tab, images: browser.core.state.favicons))
            activate(existing, presenting: presented)
            return true
        }
        let url = tab.url.flatMap(URL.init(address:))
        if openings[tab.id]?.read.answers(assignment, expecting: url) == true {
            holdColdSelection(tabID: tab.id, presenting: presented)
            return true
        }
        cancelOpening(of: tab.id)
        host.releaseMismatchedPage(of: tab.id)
        let read = host.tabState.beginReading(for: assignment, expecting: url)
        if let read, !read.isImmediate {
            holdColdSelection(tabID: tab.id, presenting: presented)
            open(after: read, openerTab: openerTab)
            return true
        }
        let pageTab = BrowserPageTab(tab, images: browser.core.state.favicons)
        guard
            let page = makeResidentPage(
                for: pageTab, in: space, loadsInitialURL: loadsInitialURL, openerTab: openerTab, read: read)
        else { return false }
        host.retain(page, for: tab.id)
        activate(page, presenting: presented)
        return true
    }

    private func presentedMemberIDs(for tab: TabStateModel, in space: SpaceModel) -> [UUID] {
        let members = browser.cards(in: space).map(\.id)
        return members.contains(tab.id) ? members : [tab.id]
    }

    @discardableResult
    func prepareResidentPage(for tabID: UUID, at time: Date = .now) -> MobileBrowserPage? {
        guard let space = browser.shownSpace, !isLocked(space), let tab = space.shownTab(tabID) else { return nil }
        if tab.nativeContent != nil {
            nativeTabs.load(tab: tab, space: space, at: time)
            return nil
        }
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        if let existing = host.page(matching: assignment) {
            existing.setCredentialAccessEnabled(space.settings.credentialPreferences.isEnabled)
            existing.updateNavigationContext(tab: BrowserPageTab(tab, images: browser.core.state.favicons))
            return existing
        }
        let url = tab.url.flatMap(URL.init(address:))
        if openings[tab.id]?.read.answers(assignment, expecting: url) == true { return nil }
        cancelOpening(of: tab.id)
        host.releaseMismatchedPage(of: tab.id)
        let read = host.tabState.beginReading(for: assignment, expecting: url)
        if let read, !read.isImmediate {
            open(after: read, openerTab: nil)
            return nil
        }
        let pageTab = BrowserPageTab(tab, images: browser.core.state.favicons)
        guard let page = makeResidentPage(for: pageTab, in: space, loadsInitialURL: true, read: read) else {
            return nil
        }
        host.retain(page, for: tab.id)
        return page
    }

    // MARK: - Actions - Cold restoration

    private func isLocked(_ space: SpaceModel) -> Bool {
        space.requiresAuthentication && browser.core.state.spaceAccess[space.id]?.isUnlocked != true
    }

    private func holdColdSelection(tabID: UUID, presenting presented: [UUID]) {
        activeTabID = tabID
        activePage = nil
        if presentedTabIDs != presented { presentedTabIDs = presented }
    }

    private func open(after read: BrowserTabStateCoordinator.Read, openerTab: UUID?) {
        let opening = Opening(read: read, openerTab: openerTab)
        openings[read.assignment.tabID] = opening
        opening.task = Task { [weak self] in
            await read.finished()
            self?.finish(opening)
        }
    }

    private func cancelOpening(of tabID: UUID) { openings.removeValue(forKey: tabID)?.cancel() }

    private func queuePendingNavigation(
        for tabID: UUID, space: SpaceModel, run: @escaping (MobileBrowserPage) -> Bool
    ) {
        pendingNavigations[tabID] = PendingNavigation(spaceID: space.id, profileID: space.profileID, run: run)
    }

    private func consumePendingNavigation(
        for tabID: UUID, spaceID: UUID, profileID: UUID, on page: MobileBrowserPage
    ) {
        guard let pending = pendingNavigations.removeValue(forKey: tabID),
            pending.spaceID == spaceID, pending.profileID == profileID
        else { return }
        _ = pending.run(page)
    }

    /// Opens the cold tab's page with the state its read found, when the scene
    /// still shows that tab in the same unlocked Space.
    private func finish(_ opening: Opening) {
        let read = opening.read
        let tabID = read.assignment.tabID
        guard openings[tabID] === opening else { return }
        openings.removeValue(forKey: tabID)
        guard let space = browser.shownSpace, space.id == read.assignment.spaceID,
            space.profileID == read.assignment.profileID, !isLocked(space), let shown = browser.shownTab
        else { return }
        let presented = presentedMemberIDs(for: shown, in: space)
        guard presented.contains(tabID), let tab = space.shownTab(tabID), tab.nativeContent == nil else { return }
        let assignment = BrowserTabRuntimeAssignment(tabID: tabID, spaceID: space.id, profileID: space.profileID)
        guard host.tabState.isCurrent(read), read.answers(assignment, expecting: tab.url.flatMap(URL.init(address:)))
        else {
            if activeTabID == tabID {
                lastSelection = nil
                select()
            } else {
                _ = prepareResidentPage(for: tabID)
            }
            if openings[tabID] == nil, let page = host.page(matching: assignment) {
                consumePendingNavigation(for: tabID, spaceID: space.id, profileID: space.profileID, on: page)
            }
            return
        }
        if let existing = host.page(matching: assignment) {
            existing.setCredentialAccessEnabled(space.settings.credentialPreferences.isEnabled)
            existing.updateNavigationContext(tab: BrowserPageTab(tab, images: browser.core.state.favicons))
            if activeTabID == tabID { activate(existing, presenting: presented) }
            consumePendingNavigation(for: tabID, spaceID: space.id, profileID: space.profileID, on: existing)
            return
        }
        let hasPendingNavigation =
            pendingNavigations[tabID].map { $0.spaceID == space.id && $0.profileID == space.profileID } ?? false
        let pageTab = BrowserPageTab(tab, images: browser.core.state.favicons)
        guard
            let page = makeResidentPage(
                for: pageTab, in: space, loadsInitialURL: !hasPendingNavigation, openerTab: opening.openerTab,
                read: read)
        else { return }
        host.retain(page, for: tabID)
        if activeTabID == tabID { activate(page, presenting: presented) }
        consumePendingNavigation(for: tabID, spaceID: space.id, profileID: space.profileID, on: page)
        reconcileCredentialAccess()
        lastSelection = currentSelection()
    }

    func prepareRelock(of space: SpaceModel) {
        pendingNavigations = pendingNavigations.filter { $0.value.spaceID != space.id }
        if openings.values.contains(where: { $0.read.assignment.spaceID == space.id }) {
            deactivatePagePresentation()
        }
    }

    // MARK: - Actions - Presentation state

    /// Checks presented membership and assignment so stale cells never bind another Space's page.
    func residentPage(matching assignment: BrowserTabRuntimeAssignment) -> MobileBrowserPage? {
        _ = residencyRevision
        guard presentedTabIDs.contains(assignment.tabID) else { return nil }
        return host.page(matching: assignment)
    }

    func swipePreviewPage(for tabID: UUID) -> MobileBrowserPage? {
        _ = residencyRevision
        guard let space = browser.shownSpace else { return nil }
        return host.page(
            matching: BrowserTabRuntimeAssignment(tabID: tabID, spaceID: space.id, profileID: space.profileID))
    }

    /// Clears every card at once so locking a Space with a split leaves no view exposed.
    func deactivatePagePresentation() {
        lastSelection = nil
        activeTabID = nil
        if !presentedTabIDs.isEmpty { presentedTabIDs = [] }
        if activePage != nil { activePage = nil }
    }

    private func dropPresentation(of tabID: UUID) {
        if lastSelection?.activeTabID == tabID || lastSelection?.cardTabIDs.contains(tabID) == true {
            lastSelection = nil
        }
        cancelOpening(of: tabID)
        pendingNavigations.removeValue(forKey: tabID)
        if activeTabID == tabID { activeTabID = nil }
        if activePage?.tabID == tabID { activePage = nil }
        if presentedTabIDs.contains(tabID) { presentedTabIDs.removeAll { $0 == tabID } }
    }

    func reconcile(validTabIDs: Set<UUID>) {
        lastSelection = nil
        for tabID in openings.keys where !validTabIDs.contains(tabID) { cancelOpening(of: tabID) }
        pendingNavigations = pendingNavigations.filter { validTabIDs.contains($0.key) }
        host.reconcile(validTabIDs: validTabIDs)
        if let activeTabID, !validTabIDs.contains(activeTabID) { self.activeTabID = nil }
        if let activePage, !validTabIDs.contains(activePage.tabID) { self.activePage = nil }
        if presentedTabIDs.contains(where: { !validTabIDs.contains($0) }) {
            presentedTabIDs = presentedTabIDs.filter(validTabIDs.contains)
        }
    }

    func closePrivateBrowsingSession(_ spaces: [BrowserSpaceRuntimeAssignment]) {
        guard workspaceKind.isPrivate else { return }
        lastSelection = nil
        activeTabID = nil
        activePage = nil
        pendingNavigations.removeAll()
        presentedTabIDs = []
        releasePrivateBrowsingData(in: spaces)
    }

    func styleVisitedLinks(in space: SpaceModel) async {
        await activePage?.styleVisitedLinks(history: space.groupHistory)
    }

    private func restyleVisitedLinks(after records: Engines.PageRecords) {
        guard let page = activePage,
            records.navigations.contains(where: {
                $0.workspaceID == browser.window.workspaceID && $0.spaceID == page.spaceID
            }),
            let space = browser.spaceModel(page.spaceID)
        else { return }
        Task { @MainActor [weak self] in await self?.styleVisitedLinks(in: space) }
    }

    func makeTransientPageLease(
        url: URL, in space: SpaceModel, presentation: TransientPresentation = .quickWindow,
        engineNavigation: BrowserEngineNavigation? = nil, opener: UUID? = nil,
        onUserActivity: @escaping () -> Void = {}, onDownloadOnlyNavigation: (() -> Void)? = nil
    ) -> MobileBrowserTransientPageLease? {
        let transientTab = BrowserPageTab.transient(showing: url)
        return host.makeTransientPageLease(
            url: url, in: space, presentation: presentation, engineNavigation: engineNavigation,
            contentBlockingPolicy: browser.core.state.contentBlockingPolicy,
            balancedContentRuleLists: contentBlocking.balancedRuleLists ?? [], onUserActivity: onUserActivity,
            onDownloadOnlyNavigation: onDownloadOnlyNavigation
        ) { [weak self] in
            self?.makeTransientPage(tab: transientTab, in: space, presenting: presentation, opener: opener)
        }
    }

    private func makeTransientPage(
        tab: BrowserPageTab, in space: SpaceModel, presenting presentation: TransientPresentation, opener: UUID?
    ) -> MobileBrowserPage? {
        guard let opening = browser.openPage(in: space.id, for: nil, presenting: presentation, opener: opener) else {
            return nil
        }
        return hostedPage(opening, for: tab, in: space, mediaSessionStore: nil)
    }

    private func webKitPage(_ opening: Engines.OpenedPage) -> WebKitEnginePage {
        guard let page = opening.built as? WebKitEnginePage else {
            preconditionFailure("WebKit built something other than its page.")
        }
        return page
    }

    func zoomIn() { adjustZoom { $0.zoomIn() } }
    func zoomOut() { adjustZoom { $0.zoomOut() } }
    func resetZoom() { adjustZoom { $0.resetZoom() } }

    private func adjustZoom(_ apply: (MobileBrowserPage) -> Bool) {
        guard let page = activePage else { return }
        _ = apply(page)
        let url = page.live.documentURL
        notices.show(
            .pageZoom(page.pageZoom, defaultZoom: pageZoomPreferences.defaultZoom) { [weak self, weak page] in
                guard let self, let page, activePage === page, page.live.documentURL == url else { return }
                resetZoom()
            })
    }

    @discardableResult
    func copyPageLink() -> Bool {
        guard activePage?.copyPageLink() == true else { return false }
        notices.show(.urlCopied)
        return true
    }

    @discardableResult
    func copyPageTitle() -> Bool {
        guard let title = activePage?.live.title, !title.isEmpty else { return false }
        UIPasteboard.general.string = title
        notices.show(.copied)
        return true
    }

    func cancelDownload(_ itemID: UUID) { downloadCenter.cancel(itemID) }
    func clearDownload(_ itemID: UUID) { downloadCenter.clear(itemID) }

    func openDownload(_ itemID: UUID, in destination: BrowserUtilityDownloadDestination) {
        guard let item = downloadCenter.item(itemID), item.phase.isComplete, let destinationURL = item.destinationURL
        else { return }
        BrowserPlatformDownloadPreferences.shared.openDirectories(
            for: browser.spaceModels.lazy.filter { $0.profileID == item.profileID }.map(\.id))
        MobileBrowserDialogPresenter.openDownloadedFile(at: destinationURL, in: destination)
    }

    private func makeResidentPage(
        for tab: BrowserPageTab, in space: SpaceModel, loadsInitialURL: Bool = true, opener: UUID? = nil,
        openerTab: UUID? = nil, read: BrowserTabStateCoordinator.Read? = nil
    ) -> MobileBrowserPage? {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        let restoration = host.tabState.restoreHistory(read, for: assignment, expecting: tab.url, in: browser)
        guard let opening = browser.openPage(in: space.id, for: tab.id, opener: opener, openerTab: openerTab) else {
            return nil
        }
        // Consume the copy only after the core accepts the open.
        let loadsInitialURL = loadsInitialURL && opening.page.live.pendingURL == nil
        let archivedState =
            loadsInitialURL
            ? tab.url.flatMap { host.tabState.consume(restoration, for: assignment, expecting: $0, in: browser) } : nil
        let page = hostedPage(opening, for: tab, in: space, mediaSessionStore: mediaSessionStore)
        if loadsInitialURL, let url = tab.url,
            archivedState.map({ !page.restoreInteractionState($0, expecting: url) }) ?? true
        {
            page.corePage.load(url)
        }
        return page
    }

    private func hostedPage(
        _ opening: Engines.OpenedPage, for tab: BrowserPageTab, in space: SpaceModel,
        mediaSessionStore: BrowserMediaSessionStore?
    ) -> MobileBrowserPage {
        let isPrivate = workspaceKind.isPrivate
        let page = MobileBrowserPage(
            corePage: opening.page, webKitPage: webKitPage(opening), tab: tab, space: space,
            downloadCenter: downloadCenter, permissionCenter: permissionCenter,
            serverTrustOverrides: serverTrustOverrides, mediaSessionStore: mediaSessionStore,
            allowsCredentialAccess: !isPrivate,
            isCredentialAccessEnabled: space.settings.credentialPreferences.isEnabled,
            defaultPageZoom: pageZoomPreferences.defaultZoom, loadsInitialURL: false,
            loadHTTPAuthenticationCredential: { [weak browser] protectionSpace in
                isPrivate ? nil : try await browser?.httpAuthenticationCredential(for: protectionSpace, in: space.id)
            },
            saveHTTPAuthenticationCredential: { [weak browser] request in
                guard !isPrivate else { return }
                try await browser?.saveHTTPAuthenticationCredential(
                    username: request.username, password: request.password,
                    protectionSpace: request.protectionSpace, in: space.id, replacing: request.replacing)
            },
            linkDestinationHost: linkDestinationHost)
        page.host = self
        return page
    }

    func hostAdoptedPage(_ opened: Engines.OpenedPage, as tab: BrowserPageTab, in space: SpaceModel, shows: Bool) {
        let page = hostedPage(opened, for: tab, in: space, mediaSessionStore: mediaSessionStore)
        page.markOpenedAsPopup()
        host.retain(page, for: tab.id)
        if shows {
            lastSelection = nil
            activate(page)
        }
    }

    private func activate(_ page: MobileBrowserPage) {
        var presented = presentedTabIDs
        if !presented.contains(page.tabID) { presented.append(page.tabID) }
        activate(page, presenting: presented)
    }

    private func activate(_ page: MobileBrowserPage, presenting presented: [UUID]) {
        activeTabID = page.tabID
        if presentedTabIDs != presented { presentedTabIDs = presented }
        activePage = page
    }

    func archiveResidentTabStates() { host.archiveResidentTabStates() }

    // MARK: - Actions - Extension window

    var extensionWindowFrame: CGRect { presentationWindow?.frame ?? .null }
    var extensionWindowScreenFrame: CGRect { presentationWindow?.windowScene?.screen.bounds ?? .null }
    var extensionWindowState: WKWebExtension.WindowState { .normal }
    func focusExtensionWindow() { presentationWindow?.makeKeyAndVisible() }
}
