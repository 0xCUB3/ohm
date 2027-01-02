import Foundation
import Observation
import SwiftUI

// MARK: - Types

enum MobileTabsPlace: Hashable {
    case privateBrowsing
    case space(UUID)
}

struct MobileBrowserWindowContext {
    let spaces: BrowserStore
    let tabPictures: MobileTabPictures
    /// Whether it opens at its tabs, as when it came from another browser's.
    var startsInOverview = false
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
    private(set) var showsSidebar: Bool
    private(set) var hasPreparedBrowser = false
    private(set) var hasPreparedContentBlocking = false
    var isBrowserPrepared: Bool { hasPreparedBrowser && hasPreparedContentBlocking }
    /// What the window shows. Until its first move, that is its page, or its tabs when it came from another's.
    var stage: VersoStage {
        lastStage ?? VersoStage.tabs(shownSpaceID).after(startsInOverview ? .follow : .page, in: self)
    }
    /// Nil until the first move. Reading the browser in `init` would redraw the scene, which makes a model each time.
    private var lastStage: VersoStage?
    private(set) var presentation = BrowserPresentation()
    @ObservationIgnored private let window: MobileBrowserWindowContext
    @ObservationIgnored private(set) lazy var zoom = VersoTabsZoom(model: self)
    var tabPictures: MobileTabPictures { window.tabPictures }
    var startsInOverview: Bool { window.startsInOverview }
    let askFinder = OrbitAskFinder()
    let askQuoting = OrbitAskQuoting()
    var isWide = false
    /// A hidden leaf cannot display approvals on behalf of the tab overview.
    var isAgentsPaneCollapsed = false
    @ObservationIgnored weak var barField: UIView?
    var barScheme: ColorScheme?
    var tabStripHeight: CGFloat = 0
    weak var ohm: OhmIntelligenceHost?
    private(set) var isSceneActive = false

    // MARK: - Initializers

    init(
        browser: BrowserStore, pages: MobileBrowserPageStore, spaceAccess: BrowserSpaceAccessController,
        windowState: BrowserWindowStateStore?, startupBehavior: StartupBehavior,
        window: MobileBrowserWindowContext? = nil
    ) {
        self.browser = browser
        self.pages = pages
        self.spaceAccess = spaceAccess
        self.windowState = windowState
        self.startupBehavior = startupBehavior
        self.window = window ?? MobileBrowserWindowContext(spaces: browser, tabPictures: MobileTabPictures())
        showsSidebar = windowState?.sidebarIsPresented == true
    }
}

// MARK: - Stage

extension MobileBrowserRootModel {
    /// Moves the window. A move to another tab or Space changes the core first, and the stage follows it.
    func go(_ move: VersoStage.Move, animated: Bool? = nil) {
        let previous = stage
        let next = previous.after(move, in: self)
        guard next != lastStage else { return }
        if animated == false {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { lastStage = next }
        } else if animated == true || (animated == nil && (previous.isAgentsStage || next.isAgentsStage)) {
            let motion = UIAccessibility.isReduceMotionEnabled ? OhmMotion.hoverFade : OhmMotion.chrome
            withAnimation(motion) { lastStage = next }
        } else {
            lastStage = next
        }
        // Composing can follow selection immediately when settling removes the open chat.
        prepareStage(next, leaving: previous)
    }

    private func prepareStage(_ next: VersoStage, leaving previous: VersoStage) {
        switch next {
        case .agents:
            _ = ohm?.activate()
            if presentation.threadID != nil || presentation.conversation == nil { compose(to: nil) }
        case .chat(let run):
            _ = ohm?.activate()
            if presentation.threadID != run { compose(to: run) }
        case .web, .tabs:
            if previous.isAgentsStage, presentation.isKeyboardShown {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        case .drive:
            break
        }
    }

    var showsTabs: Bool { if case .tabs = stage { true } else { false } }

    /// Whether the page is on screen, alone or beside its agents.
    var showsPage: Bool {
        switch stage {
        case .web: true
        case .agents, .chat: isWide
        case .tabs, .drive: false
        }
    }

    /// What the right leaf of an open book shows: the run or the list the person turned to, or else the page's run.
    var agentsLeaf: VersoStage {
        guard !isAgentsPaneCollapsed else { return stage }
        return switch stage {
        case .agents, .chat: stage
        case .web, .tabs, .drive: pageRunID.map(VersoStage.chat) ?? .agents
        }
    }

    /// Whether the window turned from the page to its agents.
    var isAtAgents: Bool { stage.isAgentsStage }
}

// MARK: - Presentation

extension MobileBrowserRootModel {
    func send(_ event: BrowserPresentation.Event) {
        followSelection()
        apply(event)
    }

    /// What the field, the find bar and the sheets lie over.
    var presentationPlace: BrowserPresentation.Place {
        .init(
            spaceID: shownSpaceID, tabID: shownWebTabID, isLocked: selectedSpaceIsLocked,
            canAsk: !browser.isPrivateBrowsing && OhmAIFeatures.shared.isEnabled)
    }

    func followSelection() {
        let place = presentationPlace
        if let left = presentation.place.spaceID, left != place.spaceID, !browser.isPrivateBrowsing {
            askStore?.clearRequestedChatIfLeaving(to: place.spaceID)
        }
        apply(.moved(to: place))
        go(.follow)
    }

    private func apply(_ event: BrowserPresentation.Event) {
        var next = presentation
        let effects = next.send(event)
        if next != presentation { presentation = next }
        for effect in effects { perform(effect) }
    }
}

// MARK: - Lifecycle

extension MobileBrowserRootModel {
    func toggleSidebar() {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : OrbitMobileTokens.tabMotion) {
            showsSidebar.toggle()
        }
        windowState?.captureSidebar(isPresented: showsSidebar)
    }

    func prepareBrowser() {
        guard !hasPreparedBrowser else { return }
        hasPreparedBrowser = true
        // The Agents tab a Mac left open here is no page. It stays open, as the Mac may be showing it.
        if let tab = browser.shownTab, tab.nativeView == .ask {
            browser.selectDismissalFallback(afterDismissing: tab.id)
        }
        pages.openPasswords = { [weak self] in self?.openSettings(section: .passwords) }
        if browser.shownTab?.surface.showsPage == true { Task { await prepareContentBlockingIfNeeded() } }
        if startsInOverview || startupBehavior.activatesRestoredTab && !startupBehavior.opensNewTab {
            synchronizeSelection()
        } else if startupBehavior.opensNewTab, showDefaultSpaceForNewTab() {
            openNewTabAndSearch()
        }
    }

    func prepareContentBlockingIfNeeded() async {
        guard hasPreparedBrowser, !hasPreparedContentBlocking else { return }
        hasPreparedContentBlocking = true
        await pages.reconcileContentBlocking()
    }

    private func showDefaultSpaceForNewTab() -> Bool {
        guard browser.shownTab == nil else { return false }
        if let defaultSpaceID = browser.workspaceModel?.defaultSpaceID { browser.selectSpace(defaultSpaceID) }
        return browser.shownSpace != nil && !selectedSpaceIsLocked
    }
}

// MARK: - Notices

extension MobileBrowserRootModel {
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
    func tabs(matching query: String) -> [TabStateModel] {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return [] }
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let tabs =
            space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab)
            + OrbitUnboxedTabListView.orderedTabs(in: space)
        return tabs.filter { tab in
            let title = OrbitMobileTokens.title(for: tab)
            return words.allSatisfy {
                title.localizedStandardContains($0) || tab.url?.localizedStandardContains($0) == true
            }
        }
    }

    func openNewTab() {
        picturePage()
        guard !selectedSpaceIsLocked, browser.openNewTab() != nil else { return }
        pages.select()
        go(.page)
    }

    func openSettings(section: OrbitSettingsView.SectionID = .general) { send(.present(.settings(section))) }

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

    func closeAllTabs() {
        guard browser.clearShownSpaceTabs(accessController: spaceAccess, keepingShownTab: false) else { return }
        synchronizeSelection()
    }

    func reloadTab(_ id: UUID) {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else {
            if pages.activePage?.tabID == id { pages.activePage?.reload() }
            return
        }
        if let page = livePage(for: id, in: space) {
            page.reload()
            return
        }
        guard space.shownTab(id) != nil else { return }
        selectTab(id)
        if pages.activePage?.tabID == id { pages.activePage?.reload() }
    }

    func toggleAdBlocker(_ blockingSwitch: SiteContentBlockingSwitch, for tabID: UUID? = nil) async {
        guard let space = browser.shownSpace, space.id == blockingSwitch.spaceID, !selectedSpaceIsLocked,
            let targetID = tabID ?? browser.shownTab?.id, let tab = space.shownTab(targetID), tab.surface == .webPage
        else { return }
        let page = livePage(for: targetID, in: space)
        let currentURL = page != nil ? page?.live.documentURL : tab.url.flatMap(URL.init(string:))
        guard let currentURL, SiteOrigin(url: currentURL) == blockingSwitch.origin,
            (try? browser.core.send(blockingSwitch.intent)) != nil
        else { return }
        await pages.reconcileContentBlocking()
        guard !spaceAccess.isLocked(space) else { return }
        livePage(for: targetID, in: space)?.reload(after: blockingSwitch, at: currentURL, in: browser.core)
    }

    func unlockSelectedSpace() async {
        guard let space = browser.shownSpace, spaceAccess.isLocked(space) else { return }
        _ = await spaceAccess.unlock(space)
        synchronizeSelection()
    }

    func selectTab(_ id: UUID, picturing: Bool = true) {
        guard let space = browser.shownSpace, !spaceAccess.isLocked(space), let tab = space.shownTab(id) else {
            return
        }
        if tab.nativeTabContent == .settings { return openSettings() }
        if picturing { picturePage() }
        browser.selectTab(id)
        pages.select()
        go(.page)
    }

    private func livePage(for tabID: UUID, in space: SpaceModel) -> MobileBrowserPage? {
        if pages.activePage?.tabID == tabID { return pages.activePage }
        return pages.residentPage(matching: .init(tabID: tabID, spaceID: space.id, profileID: space.profileID))
    }

    func picturePage() {
        guard let page = selectedPage, showsPage || tabPictures[page.tabID] == nil else { return }
        tabPictures.capture(page)
    }
}

// MARK: - Places

extension MobileBrowserRootModel {
    var places: [MobileTabsPlace] { [.privateBrowsing] + window.spaces.spaceModels.map { .space($0.id) } }
    var place: MobileTabsPlace {
        browser.isPrivateBrowsing ? .privateBrowsing : .space(browser.shownSpace?.id ?? browser.selectedSpaceID)
    }
    func space(_ id: UUID) -> SpaceModel? { window.spaces.spaceModel(id) }

    func go(to place: MobileTabsPlace) {
        guard place != self.place else { return }
        if case .space(let id) = place, !browser.isPrivateBrowsing { selectSpace(id) } else { window.showTabs(place) }
    }

    func step(by count: Int) {
        guard let index = places.firstIndex(of: place), places.indices.contains(index + count) else { return }
        go(to: places[index + count])
    }
}

// MARK: - Selection

extension MobileBrowserRootModel {
    var selectedPage: MobileBrowserPage? {
        guard !selectedSpaceIsLocked, let assignment = browser.shownTabAssignment, let page = pages.activePage,
            page.tabID == assignment.tabID, page.spaceID == assignment.spaceID, page.profileID == assignment.profileID
        else { return nil }
        return page
    }

    var selection: [UUID?] { [browser.selectedSpaceID, browser.shownSpace?.profileID, browser.shownTab?.id] }
    func selectionChanged() { if hasPreparedBrowser || selectedSpaceIsLocked { synchronizeSelection() } }

    func synchronizeSelection() {
        browser.consumeMovedTabActivation()
        guard !selectedSpaceIsLocked else { return pages.deactivatePagePresentation() }
        pages.select()
    }
}

// MARK: - Split Layout

extension MobileBrowserRootModel {
    func focusSplitCard(_ tabID: UUID) {
        if presentedSplitMembers.contains(where: { $0.id == tabID }) { showInPlace(tabID) }
    }

    func splitWithShownTab(_ tabID: UUID) {
        guard let space = browser.shownSpace else { return }
        _ = browser.splitTabWithSelectedTab(tabID, matching: BrowserSpaceRuntimeAssignment(space: space))
        prepareSplitCardPages()
    }

    @discardableResult func separateSplit(containing tabID: UUID) -> Bool {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked, let tab = space.shownTab(tabID),
            tab.splitGroupID != nil, tabID != browser.shownTab?.id || browser.allows(.separateSplitTabs),
            browser.dissolveSplit(containing: tabID, matching: BrowserSpaceRuntimeAssignment(space: space))
        else { return false }
        pages.reconcile()
        synchronizeSelection()
        return true
    }

    func showInPlace(_ tabID: UUID) {
        guard tabID != browser.shownTab?.id else { return }
        selectTab(tabID, picturing: false)
    }

    func prepareSplitCardPages() {
        pages.select()
        for member in presentedSplitMembers { pages.prepareResidentPage(for: member.id) }
    }
}

extension MobileBrowserRootModel: BrowserWindowRootModel {}
