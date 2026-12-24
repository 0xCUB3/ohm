import Foundation
import Observation
import SwiftUI

// MARK: - Types

/// Where the tab overview's switcher goes: Private Browsing, or one of the
/// window's Spaces.
enum MobileTabsPlace: Hashable {
    case privateBrowsing
    case space(UUID)
}

/// The window around a browser, which has another one for Private Browsing.
struct MobileBrowserWindowContext {
    /// The browser whose Spaces the window has, in Private Browsing too.
    let spaces: BrowserStore
    let tabPictures: MobileTabPictures
    /// Whether the browser comes up with its tabs, from the other one's.
    var startsInOverview = false
    /// Goes to a place the other browser has, with its tabs up.
    var showTabs: (MobileTabsPlace) -> Void = { _ in }
}

@Observable
@MainActor
final class MobileBrowserRootModel {
    // MARK: - Variables

    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let spaceAccess: BrowserSpaceAccessController
    let windowState: BrowserWindowStateStore?
    let startupBehavior: StartupBehavior

    /// Whether a wide window has its tabs in a sidebar beside the page.
    private(set) var showsSidebar: Bool
    private(set) var hasPreparedBrowser = false
    /// Whether content blocking's rules are compiled, which waits for the
    /// first web page the window shows: a launch onto the Start Page or a
    /// native tab compiles nothing.
    private(set) var hasPreparedContentBlocking = false
    /// Whether the window reconciles its pages' content blocking yet.
    var isBrowserPrepared: Bool { hasPreparedBrowser && hasPreparedContentBlocking }
    /// What the window shows over its page, which only `send` changes.
    private(set) var presentation = BrowserPresentation()
    @ObservationIgnored private let window: MobileBrowserWindowContext
    @ObservationIgnored private(set) lazy var overview = OrbitMobileOverviewTransition(model: self)
    /// The pages the tab overview pictures.
    var tabPictures: MobileTabPictures { window.tabPictures }
    var startsInOverview: Bool { window.startsInOverview }
    let askFinder = OrbitAskFinder()
    let askQuoting = OrbitAskQuoting()
    /// Whether the window has room for chats beside the one that is open, so Ask opens there and not in the address
    /// field.
    var isWide = false
    /// What lies under the address in a wide window's toolbar, which the field opens out of. UIKit moves a toolbar
    /// without a word, so whoever needs the place asks for it then.
    @ObservationIgnored weak var barField: UIView?
    /// The appearance the toolbar takes on over the page, or nil without one.
    var barScheme: ColorScheme?
    /// The height of the row of tabs under it, or 0 without one.
    var tabStripHeight: CGFloat = 0
    /// Where the app keeps Ohm's intelligence, which nothing here makes until
    /// the person asks something.
    @ObservationIgnored weak var ohm: OhmIntelligenceHost?
    /// Whether the window's scene is active, where notices Ohm posts for
    /// the window the person looks at show.
    @ObservationIgnored private var isSceneActive = false

    // MARK: - Initializers

    init(
        browser: BrowserStore,
        pages: MobileBrowserPageStore,
        spaceAccess: BrowserSpaceAccessController,
        windowState: BrowserWindowStateStore?,
        startupBehavior: StartupBehavior,
        window: MobileBrowserWindowContext? = nil
    ) {
        self.browser = browser
        self.pages = pages
        self.spaceAccess = spaceAccess
        self.windowState = windowState
        self.startupBehavior = startupBehavior
        self.window = window ?? MobileBrowserWindowContext(spaces: browser, tabPictures: MobileTabPictures())
        showsSidebar = windowState?.sidebarIsPresented == true
        if startsInOverview { _ = presentation.apply(.showOverview) }
    }
}

// MARK: - Presentation

extension MobileBrowserRootModel {
    /// Applies `event` to what the window shows, once it knows the tab and
    /// Space on screen, and carries out what follows from it.
    func send(_ event: BrowserPresentation.Event) {
        followSelection()
        apply(event)
    }

    /// Tells the presentation which tab and Space the window shows now.
    func followSelection() {
        apply(
            .moved(
                to: .init(
                    spaceID: browser.shownSpace?.id ?? browser.selectedSpaceID,
                    tabID: browser.shownTab?.id,
                    isLocked: selectedSpaceIsLocked,
                    canAsk: !browser.isPrivateBrowsing)))
    }

    private var askDraftKey: UUID? {
        guard !browser.isPrivateBrowsing else { return nil }
        return presentation.threadID ?? browser.shownSpace?.id
    }

    private func apply(_ event: BrowserPresentation.Event) {
        let previousKey = askDraftKey
        var next = presentation
        let effects = next.apply(event)
        if next != presentation { presentation = next }
        if !browser.isPrivateBrowsing {
            switch event {
            case .typedPrompt(let text):
                askStore?.setDraft(text, for: askDraftKey)
            case .accepted(_, let threadID):
                askStore?.setDraft("", for: threadID)
                if let spaceID = browser.shownSpace?.id {
                    askStore?.setDraft("", for: spaceID)
                }
            default:
                let shouldRestore: Bool =
                    switch event {
                    case .ask, .openThread: true
                    default: askDraftKey != previousKey
                    }
                if shouldRestore,
                    presentation.draft.isEmpty,
                    let key = askDraftKey,
                    let saved = askStore?.draft(for: key),
                    !saved.isEmpty
                {
                    var restored = presentation
                    _ = restored.apply(.typedPrompt(saved))
                    presentation = restored
                }
            }
        }
        for effect in effects { perform(effect) }
    }
}

// MARK: - Lifecycle

extension MobileBrowserRootModel {
    /// Moves a wide window's tabs between the sidebar and the strip on top.
    func toggleSidebar() {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : OrbitMobileTokens.tabMotion) {
            showsSidebar.toggle()
        }
        windowState?.captureSidebar(isPresented: showsSidebar)
    }

    /// Prepares the window's pages once, then applies the launch's startup
    /// choice.
    func prepareBrowser() {
        guard !hasPreparedBrowser else { return }
        hasPreparedBrowser = true
        pages.openPasswords = { [weak self] in self?.openSettings(section: .passwords) }
        // A launch onto a web page compiles the rules now, and any other with
        // its first web page. A page waits for them itself, a moment at most,
        // so the launch never does.
        if browser.shownTab?.surface.showsPage == true {
            Task { await prepareContentBlockingIfNeeded() }
        }
        if startsInOverview {
            synchronizeSelection()
        } else if startupBehavior.opensNewTab {
            if showDefaultSpaceForNewTab() { openNewTabAndSearch() }
        } else if startupBehavior.activatesRestoredTab {
            synchronizeSelection()
        }
    }

    /// Compiles content blocking's rules the first time the window is about to
    /// show a web page, then gives them to its pages. A page that loaded while
    /// they compiled reloads once under them.
    func prepareContentBlockingIfNeeded() async {
        guard hasPreparedBrowser, !hasPreparedContentBlocking else { return }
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

}

// MARK: - Notices

extension MobileBrowserRootModel {
    /// Follows the window's scene: while it is active, the notices Ohm
    /// posts for the window the person looks at show here, and the scene
    /// that became active last stands in while several are.
    func sceneDidChange(to phase: ScenePhase) {
        isSceneActive = phase == .active
        if phase == .background {
            askStore?.saveNow()
            OrbitAskScratchpadStore.shared.saveNow()
        }
        guard isSceneActive else { return }
        BrowserNoticeCenter.shared.register(pages.notices) { [weak self] in self?.isSceneActive == true }
    }
}

// MARK: - Navigation

extension MobileBrowserRootModel {
    func selectTab(_ id: UUID) {
        guard let space = browser.shownSpace, !spaceAccess.isLocked(space), let tab = space.shownTab(id) else {
            return
        }
        if tab.nativeTabContent == .settings {
            openSettings()
            return
        }
        picturePage()
        browser.selectTab(id)
        pages.select()
    }

    /// The shown Space's tabs, pinned and saved ones too, whose title or
    /// address has every word of `query`. A locked Space's are never among
    /// them, and other Spaces' neither.
    func tabs(matching query: String) -> [TabStateModel] {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return [] }
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let tabs =
            space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab)
            + OrbitUnboxedTabListView.orderedTabs(in: space)
        return tabs.filter { tab in
            let title = OrbitMobileTokens.title(for: tab, chat: shownChat)
            return words.allSatisfy {
                title.localizedStandardContains($0) || tab.url?.localizedStandardContains($0) == true
            }
        }
    }

    func openNewTab() {
        picturePage()
        guard !selectedSpaceIsLocked, browser.openNewTab() != nil else { return }
        pages.select()
    }

    /// Keeps a picture of the page about to leave the screen, unless the tab
    /// overview has taken it.
    private func picturePage() {
        guard let page = selectedPage, presentation.surface != .overview || tabPictures[page.tabID] == nil
        else { return }
        tabPictures.capture(page)
    }

    func openSettings(section: OrbitSettingsView.SectionID = .general) {
        send(.present(.settings(section)))
    }

    func selectSpace(_ id: UUID) {
        picturePage()
        browser.selectSpace(id)
        synchronizeSelection()
    }

    func closeTab(_ id: UUID) {
        guard browser.closeTab(id) else { return }
        tabPictures.forget(tab: id)
        synchronizeSelection()
    }

    /// Closes the open tabs of the shown Space.
    func closeAllTabs() {
        guard browser.clearShownSpaceTabs(accessController: spaceAccess, keepingShownTab: false) else { return }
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

}

// MARK: - Places

extension MobileBrowserRootModel {
    /// Everywhere the tab overview goes, in the order its switcher has them.
    var places: [MobileTabsPlace] { [.privateBrowsing] + window.spaces.spaceModels.map { .space($0.id) } }

    var place: MobileTabsPlace {
        browser.isPrivateBrowsing ? .privateBrowsing : .space(browser.shownSpace?.id ?? browser.selectedSpaceID)
    }

    /// The Space the switcher has under `id`, in Private Browsing too.
    func space(_ id: UUID) -> SpaceModel? { window.spaces.spaceModel(id) }

    /// Shows the tabs at `place`, with the tab overview still up.
    func go(to place: MobileTabsPlace) {
        guard place != self.place else { return }
        if case .space(let id) = place, !browser.isPrivateBrowsing {
            selectSpace(id)
        } else {
            window.showTabs(place)
        }
    }

    /// Goes to the place so many after this one.
    func step(by count: Int) {
        guard let index = places.firstIndex(of: place), places.indices.contains(index + count) else { return }
        go(to: places[index + count])
    }

    /// Into Private Browsing, or back to the Space the window was in.
    func togglePrivateTabs() {
        go(to: browser.isPrivateBrowsing ? .space(window.spaces.selectedSpaceID) : .privateBrowsing)
    }
}

// MARK: - Selection

extension MobileBrowserRootModel {
    /// The page the window shows, or nil in a locked Space.
    var selectedPage: MobileBrowserPage? {
        guard !selectedSpaceIsLocked, let assignment = browser.shownTabAssignment, let page = pages.activePage,
            page.tabID == assignment.tabID, page.spaceID == assignment.spaceID,
            page.profileID == assignment.profileID
        else { return nil }
        return page
    }

    /// Which tab of which Space the window shows, for views to follow.
    var selection: [UUID?] { [browser.selectedSpaceID, browser.shownSpace?.profileID, browser.shownTab?.id] }

    /// Follows the window to another tab or Space, or a Space locking. A lock
    /// takes the page away even before the window is ready, since a link that
    /// opened the app may already show one.
    func selectionChanged() {
        if hasPreparedBrowser || selectedSpaceIsLocked { synchronizeSelection() }
    }

    func synchronizeSelection() {
        browser.consumeMovedTabActivation()
        guard !selectedSpaceIsLocked else {
            pages.deactivatePagePresentation()
            return
        }
        pages.select()
    }
}

// MARK: - Split Layout

extension MobileBrowserRootModel {
    func focusSplitCard(_ tabID: UUID) {
        guard presentedSplitMembers.contains(where: { $0.id == tabID }) else { return }
        showInPlace(tabID)
    }

    /// Puts `tabID` beside the shown tab.
    func splitWithShownTab(_ tabID: UUID) {
        guard let space = browser.shownSpace else { return }
        _ = browser.splitTabWithSelectedTab(tabID, matching: BrowserSpaceRuntimeAssignment(space: space))
        prepareSplitCardPages()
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

    /// Shows `tabID`, a tab of the shown Space, in place of the shown tab, as
    /// choosing it in the tab viewer would but without leaving the page. A
    /// Settings tab opens Settings instead, as a tap on it does.
    func showInPlace(_ tabID: UUID) {
        guard tabID != browser.shownTab?.id, let space = browser.shownSpace, !spaceAccess.isLocked(space),
            let tab = space.shownTab(tabID)
        else { return }
        if tab.nativeTabContent == .settings {
            openSettings()
            return
        }
        browser.selectTab(tabID)
        pages.select()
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
