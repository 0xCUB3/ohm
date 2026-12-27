import Foundation
import Observation
import SwiftUI

// MARK: - Types

enum MobileTabsPlace: Hashable {
    case privateBrowsing
    case space(UUID)
}

struct MobileChatTabReturn: Equatable {
    let chatID: UUID
    let spaceID: UUID
    let openedTabID: UUID
    var originTabID: UUID?
    var isDismissed = false
}

struct MobileAskPageReturn: Equatable {
    let tabID: UUID
    let spaceID: UUID
    let chatID: UUID?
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
    private(set) var presentation = BrowserPresentation()
    @ObservationIgnored private let window: MobileBrowserWindowContext
    @ObservationIgnored private(set) lazy var overview = OrbitMobileOverviewTransition(model: self)
    var tabPictures: MobileTabPictures { window.tabPictures }
    var startsInOverview: Bool { window.startsInOverview }
    let askFinder = OrbitAskFinder()
    let askQuoting = OrbitAskQuoting()
    var isWide = false
    var chatTabReturn: MobileChatTabReturn?
    var askPageReturn: MobileAskPageReturn?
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
        if startsInOverview { _ = presentation.apply(.showOverview) }
    }
}

// MARK: - Presentation

extension MobileBrowserRootModel {
    func send(_ event: BrowserPresentation.Event) {
        followSelection()
        apply(event)
    }

    func followSelection() {
        let previousPlace = presentation.place
        let wasAsking = presentation.isAsking
        let previousThreadID = presentation.threadID
        let destination = BrowserPresentation.Place(
            spaceID: browser.shownSpace?.id ?? browser.selectedSpaceID, tabID: browser.shownTab?.id,
            isLocked: selectedSpaceIsLocked,
            canAsk: !browser.isPrivateBrowsing && OhmAIFeatures.shared.isEnabled)
        let shouldCloseAsking = trackChatTabFlow(
            from: previousPlace, wasAsking: wasAsking, threadID: previousThreadID, to: destination)
        apply(.moved(to: destination))
        if shouldCloseAsking { apply(.close) }
    }

    private var askDraftKey: UUID? {
        (!browser.isPrivateBrowsing && OhmAIFeatures.shared.isEnabled)
            ? (presentation.threadID ?? browser.shownSpace?.id) : nil
    }

    private func apply(_ event: BrowserPresentation.Event) {
        let previousKey = askDraftKey
        var next = presentation
        let effects = next.apply(event)
        if next != presentation { presentation = next }
        if !browser.isPrivateBrowsing, OhmAIFeatures.shared.isEnabled {
            switch event {
            case .typedPrompt(let text): askStore?.setDraft(text, for: askDraftKey)
            case .accepted(_, let threadID):
                if let previousKey, previousKey != threadID { askStore?.setDraft("", for: previousKey) }
                askStore?.setDraft("", for: threadID)
                if let spaceID = browser.shownSpace?.id { askStore?.setDraft("", for: spaceID) }
            case .ask, .openThread: restoreDraft()
            default: if askDraftKey != previousKey { restoreDraft() }
            }
        }
        for effect in effects { perform(effect) }
    }

    private func restoreDraft() {
        guard presentation.draft.isEmpty, let key = askDraftKey, let saved = askStore?.draft(for: key),
            !saved.isEmpty
        else { return }
        var restored = presentation
        _ = restored.apply(.typedPrompt(saved))
        presentation = restored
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
    func selectTab(_ id: UUID) { openTab(id, picturing: true) }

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

    func openSettings(section: OrbitSettingsView.SectionID = .general) { send(.present(.settings(section))) }

    func selectSpace(_ id: UUID) {
        picturePage()
        browser.selectSpace(id)
        synchronizeSelection()
    }

    func closeTab(_ id: UUID) {
        guard browser.closeTab(id) else { return }
        tabPictures.forget(tab: id)
        if chatTabReturn?.openedTabID == id || chatTabReturn?.originTabID == id { chatTabReturn = nil }
        if askPageReturn?.tabID == id { askPageReturn = nil }
        synchronizeSelection()
    }

    func closeAllTabs() {
        guard browser.clearShownSpaceTabs(accessController: spaceAccess, keepingShownTab: false) else { return }
        chatTabReturn = nil
        askPageReturn = nil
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
        (pages.activePage?.tabID == targetID ? pages.activePage : page)?.reload()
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
    }

    private func livePage(for tabID: UUID, in space: SpaceModel) -> MobileBrowserPage? {
        if pages.activePage?.tabID == tabID { return pages.activePage }
        return pages.residentPage(matching: .init(tabID: tabID, spaceID: space.id, profileID: space.profileID))
    }

    private func picturePage() {
        guard let page = selectedPage, presentation.surface != .overview || tabPictures[page.tabID] == nil else {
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
