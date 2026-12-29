import Foundation
import Observation

/// Hosts the core-opened pages for a workspace: resident tab pages, leased
/// Quick Window / Peek pages, popup pages awaiting adoption, and archived tab state.
@Observable
@MainActor
final class BrowserPageHost {
    // MARK: - Types

    private typealias PeekLease = (request: BrowserPeekRequest, lease: BrowserPlatformTransientPageLease)

    // MARK: - Variables

    @ObservationIgnored private(set) var runtimes: [UUID: BrowserTabRuntime] = [:]
    let residentTabIDs = ObservedSet<UUID>()
    private(set) var revision = 0
    let tabState: BrowserTabStateCoordinator
    let nativeTabs = BrowserNativeTabStore()
    @ObservationIgnored var spacesReleasingData: Set<UUID> = []
    @ObservationIgnored var spacesDeletingData: Set<UUID> = []
    @ObservationIgnored var dropPresentation: @MainActor (UUID) -> Void = { _ in }
    @ObservationIgnored var showsTab: @MainActor (_ spaceID: UUID, _ tabID: UUID) -> Bool = { _, _ in false }
    @ObservationIgnored private(set) var transientLeases: [UUID: WeakBrowserTransientPageLease] = [:]
    private var peekLeases: [UUID: PeekLease] = [:]
    /// Shared across windows over the workspace so a Quick Window finds its popup page.
    @ObservationIgnored private var popupWindowPages: [UUID: BrowserPlatformPage] = [:]

    // MARK: - Initializers

    init(archive: (any BrowserTabStateArchiving)? = nil) { tabState = BrowserTabStateCoordinator(archive: archive) }

    // MARK: - Actions - Resident pages

    var residentPages: [BrowserPlatformPage] { runtimes.values.map(\.page) }

    var livePages: [BrowserPlatformPage] {
        var pages = Array(popupWindowPages.values)
        pages.reserveCapacity(pages.count + runtimes.count + transientLeases.count)
        for runtime in runtimes.values { pages.append(contentsOf: runtime.allPages) }
        for weakLease in transientLeases.values { if let page = weakLease.value?.page { pages.append(page) } }
        return pages
    }

    // MARK: - Actions - Popup windows

    func keepPopupWindowPage(_ page: BrowserPlatformPage) -> Bool {
        guard popupWindowPages[page.corePage.id] == nil else { return false }
        popupWindowPages[page.corePage.id] = page
        return true
    }

    func takePopupWindowPage(_ pageID: UUID) -> BrowserPlatformPage? { popupWindowPages.removeValue(forKey: pageID) }
    func page(for tabID: UUID) -> BrowserPlatformPage? { runtimes[tabID]?.page }

    func page(matching assignment: BrowserTabRuntimeAssignment) -> BrowserPlatformPage? {
        guard let page = runtimes[assignment.tabID]?.page,
            serves(page, tabID: assignment.tabID, spaceID: assignment.spaceID, profileID: assignment.profileID)
        else { return nil }
        return page
    }

    /// True for the owning Space, or a group-shared pinned tab in another Space that shows it.
    func serves(_ page: BrowserPlatformPage, tabID: UUID, spaceID: UUID, profileID: UUID) -> Bool {
        page.profileID == profileID
            && (page.spaceID == spaceID || showsTab(page.spaceID, tabID) && showsTab(spaceID, tabID))
    }

    func tabID(for page: BrowserPlatformPage) -> UUID? { runtimes.first { $0.value.page === page }?.key }

    func retain(_ page: BrowserPlatformPage, for tabID: UUID) {
        if let runtime = runtimes[tabID] {
            guard runtime.page !== page else { return }
            runtime.page = page
            revision &+= 1
        } else {
            install(BrowserTabRuntime(page: page), for: tabID)
        }
    }

    func install(_ runtime: BrowserTabRuntime, for tabID: UUID) {
        runtimes[tabID] = runtime
        residentTabIDs.insert(tabID)
        revision &+= 1
    }

    /// Removes membership without archiving or releasing the page so it can move between workspaces.
    @discardableResult
    func takeRuntime(for tabID: UUID) -> BrowserTabRuntime? {
        guard let runtime = runtimes.removeValue(forKey: tabID) else { return nil }
        residentTabIDs.remove(tabID)
        revision &+= 1
        return runtime
    }

    // MARK: - Actions - Reconciliation

    func reconcile(validTabIDs: Set<UUID>) {
        nativeTabs.reconcile(validTabIDs: validTabIDs)
        tabState.retainCopies(for: validTabIDs)
        for tabID in runtimes.keys.filter({ !validTabIDs.contains($0) }) { evictPage(tabID, preservingTabState: false) }
    }

    func reconcile(workspace: WorkspaceModel?, images: FaviconAssets) {
        nativeTabs.reconcile(spaces: workspace?.spaces.models ?? [])
        let reconciliation = BrowserPageReconciliation(
            workspace: workspace, images: images, residentPages: runtimes.lazy.map { ($0.key, $0.value.page) })
        tabState.retainCopies(matching: reconciliation.validAssignments)
        for tabID in reconciliation.tabIDsToArchive { archiveTabState(for: tabID) }
        releasePages(for: reconciliation.invalidTabIDs, keepingStateOf: reconciliation.tabIDsToArchive)
        for context in reconciliation.navigationContexts { context.page.updateNavigationContext(tab: context.tab) }
        tabState.prune(keeping: reconciliation.retainedTabIDsByProfileID)
        reconcileCredentialAccess(in: workspace)
    }

    func reconcileCredentialAccess(in workspace: WorkspaceModel?) {
        let enabledBySpace = Dictionary(
            uniqueKeysWithValues: (workspace?.spaces.models ?? []).lazy.map {
                ($0.id, $0.settings.credentialPreferences.isEnabled)
            })
        for runtime in runtimes.values {
            runtime.page.setCredentialAccessEnabled(enabledBySpace[runtime.page.spaceID] ?? false)
        }
        pruneTransientLeases()
        for weakLease in transientLeases.values {
            if let lease = weakLease.value { lease.setCredentialAccessEnabled(enabledBySpace[lease.spaceID] ?? false) }
        }
    }

    func reconcileTabIcons(in workspace: WorkspaceModel?, images: FaviconAssets) {
        guard !runtimes.isEmpty, let spaces = workspace?.spaces.models else { return }
        var tabsByID: [UUID: TabStateModel] = [:]
        for space in spaces { for tab in space.tabs.models { tabsByID[tab.id] = tab } }
        for (tabID, runtime) in runtimes {
            if let tab = tabsByID[tabID] {
                runtime.page.updateNavigationContext(tab: BrowserPageTab(tab, images: images))
            }
        }
    }

    func defaultPageZoomDidChange(to zoom: CGFloat) {
        var visited: Set<ObjectIdentifier> = []
        for page in livePages where visited.insert(ObjectIdentifier(page)).inserted { page.applyDefaultPageZoom(zoom) }
    }

    // MARK: - Actions - Tab state

    func archiveResidentTabStates(where includes: (BrowserTabRuntime) -> Bool = { _ in true }) {
        guard tabState.archivesResidentPages else { return }
        for (tabID, runtime) in runtimes where includes(runtime) { archiveTabState(for: tabID) }
    }

    func flushPendingTabStateWrites() async { await tabState.flushPendingWrites() }

    func archiveTabState(for tabID: UUID) {
        if let page = runtimes[tabID]?.page { tabState.archivePage(page, for: tabID) }
    }

    func archivedInteractionState(
        for assignment: BrowserTabRuntimeAssignment, expecting url: URL, consumePendingCopy: Bool = true
    ) -> Data? {
        tabState.interactionState(for: assignment, expecting: url, consumePendingCopy: consumePendingCopy)
    }

    func discardArchivedTabState(matching assignment: BrowserTabRuntimeAssignment) {
        tabState.discardState(matching: assignment)
    }

    // MARK: - Actions - Tab copies

    func prepareTabCopy(from source: TabState, copyID: UUID, in space: BrowserSpaceRuntimeAssignment) {
        let sourceAssignment = BrowserTabRuntimeAssignment(tabID: source.id, in: space)
        let sourceURL = source.url.flatMap(URL.init(address:))
        let url: URL?
        let state: Data?
        let history: Data?
        if let page = page(matching: sourceAssignment) {
            let pageURL = page.live.displayURL ?? sourceURL
            (url, state, history) = (
                pageURL,
                !page.wasOpenedAsPopup && page.live.documentURL == pageURL ? page.interactionState : nil,
                page.corePage.archivedHistory
            )
        } else if let sourceURL {
            (url, state, history) = (
                sourceURL,
                archivedInteractionState(for: sourceAssignment, expecting: sourceURL, consumePendingCopy: false),
                tabState.history(for: sourceAssignment, expecting: sourceURL)
            )
        } else {
            (url, state, history) = (nil, nil, nil)
        }
        tabState.prepareCopy(
            state, url: url, history: history, for: BrowserTabRuntimeAssignment(tabID: copyID, in: space))
    }

    func restoreTabHistory(for assignment: BrowserTabRuntimeAssignment, expecting url: URL?, in browser: BrowserStore) {
        guard let url, let history = tabState.history(for: assignment, expecting: url) else { return }
        browser.restoreTabHistory(history, in: assignment.spaceID, for: assignment.tabID)
    }

    // MARK: - Actions - Unloading

    func unloadPage(for tabID: UUID, preservingTabState: Bool = true) {
        if nativeTabs.tabIDs.contains(tabID) {
            nativeTabs.remove(tabID)
            dropPresentation(tabID)
        }
        guard removeRuntime(tabID, keepingState: preservingTabState) else { return }
        dropPresentation(tabID)
    }

    func releaseMismatchedPage(of tabID: UUID) {
        guard let mismatched = takeRuntime(for: tabID) else { return }
        tabState.removeState(profileID: mismatched.page.profileID, tabID: tabID)
        mismatched.release(keepingState: false)
    }

    @discardableResult
    func unloadPage(for tabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        let tab = BrowserTabRuntimeAssignment(tabID: tabID, in: assignment)
        guard nativeTabs.contains(tab) || page(matching: tab) != nil else { return false }
        unloadPage(for: tabID)
        return true
    }

    func closeDurablePage(_ assignment: BrowserTabRuntimeAssignment, discardState: Bool) -> Bool {
        guard !nativeTabs.tabIDs.contains(assignment.tabID) || nativeTabs.contains(assignment) else { return false }
        guard
            runtimes[assignment.tabID].map({
                serves($0.page, tabID: assignment.tabID, spaceID: assignment.spaceID, profileID: assignment.profileID)
            }) ?? true
        else { return false }
        unloadPage(for: assignment.tabID, preservingTabState: !discardState)
        if discardState { discardArchivedTabState(matching: assignment) }
        return true
    }

    func evictPage(_ tabID: UUID, preservingTabState: Bool = true) {
        nativeTabs.remove(tabID)
        dropPresentation(tabID)
        removeRuntime(tabID, keepingState: preservingTabState)
    }

    @discardableResult
    private func removeRuntime(_ tabID: UUID, keepingState: Bool) -> Bool {
        if keepingState { archiveTabState(for: tabID) }
        guard let runtime = takeRuntime(for: tabID) else { return false }
        runtime.release(keepingState: keepingState)
        return true
    }

    @discardableResult
    func releasePages(for tabIDs: Set<UUID>, keepingStateOf kept: Set<UUID> = []) -> [BrowserSpaceDataReleaseProbe] {
        var probes: [BrowserSpaceDataReleaseProbe] = []
        for tabID in tabIDs {
            let runtime = takeRuntime(for: tabID)
            dropPresentation(tabID)
            guard let runtime else { continue }
            for page in runtime.allPages { probes.append(BrowserSpaceDataReleaseProbe(page)) }
            runtime.release(keepingState: kept.contains(tabID))
        }
        return probes
    }

    func pageUnloaded(_ unloaded: PageUnloaded) {
        let tabID = unloaded.tabID
        guard let runtime = runtimes[tabID], runtime.page.corePage.id == unloaded.pageID else { return }
        takeRuntime(for: tabID)
        dropPresentation(tabID)
        runtime.unloaded()
    }

    func relieveMemoryPressure(_ level: MemoryPressureLevel, presenting presented: [UUID]) {
        releaseTransientPages(for: level)
        guard level == .critical else { return }
        for tabID in nativeTabs.inactiveTabIDs(excluding: presented) { evictPage(tabID) }
        #if os(macOS)
            let presentedSet = Set(presented)
            for (tabID, runtime) in runtimes where !presentedSet.contains(tabID) {
                runtime.snapshotGeneration &+= 1
                runtime.snapshot = nil
            }
            BrowserVisitedLinkStyler.relieveMemoryPressure()
        #endif
        BrowserContentRuleListProvider.relieveMemoryPressure()
    }

    // MARK: - Actions - Data

    func releasePages(of deletion: SpaceDeletionState) async {
        var tabIDs = nativeTabs.tabIDs(in: deletion.spaceID)
        nativeTabs.remove(in: deletion.spaceID)
        for (tabID, runtime) in runtimes
        where runtime.page.spaceID == deletion.spaceID || deletion.erasing.contains(runtime.page.profileID) {
            tabIDs.insert(tabID)
        }
        let probes = releasePages(for: tabIDs) + releaseTransientPages(in: deletion.spaceID)
        #if os(macOS)
            BrowserVisitedLinkStyler.remove(spaceID: deletion.spaceID)
        #endif
        await BrowserSpaceDataReleaseBarrier.waitForRetainedViews(probes)
    }

    func deleteData(
        for deletion: SpaceDeletionState, on core: OhmKernel, ephemeral: Bool, release: () async -> Void
    ) async throws {
        guard spacesDeletingData.insert(deletion.spaceID).inserted else { return }
        defer { spacesDeletingData.remove(deletion.spaceID) }
        await release()
        for profileID in deletion.erasing {
            await BrowserFaviconFallbackLoader.shared.removeAll(for: profileID)
            tabState.removeStates(profileID: profileID)
            let erased = await core.deleteData(
                DeleteProfileData(requestID: UUID(), profileID: profileID, ephemeral: ephemeral))
            guard erased else { throw BrowserSpaceDeletionError.dataNotErased }
        }
    }

    func closePrivateBrowsingSession() {
        var tabIDs = nativeTabs.tabIDs
        tabIDs.formUnion(runtimes.keys)
        releasePages(for: tabIDs)
        nativeTabs.reconcile(validTabIDs: [])
        releaseAllTransientPages()
    }

    // MARK: - Actions - Leases

    func peekPageLease(
        for request: BrowserPeekRequest, makeLease: () -> BrowserPlatformTransientPageLease?
    ) -> BrowserPlatformTransientPageLease? {
        if let entry = peekLeases[request.id], entry.request == request,
            entry.lease.assignment == request.assignment,
            entry.lease.page != nil || entry.lease.wasReleasedForMemoryPressure
        {
            return entry.lease
        }
        peekLeases.removeValue(forKey: request.id)?.lease.release()
        let lease = makeLease()
        if let lease { peekLeases[request.id] = (request, lease) }
        return lease
    }

    func peekRequest(over tabID: UUID, where isOpen: (BrowserPeekRequest) -> Bool) -> BrowserPeekRequest? {
        peekLeases.values.first { $0.request.sourceTabID == tabID && isOpen($0.request) }?.request
    }

    func peekPage(over tabID: UUID, where isOpen: (BrowserPeekRequest) -> Bool) -> BrowserPlatformPage? {
        peekRequest(over: tabID, where: isOpen).flatMap { peekLeases[$0.id]?.lease.page }
    }

    func retainPeekPages(for requests: [BrowserPeekRequest]) {
        for (id, entry) in peekLeases where !requests.contains(entry.request) {
            peekLeases.removeValue(forKey: id)?.lease.release()
        }
    }

    func adoptTransientPage(
        _ lease: BrowserPlatformTransientPageLease, as tabID: UUID, in space: SpaceModel,
        through browser: BrowserStore, prepare: (BrowserPlatformPage) -> Bool
    ) -> BrowserPlatformPage? {
        guard let page = lease.page else { return nil }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        guard lease.assignment == assignment, page.spaceID == assignment.spaceID,
            page.profileID == assignment.profileID, prepare(page),
            browser.adoptPage(page.corePage, in: space.id, as: tabID)
        else { return nil }
        guard lease.relinquishPage() === page else {
            _ = browser.adoptPage(page.corePage, in: space.id, as: nil)
            return nil
        }
        transientLeases.removeValue(forKey: lease.id)
        return page
    }

    func keep(_ lease: BrowserPlatformTransientPageLease) {
        transientLeases[lease.id] = WeakBrowserTransientPageLease(lease)
    }

    func discardDownloadOnlyTransientPage(_ page: BrowserPlatformPage) -> Bool {
        guard let entry = transientLeases.first(where: { $0.value.value?.page === page }),
            let lease = entry.value.value, lease.discardForDownloadOnlyNavigation()
        else { return false }
        transientLeases.removeValue(forKey: entry.key)
        return true
    }

    func leases(_ page: BrowserPlatformPage) -> Bool { transientLeases.values.contains { $0.value?.page === page } }

    var liveTransientLeases: [BrowserPlatformTransientPageLease] {
        pruneTransientLeases()
        return transientLeases.values.compactMap(\.value)
    }

    func releaseTransientPages(for level: MemoryPressureLevel) {
        for lease in liveTransientLeases where level.releasesActiveTransientPages || !lease.isActive {
            lease.releaseForMemoryPressure()
        }
    }

    @discardableResult
    func releaseTransientPages(in spaceID: UUID) -> [BrowserSpaceDataReleaseProbe] {
        pruneTransientLeases()
        var probes: [BrowserSpaceDataReleaseProbe] = []
        for (id, weakLease) in transientLeases where weakLease.value?.spaceID == spaceID {
            if let page = weakLease.value?.page { probes.append(BrowserSpaceDataReleaseProbe(page)) }
            weakLease.value?.release()
            transientLeases.removeValue(forKey: id)
        }
        return probes
    }

    func releaseAllTransientPages() {
        for weakLease in transientLeases.values { weakLease.value?.release() }
        transientLeases.removeAll()
        peekLeases.removeAll()
    }

    func pruneTransientLeases() {
        guard transientLeases.values.contains(where: { $0.value == nil }) else { return }
        transientLeases = transientLeases.filter { $0.value.value != nil }
    }
}

extension BrowserTabRuntimeAssignment {
    init(tabID: UUID, in space: BrowserSpaceRuntimeAssignment) {
        self.init(tabID: tabID, spaceID: space.spaceID, profileID: space.profileID)
    }
}
