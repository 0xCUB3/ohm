import Foundation

/// A window's owner of the pages its workspace's host keeps (Mac pool or iOS/iPad scene store).
@MainActor
protocol BrowserPageOwner: AnyObject, BrowserTabCopying, BrowserSpaceDataDeleting {
    var browser: BrowserStore { get }
    var host: BrowserPageHost { get }
    var activePage: BrowserPlatformPage? { get }
    var presentedTabIDs: [UUID] { get }
    var presentedTabIDsAcrossWindows: Set<UUID> { get }
    var mediaSessionStore: BrowserMediaSessionStore? { get }
    var contentBlocking: BrowserContentBlockingController { get }
    var serverTrustOverrides: BrowserServerTrustOverrideStore { get }
    var usesEphemeralWebsiteDataStores: Bool { get }
    var downloadCenter: BrowserDownloadCenter { get }
    var permissionCenter: BrowserSitePermissionCenter { get }

    func select(at time: Date)
    func deactivatePagePresentation()
    func prepareRelock(of space: SpaceModel)
    func makeTransientPageLease(
        url: URL, in space: SpaceModel, presentation: TransientPresentation,
        engineNavigation: BrowserEngineNavigation?, opener: UUID?, onUserActivity: @escaping () -> Void,
        onDownloadOnlyNavigation: (() -> Void)?
    ) -> BrowserPlatformTransientPageLease?
    func hostAdoptedPage(_ opened: Engines.OpenedPage, as tab: BrowserPageTab, in space: SpaceModel, shows: Bool)
}

// MARK: - Types

extension BrowserPageOwner {
    typealias HTTPAuthenticationCredentialLoader =
        @MainActor (BrowserHTTPAuthenticationProtectionSpace, UUID) async throws -> BrowserCredential?
    typealias HTTPAuthenticationCredentialSaver =
        @MainActor (BrowserHTTPAuthenticationSaveRequest, UUID) async throws -> Void
    typealias ModifiedLinkOpener = @MainActor (URL, UUID, Bool) -> BrowserModifiedLinkRegistration?
}

// MARK: - Pages the core opened or put away

extension BrowserPageOwner {
    func followPutAwayPages() {
        browser.core.followPutAwayPages(self) { [weak self] in self?.pagePutAway($0) }
    }

    private func pagePutAway(_ putAway: TabPagePutAway) {
        guard browser.isOpen(as: putAway.windowID), putAway.workspaceID == browser.window.workspaceID,
            let space = browser.spaceModel(putAway.spaceID)
        else { return }
        _ = host.closeDurablePage(
            BrowserTabRuntimeAssignment(tabID: putAway.tabID, spaceID: space.id, profileID: space.profileID),
            discardState: !putAway.keepsState)
    }

    func followAdoptedPages() {
        browser.core.followAdoptedPages(self) { [weak self] in self?.adoptedPageOpened($0) }
    }

    private func adoptedPageOpened(_ adopted: OfferedPageAdopted) {
        guard browser.isOpen(as: adopted.windowID), adopted.workspaceID == browser.window.workspaceID,
            host.page(for: adopted.tabID) == nil, let space = browser.spaceModel(adopted.spaceID),
            let tab = space.shownTab(adopted.tabID), let opened = browser.core.engines.host(adopted.pageID)
        else { return }
        hostAdoptedPage(
            opened, as: BrowserPageTab(tab, images: browser.core.state.favicons), in: space, shows: adopted.shows)
    }
}

// MARK: - Reconciliation

extension BrowserPageOwner {
    var runtimeProjection: BrowserRuntimeSessionProjection {
        BrowserRuntimeSessionProjection(
            workspace: browser.workspaceModel, images: browser.core.state.favicons,
            contentBlocking: browser.core.state.contentBlockingPolicy)
    }

    func reconcile() { host.reconcile(workspace: browser.workspaceModel, images: browser.core.state.favicons) }
    func reconcileCredentialAccess() { host.reconcileCredentialAccess(in: browser.workspaceModel) }
    func reconcileTabIcons() { host.reconcileTabIcons(in: browser.workspaceModel, images: browser.core.state.favicons) }
}

// MARK: - Content blocking

extension BrowserPageOwner {
    func prepareContentBlocking() async { await contentBlocking.prepare() }

    func reconcileContentBlocking() async {
        guard
            let update = await contentBlocking.reconcile(
                in: browser.workspaceModel, policy: browser.core.state.contentBlockingPolicy)
        else { return }
        let presented = presentedTabIDsAcrossWindows
        let lists = contentBlocking.balancedRuleLists ?? []
        for (tabID, runtime) in host.runtimes {
            runtime.page.applyContentBlocking(
                policy: update.policy(for: runtime.page.spaceID), balancedRuleLists: lists,
                activation: update.activation(for: runtime.page.spaceID, isPresented: presented.contains(tabID)))
        }
        for lease in host.liveTransientLeases {
            lease.applyContentBlocking(policy: update.policy(for: lease.spaceID), balancedRuleLists: lists)
        }
    }

    /// Refreshes rule lists without reloading unchanged documents.
    func reloadContentBlocking() async {
        contentBlocking.invalidateRuleLists()
        await reconcileContentBlocking()
    }
}

// MARK: - Space data

extension BrowserPageOwner {
    func deleteData(for deletion: SpaceDeletionState) async throws {
        try await host.deleteData(for: deletion, on: browser.core, ephemeral: usesEphemeralWebsiteDataStores) {
            await releaseWindowRuntime(for: deletion)
            for profileID in deletion.erasing { serverTrustOverrides.removeApprovals(for: profileID) }
        }
    }

    func releaseWindowRuntime(for deletion: SpaceDeletionState) async {
        guard host.spacesReleasingData.insert(deletion.spaceID).inserted else {
            host.nativeTabs.remove(in: deletion.spaceID)
            return
        }
        defer { host.spacesReleasingData.remove(deletion.spaceID) }
        await host.releasePages(of: deletion)
        downloadCenter.deleteRecords(of: deletion)
    }

    func releasePrivateBrowsingData(in spaces: [BrowserSpaceRuntimeAssignment]) {
        host.closePrivateBrowsingSession()
        for space in spaces {
            downloadCenter.deleteRecords(profileID: space.profileID, spaceID: space.spaceID)
            permissionCenter.reset(spaceID: space.spaceID)
            serverTrustOverrides.removeApprovals(for: space.profileID)
            Task { await BrowserFaviconFallbackLoader.shared.removeAll(for: space.profileID) }
        }
        let (core, profileIDs) = (browser.core, spaces.map(\.profileID))
        Task { @MainActor in
            for profileID in profileIDs {
                _ = await core.deleteData(DeleteProfileData(requestID: UUID(), profileID: profileID, ephemeral: true))
            }
        }
    }
}

// MARK: - Residency and tab state

extension BrowserPageOwner {
    func containsResidentPage(for tabID: UUID) -> Bool { host.residentTabIDs.contains(tabID) }
    func containsResidentPage(matching assignment: BrowserTabRuntimeAssignment) -> Bool {
        host.residentTabIDs.contains(assignment.tabID) && host.page(matching: assignment) != nil
    }
    func unloadPage(for tabID: UUID) { host.unloadPage(for: tabID) }
    @discardableResult
    func unloadPage(for tabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        host.unloadPage(for: tabID, matching: assignment)
    }
    func relieveMemoryPressure(_ level: MemoryPressureLevel) {
        host.relieveMemoryPressure(level, presenting: Array(presentedTabIDsAcrossWindows))
    }
    func flushPendingTabStateWrites() async { await host.flushPendingTabStateWrites() }
    func prepareTabCopy(from source: TabState, copyID: UUID, in space: BrowserSpaceRuntimeAssignment) {
        host.prepareTabCopy(from: source, copyID: copyID, in: space)
    }
}

// MARK: - Transient leases

extension BrowserPageOwner {
    func makePeekPageLease(
        request: BrowserPeekRequest, in space: SpaceModel, onDownloadOnlyNavigation: @escaping () -> Void
    ) -> BrowserPlatformTransientPageLease? {
        guard request.assignment == BrowserSpaceRuntimeAssignment(space: space) else { return nil }
        let opener = request.engineNavigation?.sourcePageID ?? host.page(for: request.sourceTabID)?.corePage.id
        return host.peekPageLease(for: request) {
            makeTransientPageLease(
                url: request.url, in: space, presentation: .peek, engineNavigation: request.engineNavigation,
                opener: opener, onUserActivity: {}, onDownloadOnlyNavigation: onDownloadOnlyNavigation)
        }
    }

    func retainPeekPages(for requests: [BrowserPeekRequest]) { host.retainPeekPages(for: requests) }
}

// MARK: - Page commands

extension BrowserPageOwner {
    var canGoBack: Bool { activePage?.live.canGoBack == true }
    var canGoForward: Bool { activePage?.live.canGoForward == true }
    var backHistory: [BrowserNavigationHistoryItem] { activePage?.backHistory ?? [] }
    var forwardHistory: [BrowserNavigationHistoryItem] { activePage?.forwardHistory ?? [] }
    var pageZoomLabel: String { (activePage?.pageZoom ?? 1).pageZoomPercentage }
    func goBack() { activePage?.goBack() }
    func goForward() { activePage?.goForward() }
    func goBack(to item: BrowserNavigationHistoryItem) { activePage?.goToHistory(item) }
    func goForward(to item: BrowserNavigationHistoryItem) { activePage?.goToHistory(item) }
    @discardableResult
    func copyPageLinkAsMarkdown() -> Bool { activePage?.copyPageLinkAsMarkdown() == true }
    func defaultPageZoomDidChange(to zoom: CGFloat) { host.defaultPageZoomDidChange(to: zoom) }

    // MARK: - Media sessions

    func mediaSession(matching assignment: BrowserTabRuntimeAssignment) -> BrowserMediaSessionSnapshot? {
        mediaSessionStore?.session(of: assignment)
    }
    func setMuted(_ muted: Bool, matching assignment: BrowserTabRuntimeAssignment) {
        mediaSessionStore?.setMuted(muted, of: assignment)
    }
    func hear(_ tabID: UUID) { mediaSessionStore?.hear(tabID) }

    // MARK: - Lifecycle

    func discardEmptyPage(_ page: BrowserPlatformPage) {
        guard !host.discardDownloadOnlyTransientPage(page) else { return }
        page.corePage.report(PageCloseRequested(pageID: page.corePage.id))
    }

    func prepareRelock(of space: SpaceModel) {}

    /// Hides a protected Space without unloading its tabs while purging archived snapshots.
    func relockProtectedSpace(_ space: SpaceModel) {
        guard space.settings.requiresAuthentication else { return }
        prepareRelock(of: space)
        if activePage?.spaceID == space.id
            || presentedTabIDs.contains(where: { host.page(for: $0)?.spaceID == space.id })
        {
            deactivatePagePresentation()
        }
        host.tabState.removeStates(profileID: space.profileID)
    }
}
