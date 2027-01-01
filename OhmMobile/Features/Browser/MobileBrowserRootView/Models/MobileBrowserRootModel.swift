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
    private(set) var switcherSide: BrowserPresentation.Side?
    private(set) var isOnAgentsStage = false
    private(set) var showsAgentsBeside = false
    private(set) var isLockedStage = false
    @ObservationIgnored private let window: MobileBrowserWindowContext
    @ObservationIgnored private(set) lazy var zoom = VersoTabsZoom(model: self)
    @ObservationIgnored private(set) lazy var overview = OrbitMobileOverviewTransition(model: self)
    var tabPictures: MobileTabPictures { window.tabPictures }
    var startsInOverview: Bool { window.startsInOverview }
    let askFinder = OrbitAskFinder()
    let askQuoting = OrbitAskQuoting()
    var isWide = false
    @ObservationIgnored weak var barField: UIView?
    var barScheme: ColorScheme?
    var tabStripHeight: CGFloat = 0
    weak var ohm: OhmIntelligenceHost?
    private(set) var isSceneActive = false
    /// The web tab from which Agents was entered, so swiping back and forth stays paired with it.
    var agentsOriginTabID: UUID?
    /// Whether leaving full-screen Agents on iPad should reopen the Agents side panel.
    var restoresAgentsBesideOnLeave = false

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
        if startsInOverview { _ = presentation.send(.showOverview) }
        syncPresentationFlags()
    }
}

// MARK: - Stage

extension MobileBrowserRootModel {
    /// Moves the window. A move to another tab or Space changes the core first, and the stage follows it.
    func go(_ move: VersoStage.Move) {
        let next = stage.after(move, in: self)
        if next != lastStage { lastStage = next }
    }

    /// Whether the page is on screen, alone or beside its agents.
    var showsPage: Bool {
        switch stage {
        case .web: true
        case .agents, .chat: isWide
        case .tabs, .drive: false
        }
    }

    /// Whether the window turned from the page to its agents.
    var isAtAgents: Bool {
        switch stage {
        case .agents, .chat, .drive: true
        case .web, .tabs: false
        }
    }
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

    var askDraftKey: UUID? {
        (!browser.isPrivateBrowsing && OhmAIFeatures.shared.isEnabled)
            ? (presentation.threadID ?? browser.shownSpace?.id) : nil
    }

    /// The current chat's draft, owned by `AskSessionStore` when available.
    var askDraft: String {
        if let askStore, !browser.isPrivateBrowsing, OhmAIFeatures.shared.isEnabled {
            return askStore.draft(for: askDraftKey)
        }
        return presentation.draft
    }

    private func apply(_ event: BrowserPresentation.Event) {
        let previousKey = askDraftKey
        let searchTyped = presentation.search?.typed ?? ""
        var next = presentation
        let effects = next.send(event)
        if next != presentation {
            presentation = next
            syncPresentationFlags()
        }
        if !browser.isPrivateBrowsing, OhmAIFeatures.shared.isEnabled {
            switch event {
            case .typedPrompt(let text): askStore?.setDraft(text, for: askDraftKey)
            case .accepted(_, let threadID):
                if let previousKey, previousKey != threadID { askStore?.setDraft("", for: previousKey) }
                askStore?.setDraft("", for: threadID)
                if let spaceID = browser.shownSpace?.id { askStore?.setDraft("", for: spaceID) }
            case .refused:
                if !presentation.draft.isEmpty { askStore?.setDraft(presentation.draft, for: askDraftKey) }
            case .ask(_, _, let takesKeyboard):
                syncDraftAfterAsk(handedOff: takesKeyboard ? searchTyped : "")
            case .goTo: syncDraftShim()
            default: if askDraftKey != previousKey { syncDraftShim() }
            }
        }
        for effect in effects { perform(effect) }
    }

    /// Keeps `askStore` and `presentation.draft` aligned when Ask opens from the address field or another thread.
    private func syncDraftAfterAsk(handedOff searchTyped: String) {
        guard let key = askDraftKey else { return }
        let saved = askStore?.draft(for: key) ?? ""
        if !searchTyped.isEmpty, !presentation.draft.isEmpty {
            let merged: String
            if saved.isEmpty || presentation.draft.hasPrefix(saved) {
                merged = presentation.draft
            } else {
                let separator = saved.last?.isWhitespace == true ? "" : " "
                merged = "\(saved)\(separator)\(searchTyped)"
            }
            askStore?.setDraft(merged, for: key)
            if presentation.draft != merged {
                var restored = presentation
                _ = restored.send(.typedPrompt(merged))
                presentation = restored
            }
        } else {
            syncDraftShim()
        }
    }

    /// Keeps `presentation.draft` in sync with `askStore` when switching chats or Spaces.
    private func syncDraftShim() {
        guard let key = askDraftKey, let saved = askStore?.draft(for: key), presentation.draft != saved else { return }
        var restored = presentation
        _ = restored.send(.typedPrompt(saved))
        presentation = restored
    }

    private func syncPresentationFlags() {
        let nextSwitcherSide: BrowserPresentation.Side? =
            if case .switcher(let side) = presentation.layer { side } else { nil }
        let nextIsOnAgentsStage = presentation.stage == .agents
        let nextShowsAgentsBeside = presentation.showsAgentsBeside
        let nextIsLockedStage = presentation.stage == .locked
        if switcherSide != nextSwitcherSide { switcherSide = nextSwitcherSide }
        if isOnAgentsStage != nextIsOnAgentsStage { isOnAgentsStage = nextIsOnAgentsStage }
        if showsAgentsBeside != nextShowsAgentsBeside { showsAgentsBeside = nextShowsAgentsBeside }
        if isLockedStage != nextIsLockedStage { isLockedStage = nextIsLockedStage }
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
    func selectTab(_ id: UUID) {
        if browser.shownSpace?.shownTab(id)?.nativeView != .ask {
            agentsOriginTabID = nil
            restoresAgentsBesideOnLeave = false
        }
        openTab(id, picturing: true)
    }

    func tabs(matching query: String) -> [TabStateModel] {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return [] }
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let tabs =
            space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab)
            + OrbitUnboxedTabListView.orderedTabs(in: space)
        return tabs.filter { tab in
            let title = tab.nativeView == .ask ? shellTabTitle(for: tab) : OrbitMobileTokens.title(for: tab, chat: nil)
            return words.allSatisfy {
                title.localizedStandardContains($0) || tab.url?.localizedStandardContains($0) == true
            }
        }
    }

    func openNewTab() {
        agentsOriginTabID = nil
        restoresAgentsBesideOnLeave = false
        picturePage()
        guard !selectedSpaceIsLocked, browser.openNewTab() != nil else { return }
        pages.select()
        go(.page)
    }

    func openSettings(section: OrbitSettingsView.SectionID = .general) { send(.present(.settings(section))) }

    func selectSpace(_ id: UUID) {
        agentsOriginTabID = nil
        restoresAgentsBesideOnLeave = false
        picturePage()
        browser.selectSpace(id)
        synchronizeSelection()
    }

    func closeTab(_ id: UUID) {
        if id == agentsOriginTabID { agentsOriginTabID = nil }
        guard browser.closeTab(id) else { return }
        tabPictures.forget(tab: id)
        synchronizeSelection()
    }

    func closeAllTabs() {
        agentsOriginTabID = nil
        restoresAgentsBesideOnLeave = false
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

    private func openTab(_ id: UUID, picturing: Bool) {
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
        let inSwitcher: Bool
        if case .switcher = presentation.layer { inSwitcher = true } else { inSwitcher = false }
        guard let page = selectedPage, !inSwitcher || tabPictures[page.tabID] == nil else {
            return
        }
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

    func togglePrivateTabs() {
        go(to: browser.isPrivateBrowsing ? .space(window.spaces.selectedSpaceID) : .privateBrowsing)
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
        openTab(tabID, picturing: false)
    }

    func prepareSplitCardPages() {
        pages.select()
        for member in presentedSplitMembers { pages.prepareResidentPage(for: member.id) }
    }
}

extension MobileBrowserRootModel: BrowserWindowRootModel {}
