import Foundation
import Observation
import SwiftUI

@Observable
@MainActor
final class MobileAskPresentation {
    var isPresented = false
    var attachesPage = false
    @ObservationIgnored var page: (@MainActor () -> BrowserAskPageContext?)?

    func open(attachingPage: Bool = false) {
        self.attachesPage = attachingPage
        self.isPresented = true
    }
}

@Observable
@MainActor
final class MobileBrowserRootModel {
    // MARK: - Variables

    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let navigation: MobileBrowserNavigationState
    let spaceAccess: BrowserSpaceAccessController
    let windowState: BrowserWindowStateStore?
    let layoutPersistence: BrowserWindowLayoutPersistence
    let startupBehavior: StartupBehavior

    var address = ""
    var hasPreparedBrowser = false
    /// Whether content blocking's rules are compiled, which waits for the
    /// first web page the window shows: a launch onto the Start Page or a
    /// native tab compiles nothing.
    private(set) var hasPreparedContentBlocking = false
    @ObservationIgnored private var isPreparingContentBlocking = false
    /// Whether the window reconciles its pages' content blocking yet.
    var isBrowserPrepared: Bool { hasPreparedBrowser && hasPreparedContentBlocking }
    let settings: MobileBrowserSettingsPresentation
    /// Where the window shows Ask, which makes nothing of Ohm's until it opens.
    let ask = MobileAskPresentation()

    var showsSettings: Bool {
        get { settings.showsSheet }
        set { if !newValue { settings.dismissSheet() } }
    }
    var sidebarWidthTransaction: BrowserSidebarWidthTransaction
    /// Live widths stay local until the divider drag commits.
    var splitWidthTransaction = BrowserSplitWidthTransaction(
        persistedFractions: []
    )
    /// Whether the window's scene is active, where notices Ohm posts for
    /// the window the person looks at show.
    @ObservationIgnored private var isSceneActive = false

    // MARK: - Initializers

    init(
        browser: BrowserStore,
        pages: MobileBrowserPageStore,
        navigation: MobileBrowserNavigationState,
        spaceAccess: BrowserSpaceAccessController,
        windowState: BrowserWindowStateStore?,
        startupBehavior: StartupBehavior,
        persistedSidebarWidth: CGFloat
    ) {
        self.browser = browser
        self.pages = pages
        self.navigation = navigation
        settings = MobileBrowserSettingsPresentation(
            browser: browser, pages: pages, navigation: navigation, spaceAccess: spaceAccess)
        self.spaceAccess = spaceAccess
        self.windowState = windowState
        layoutPersistence = BrowserWindowLayoutPersistence(windowState: windowState)
        self.startupBehavior = startupBehavior
        sidebarWidthTransaction = BrowserSidebarWidthTransaction(
            persistedWidth: persistedSidebarWidth
        )
        ask.page = { [weak self] in self?.askPageContext }
    }
}

// MARK: - Lifecycle

extension MobileBrowserRootModel {
    func presentationChanged(to presentation: MobileBrowserPresentation) {
        navigation.adapt(to: presentation)
        settings.adapt(to: presentation)
        guard !presentation.presentsPageOverTabViewer else { return }
        windowState?.captureSidebar(
            width: Double(sidebarWidth),
            isPresented: navigation.regularSidebarIsDocked
        )
    }

    /// Prepares the window's pages once, then applies the launch's startup
    /// choice. True when the launch starts on a new tab in the default Space,
    /// which this shows first; the view opens the tab, since it owns the
    /// address field the tab focuses.
    @discardableResult
    func prepareBrowser() async -> Bool {
        guard !hasPreparedBrowser else { return false }
        // A launch onto a web page compiles the rules before the page builds;
        // any other waits for its first web page.
        if browser.shownTab?.surface.showsPage == true {
            isPreparingContentBlocking = true
            await pages.prepareContentBlocking()
            hasPreparedContentBlocking = true
        }
        hasPreparedBrowser = true
        if hasPreparedContentBlocking {
            // Pages opened while the rules compiled were built without them.
            await pages.reconcileContentBlocking()
        }
        if startupBehavior.opensNewTab {
            return showDefaultSpaceForNewTab()
        }
        guard startupBehavior.activatesRestoredTab,
            !navigation.defersPageActivation
        else { return false }
        synchronizeSelection()
        return false
    }

    /// Compiles content blocking's rules the first time the window is about to
    /// show a web page, then gives them to its pages. A page that loaded while
    /// they compiled reloads once under them.
    func prepareContentBlockingIfNeeded() async {
        guard hasPreparedBrowser, !hasPreparedContentBlocking, !isPreparingContentBlocking else { return }
        isPreparingContentBlocking = true
        await pages.prepareContentBlocking()
        hasPreparedContentBlocking = true
        await pages.reconcileContentBlocking()
    }

    /// Shows the default Space for the launch's new tab, unless the window
    /// already shows a tab, such as one a link opened, or the Space is locked.
    private func showDefaultSpaceForNewTab() -> Bool {
        guard browser.shownTab == nil else { return false }
        if let defaultSpaceID = browser.workspaceModel?.defaultSpaceID {
            browser.selectSpace(defaultSpaceID)
        }
        return browser.shownSpace != nil && !selectedSpaceIsLocked
    }

    /// Releases moved pages and discards archived state for removed tabs.
    func reconcileResidentPages() {
        pages.reconcile()
    }

    func regularSidebarPresentationChanged(
        _ presentation: BrowserSidebarPresentation
    ) {
        windowState?.captureSidebar(isPresented: presentation.reservesSidebarWidth)
    }
}

// MARK: - Notices

extension MobileBrowserRootModel {
    /// Follows the window's scene: while it is active, the notices Ohm
    /// posts for the window the person looks at show here, and the scene
    /// that became active last stands in while several are.
    func sceneDidChange(to phase: ScenePhase) {
        isSceneActive = phase == .active
        guard isSceneActive else { return }
        BrowserNoticeCenter.shared.register(pages.notices) { [weak self] in self?.isSceneActive == true }
    }
}

// MARK: - Page Synchronization

extension MobileBrowserRootModel {
    /// Shows the address the selected page reads in the core in the address
    /// field, unless the person is editing it or the Space is locked.
    func synchronizePageMetadata(isAddressEditing: Bool) {
        guard !isAddressEditing, selectedPage != nil else { return }
        restoreAddress()
    }

    /// Gives the address field back to the shown tab once the person stops
    /// editing it, so an address typed and then dismissed never stays: the
    /// page's address as the core reads it, including one it is heading to,
    /// or the tab's own when it has no page.
    func restoreAddress() {
        guard !selectedSpaceIsLocked else { return }
        address = (selectedPage?.live.displayURL ?? browser.shownTab?.address)?.absoluteString ?? ""
    }

}

// MARK: - Navigation

extension MobileBrowserRootModel {
    func selectTab(_ id: UUID) {
        guard let space = browser.shownSpace, !spaceAccess.isLocked(space), let tab = space.shownTab(id) else {
            return
        }
        if tab.nativeTabContent == .settings {
            presentSettings(
                matching: BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
            return
        }
        browser.selectTab(id)
        pages.select()
        address = browser.shownTab?.url ?? ""
        navigation.selectTab()
    }

    /// Loads what the person typed, which the core resolves by the Space's
    /// address rules. A native Settings or Getting Started tab takes the
    /// address first, so a page can open for it. False when a rule refused it.
    @discardableResult
    func submitAddress() -> Bool {
        let input = address
        browser.navigateSelectedTab(to: input)
        guard pages.selectAndNavigate(to: input) else { return false }
        address = (selectedPage?.live.displayURL ?? browser.shownTab?.address)?.absoluteString ?? input
        navigation.selectTab()
        return true
    }

    func activateSelectedTab() {
        if routeSelectedSettingsAction() { return }
        pages.select()
        address = browser.shownTab?.url ?? ""
        navigation.selectTab()
    }

    func openSettings(section: OrbitSettingsView.SectionID = .general) {
        settings.open(section: section)
    }

    /// Opens the Ask workbench tab in the shown Space and shows it.
    func openAskTab() {
        ask.isPresented = false
        guard browser.openAsk() != nil else { return }
        pages.select()
        address = ""
        navigation.selectTab()
    }

    /// The page the window shows, as an Ask prompt carries it: the address
    /// Super Copy hands out, and the title.
    var askPageContext: BrowserAskPageContext? {
        guard !browser.isPrivateBrowsing, let page = selectedPage, let link = page.linkToCopy else { return nil }
        return BrowserAskPageContext(
            link: link, title: page.live.title, tabID: browser.shownTab?.id, spaceID: browser.shownSpace?.id)
    }

    @discardableResult
    func presentSettings(matching assignment: BrowserTabRuntimeAssignment) -> Bool {
        settings.present(matching: assignment)
    }

    @discardableResult
    func routeSelectedSettingsAction() -> Bool {
        settings.routeSelectedSettingsAction()
    }

    func selectSpace(_ id: UUID) {
        browser.selectSpace(id)
        synchronizeSelection()
    }

    func closeTab(_ id: UUID) {
        guard browser.closeTab(id) else { return }
        synchronizeSelection()
    }

    func reloadTab(_ id: UUID) {
        if pages.activePage?.tabID == id {
            pages.activePage?.reload()
            return
        }
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return }
        let assignment = BrowserTabRuntimeAssignment(
            tabID: id,
            spaceID: space.id,
            profileID: space.profileID
        )
        if let page = pages.residentPage(matching: assignment) {
            page.reload()
            return
        }
        guard space.shownTab(id) != nil else { return }
        selectTab(id)
        if pages.activePage?.tabID == id {
            pages.activePage?.reload()
        }
    }

    func toggleAdBlocker(_ blockingSwitch: SiteContentBlockingSwitch, for tabID: UUID? = nil) async {
        guard let space = browser.shownSpace,
            space.id == blockingSwitch.spaceID,
            !selectedSpaceIsLocked,
            let targetID = tabID ?? browser.shownTab?.id,
            let tab = space.shownTab(targetID),
            tab.surface == .webPage
        else { return }
        let livePage =
            pages.activePage?.tabID == targetID
            ? pages.activePage
            : pages.residentPage(
                matching: BrowserTabRuntimeAssignment(
                    tabID: targetID,
                    spaceID: space.id,
                    profileID: space.profileID
                )
            )
        let currentURL = livePage != nil ? livePage?.live.documentURL : tab.url.flatMap(URL.init(string:))
        guard let currentURL,
            SiteOrigin(url: currentURL) == blockingSwitch.origin,
            (try? browser.core.send(blockingSwitch.intent)) != nil
        else { return }
        await pages.reconcileContentBlocking()
        if pages.activePage?.tabID == targetID {
            pages.activePage?.reload()
        } else {
            livePage?.reload()
        }
    }

    func unlockSelectedSpace() async {
        guard let space = browser.shownSpace, spaceAccess.isLocked(space) else { return }
        _ = await spaceAccess.unlock(space)
        synchronizeSelection()
    }

    func switchSpace(
        _ direction: AdjacentDirection,
        reduceMotion: Bool
    ) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9)) {
            guard browser.selectAdjacentSpace(direction) != nil else { return }
            pages.select()
            address = browser.shownTab?.url ?? ""
        }
    }

}

// MARK: - Selection

extension MobileBrowserRootModel {
    var selectionSnapshot: MobileBrowserRootSelectionSnapshot {
        MobileBrowserRootSelectionSnapshot(
            sessionRevision: browser.sessionRevision,
            selectedSpaceID: browser.selectedSpaceID,
            selectedProfileID: browser.shownSpace?.profileID,
            assignment: browser.shownTabAssignment
        )
    }

    func lockSnapshot(
        presentation: MobileBrowserPresentation
    ) -> MobileBrowserRootLockSnapshot {
        MobileBrowserRootLockSnapshot(
            sessionRevision: browser.sessionRevision,
            selectedSpaceID: browser.selectedSpaceID,
            selectedProfileID: browser.shownSpace?.profileID,
            isLocked: selectedSpaceIsLocked,
            presentation: presentation
        )
    }

    var selectedPageActions: MobileSelectedPageActionPort? {
        MobileSelectedPageActionPort(browser: browser, pages: pages, spaceAccess: spaceAccess)
    }

    var selectedPage: MobileBrowserPage? {
        selectedPageActions?.activePage
    }

    @discardableResult
    func synchronizeSelection(
        from previous: MobileBrowserRootSelectionSnapshot,
        to current: MobileBrowserRootSelectionSnapshot
    ) -> Bool {
        let change = MobileBrowserRootSelectionChange.resolve(
            from: previous,
            to: current
        )
        guard change != .unchanged, hasPreparedBrowser else { return false }
        guard !navigation.defersPageActivation else { return true }
        synchronizeSelection()
        return true
    }

    func synchronizeLockTransition(
        from previous: MobileBrowserRootLockSnapshot,
        to current: MobileBrowserRootLockSnapshot
    ) {
        if current.isLocked {
            navigation.prepareForLockedSpace()
            pages.deactivatePagePresentation()
            address = ""
            return
        }
        guard previous.isLocked else { return }
        navigation.finishLockedSpaceTransition()
        if hasPreparedBrowser {
            synchronizeSelection()
        }
    }

    func synchronizeSelection() {
        browser.consumeMovedTabActivation()
        guard !selectedSpaceIsLocked else {
            pages.deactivatePagePresentation()
            address = ""
            return
        }
        pages.select()
        address = browser.shownTab?.url ?? ""
    }
}

// MARK: - Sidebar

extension MobileBrowserRootModel {
    func hideRegularSidebar(reduceMotion: Bool) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9)) {
            navigation.hideRegularSidebar()
        }
    }

    func showRegularSidebar(reduceMotion: Bool) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9)) {
            navigation.showRegularSidebar()
        }
    }

    func toggleSidebar(
        presentation: MobileBrowserPresentation,
        reduceMotion: Bool
    ) {
        if presentation.presentsPageOverTabViewer {
            toggleCompactSidebar(reduceMotion: reduceMotion)
        } else {
            toggleRegularSidebar(reduceMotion: reduceMotion)
        }
    }

    func toggleCompactSidebar(reduceMotion: Bool) {
        let revealsPage =
            navigation.compactSidebarPresentation == .docked
        if revealsPage {
            pages.select()
            address = browser.shownTab?.url ?? ""
        }
        withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9)) {
            navigation.toggleCompactSidebar()
        }
    }

    func toggleRegularSidebar(reduceMotion: Bool) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9)) {
            navigation.toggleRegularSidebar()
        }
    }

}

// MARK: - Split Layout

extension MobileBrowserRootModel {
    func focusSplitCard(_ tabID: UUID) {
        guard presentedSplitMembers.contains(where: { $0.id == tabID }) else { return }
        showInPlace(tabID)
    }

    @discardableResult
    func separateSplit(containing tabID: UUID) -> Bool {
        guard let space = browser.shownSpace,
            !selectedSpaceIsLocked,
            let tab = space.shownTab(tabID),
            tab.splitGroupID != nil,
            tabID != browser.shownTab?.id || browser.allows(.separateSplitTabs),
            browser.dissolveSplit(
                containing: tabID,
                matching: BrowserSpaceRuntimeAssignment(space: space)
            )
        else { return false }
        pages.reconcile()
        synchronizeSelection()
        return true
    }

    /// Shows the tab the address bar's swipe landed on, which the core chose
    /// from the shown Space.
    func showSwipedTab(_ tabID: UUID) {
        showInPlace(tabID)
    }

    /// Shows `tabID`, a tab of the shown Space, in place of the shown tab, as
    /// choosing it in the tab viewer would but without leaving the page. A
    /// Settings tab opens Settings instead, as a tap on it does.
    private func showInPlace(_ tabID: UUID) {
        guard tabID != browser.shownTab?.id, let space = browser.shownSpace, !spaceAccess.isLocked(space),
            let tab = space.shownTab(tabID)
        else { return }
        if tab.nativeTabContent == .settings {
            presentSettings(
                matching: BrowserTabRuntimeAssignment(tabID: tabID, spaceID: space.id, profileID: space.profileID))
            return
        }
        browser.selectTab(tabID)
        pages.select()
        address = browser.shownTab?.url ?? ""
    }

    /// Builds and presents a page for every column of an iPad split.
    ///
    /// Columns are all visible at once, so all of them load — the lazy,
    /// focused-±1 residency a phone's split gets is a property of showing one
    /// card at a time, not of the platform. Selecting presents them too: a
    /// split made while the window showed none of its pages, as from iPhone
    /// Duo's outer display before opening it, has only its focused card
    /// presented, and its other columns would stay empty until tapped.
    func prepareSplitCardPages() {
        pages.select()
        for member in presentedSplitMembers {
            pages.prepareResidentPage(for: member.id)
        }
    }
}

extension MobileBrowserRootModel: BrowserWindowRootModel {}
