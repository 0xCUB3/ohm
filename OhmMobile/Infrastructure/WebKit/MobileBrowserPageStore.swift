import Observation
import UIKit

@Observable
@MainActor
final class MobileBrowserPageStore: BrowserPageOwner, BrowserDefaultPageZoomObserving {
    // MARK: - Variables

    private(set) var activePage: MobileBrowserPage? {
        willSet { if activePage !== newValue { activePage?.translation.suspend() } }
    }
    /// Presented cards in column order; observed so iPad columns re-render on membership changes.
    private(set) var presentedTabIDs: [UUID] = []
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

    var tabRuntimeAssignments: Set<BrowserTabRuntimeAssignment> {
        Set(
            browser.spaceModels.flatMap { space in
                space.tabs.models.map {
                    BrowserTabRuntimeAssignment(tabID: $0.id, spaceID: space.id, profileID: space.profileID)
                }
            })
    }

    func select(at time: Date = .now) { select(openedFrom: nil, at: time) }

    /// Opens `url` in a new tab, which goes back to the Ask tab on screen past its first page.
    func openFromAsk(_ url: URL) -> Bool {
        let askTab = browser.shownCards.first { $0.nativeView == .ask }
        guard browser.openNewTab(url: url) != nil else { return false }
        select(openedFrom: askTab?.id, at: .now)
        return true
    }

    private func select(openedFrom openerTab: UUID?, at time: Date) {
        if !prepareSelectedPage(at: time, openerTab: openerTab) { deactivatePagePresentation() }
        reconcileCredentialAccess()
    }

    @discardableResult
    func selectAndNavigate(to input: String, at time: Date = .now) -> Bool {
        defer { reconcileCredentialAccess() }
        guard prepareSelectedPage(at: time, loadsInitialURL: false) else {
            deactivatePagePresentation()
            return false
        }
        return activePage?.corePage.navigate(to: input) ?? false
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
        guard let space = browser.shownSpace, let tab = browser.shownTab else { return false }
        let presented = presentedMemberIDs(for: tab, in: space)
        if tab.nativeContent != nil {
            nativeTabs.load(tab: tab, space: space, at: time)
            deactivatePagePresentation()
            presentedTabIDs = presented
            return true
        }
        guard let page = ensureResidentPage(for: tab, in: space, loadsInitialURL: loadsInitialURL, openerTab: openerTab)
        else { return false }
        activate(page, presenting: presented)
        return true
    }

    private func presentedMemberIDs(for tab: TabStateModel, in space: SpaceModel) -> [UUID] {
        let members = browser.cards(in: space).map(\.id)
        return members.contains(tab.id) ? members : [tab.id]
    }

    @discardableResult
    func prepareResidentPage(for tabID: UUID, at time: Date = .now) -> MobileBrowserPage? {
        guard let space = browser.shownSpace, let tab = space.shownTab(tabID) else { return nil }
        if tab.nativeContent != nil {
            nativeTabs.load(tab: tab, space: space, at: time)
            return nil
        }
        return ensureResidentPage(for: tab, in: space, loadsInitialURL: true)
    }

    private func ensureResidentPage(
        for tab: TabStateModel, in space: SpaceModel, loadsInitialURL: Bool, openerTab: UUID? = nil
    ) -> MobileBrowserPage? {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        if let existing = host.page(matching: assignment) {
            existing.setCredentialAccessEnabled(space.settings.credentialPreferences.isEnabled)
            existing.updateNavigationContext(tab: BrowserPageTab(tab, images: browser.core.state.favicons))
            return existing
        }
        host.releaseMismatchedPage(of: tab.id)
        let read = host.tabState.beginReading(for: assignment, expecting: tab.url.flatMap(URL.init(address:)))
        let pageTab = BrowserPageTab(tab, images: browser.core.state.favicons)
        guard
            let page = makeResidentPage(
                for: pageTab, in: space, loadsInitialURL: loadsInitialURL, openerTab: openerTab, read: read)
        else { return nil }
        host.retain(page, for: tab.id)
        return page
    }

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
        guard activePage != nil || !presentedTabIDs.isEmpty else { return }
        presentedTabIDs = []
        activePage = nil
    }

    private func dropPresentation(of tabID: UUID) {
        if activePage?.tabID == tabID { activePage = nil }
        if presentedTabIDs.contains(tabID) { presentedTabIDs.removeAll { $0 == tabID } }
    }

    func reconcile(validTabIDs: Set<UUID>) {
        host.reconcile(validTabIDs: validTabIDs)
        if let activePage, !validTabIDs.contains(activePage.tabID) { self.activePage = nil }
        if presentedTabIDs.contains(where: { !validTabIDs.contains($0) }) {
            presentedTabIDs = presentedTabIDs.filter(validTabIDs.contains)
        }
    }

    func closePrivateBrowsingSession(_ spaces: [BrowserSpaceRuntimeAssignment]) {
        guard workspaceKind.isPrivate else { return }
        activePage = nil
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
        if shows { activate(page) }
    }

    private func activate(_ page: MobileBrowserPage) {
        var presented = presentedTabIDs
        if !presented.contains(page.tabID) { presented.append(page.tabID) }
        activate(page, presenting: presented)
    }

    private func activate(_ page: MobileBrowserPage, presenting presented: [UUID]) {
        if presentedTabIDs != presented { presentedTabIDs = presented }
        activePage = page
    }

    func archiveResidentTabStates() { host.archiveResidentTabStates() }
}
