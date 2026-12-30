import Foundation
import Observation
import SwiftUI

@Observable
@MainActor
final class BrowserRootModel {
    let browser: BrowserStore
    let pages: BrowserPagePool
    let chrome: BrowserChromeState
    let spaceAccess: BrowserSpaceAccessController
    let windowState: BrowserWindowStateStore?
    var windowID: UUID { windowState?.id ?? pages.windowID }
    let startupBehavior: StartupBehavior

    var address = ""
    var isAddressEditing = false
    var isPrepared = false
    var isBrowserPrepared: Bool { isPrepared && !defersContentBlocking }
    @ObservationIgnored private var isPreparingBrowser = false
    @ObservationIgnored private var defersContentBlocking = false

    var isWindowFocused: Bool {
        get { observed(\.isWindowFocusedStorage, as: \.isWindowFocused) }
        set { publish(newValue, into: \.isWindowFocusedStorage, as: \.isWindowFocused) }
    }
    @ObservationIgnored private var isWindowFocusedStorage = true

    @ObservationIgnored private(set) lazy var isWindowFocusedBinding = Binding<Bool>(
        get: { @MainActor [weak self] in self?.isWindowFocused ?? false },
        set: { @MainActor [weak self] isFocused in
            guard let self, self.isWindowFocused != isFocused else { return }
            self.isWindowFocused = isFocused
            if isFocused { self.registerForNotices() }
        }
    )

    var chromeOwnsFocus: Bool {
        !isWindowFocused || isAddressEditing || chrome.isCommandPalettePresented
    }

    let extensionSidePanel = BrowserExtensionSidePanelHost()
    /// The Space the window makes or edits in a sheet.
    var spaceSheet: SpaceSheet.Subject?

    init(
        browser: BrowserStore,
        pages: BrowserPagePool,
        chrome: BrowserChromeState,
        spaceAccess: BrowserSpaceAccessController,
        windowState: BrowserWindowStateStore?,
        startupBehavior: StartupBehavior
    ) {
        self.browser = browser
        self.pages = pages
        self.chrome = chrome
        self.spaceAccess = spaceAccess
        self.windowState = windowState
        self.startupBehavior = startupBehavior
        _ = isWindowFocusedBinding
        registerForNotices()
        browser.clearUndo = self
    }

    private func registerForNotices() {
        BrowserNoticeCenter.shared.register(chrome.notices) { [weak self] in self?.isWindowFocused == true }
    }
}

// MARK: - Lifecycle

extension BrowserRootModel {
    func prepareBrowser() async {
        windowState?.captureSidebar(isPresented: chrome.columnVisibility != .detailOnly)
        guard !isPrepared, !isPreparingBrowser else { return }
        isPreparingBrowser = true
        defer { isPreparingBrowser = false }

        if startupBehavior == .showStartPage {
            browser.presentStartPageForLaunch()
            address = ""
        }

        // A page waits for its content rules itself, a moment at most, so the
        // window never waits for them, nor compiles them before it shows one.
        defersContentBlocking = !selectedSpaceIsLocked && pages.showsOnlyNativeContent
        isPrepared = true
        synchronizeSelection()
        // As in Safari, a window on the Start Page is ready to type in. One with no tab shows it too.
        if !selectedSpaceIsLocked, (browser.shownTab?.surface ?? .startPage) == .startPage { chrome.openLocation() }
        if !defersContentBlocking { await pages.reconcileContentBlocking() }
    }

    /// Compiles content blocking's rules once the window first shows a web
    /// page, which waits for them itself.
    func prepareDeferredContentBlocking() {
        guard defersContentBlocking, !pages.showsOnlyNativeContent else { return }
        defersContentBlocking = false
        Task { await pages.reconcileContentBlocking() }
    }

    func hostWindowFocusChanged(_ isFocused: Bool) {
        guard !pages.publishesPageMetadataCentrally else { return }
        pages.setWindowFocused(isFocused)
    }
}

// MARK: - Page Synchronization & Navigation

extension BrowserRootModel {
    private var selectedPage: BrowserPage? {
        guard let space = browser.shownSpace, !spaceAccess.isLocked(space),
            let assignment = browser.shownTabAssignment
        else { return nil }
        return pages.activePage(matching: assignment)
    }

    /// What the Dock and the Window menu call this window: its page, after its Space where there are several. The
    /// window itself shows no title. A private window and a locked Space name neither.
    var windowTitle: String {
        guard !browser.isPrivateBrowsing else { return String(localized: "Private") }
        guard let space = browser.shownSpace, !spaceAccess.isLocked(space) else { return ProductIdentity.name }
        let title =
            browser.shownTab.map { BrowserWindowTitle.resolve(tab: $0, page: selectedPage) } ?? ProductIdentity.name
        let name = space.settings.name
        guard browser.spaceModels.count > 1, !name.isEmpty, name != title else { return title }
        return title.isEmpty ? name : "\(name) · \(title)"
    }

    var selectionSnapshot: BrowserRootSelectionSnapshot {
        BrowserRootSelectionSnapshot(tabID: browser.shownTab?.id, spaceID: browser.selectedSpaceID)
    }

    func synchronizePageMetadata() {
        guard !isAddressEditing, !selectedSpaceIsLocked, let page = selectedPage else { return }
        if let peekPage = pages.peekPage {
            guard let url = peekPage.live.displayURL else { return }
            address = url.absoluteString
            return
        }
        address = (page.live.displayURL ?? browser.shownTab?.address)?.absoluteString ?? ""
    }

    var isShowingAskSurface: Bool {
        Self.offersAsk(in: browser, access: spaceAccess) && browser.shownTab?.nativeView == .ask
    }

    /// Whether what `browser` shows can go to Ask. A private window, a locked Space and Ohm without AI can't.
    static func offersAsk(in browser: BrowserStore, access: BrowserSpaceAccessController) -> Bool {
        OhmAIFeatures.shared.isEnabled && !browser.isPrivateBrowsing
            && browser.shownSpace.map(access.isLocked) != true
    }

    func canUseAsk(through ohm: OhmIntelligenceHost?) -> Bool {
        ohm != nil && Self.offersAsk(in: browser, access: spaceAccess)
    }

    /// Whether another Mac's screen is there to view, from anywhere but a private window or a locked Space.
    func canViewScreen(through ohm: OhmIntelligenceHost?) -> Bool {
        !browser.isPrivateBrowsing && !selectedSpaceIsLocked
            && ohm?.intelligence?.deviceLink.pairedMacs.contains(where: \.isReachable) == true
    }

    func openNewTab() {
        chrome.openNewTab(in: browser, pages: pages, spaceAccess: spaceAccess)
    }

    func synchronizeAfterSelectionChange() {
        guard isPrepared else { return }
        isAddressEditing = false
        AddressFocusAction.resign(
            keepingFocusIn: browser.shownTabAssignment.flatMap(pages.presentedPage(matching:))?.nativeView)
        synchronizeSelection()
    }

    func synchronizeAfterSpaceChange() {
        guard isPrepared else { return }
        isAddressEditing = false
        AddressFocusAction.resign()
        if selectedSpaceIsLocked || !pages.isPresentingSelection() {
            if selectedSpaceIsLocked {
                pages.deactivatePagePresentation()
            } else {
                pages.selectSpace(accessController: spaceAccess)
            }
            showAddressAtOnce(selectedSpaceIsLocked ? "" : browser.shownTab?.url ?? "")
            return
        }
        showAddressAtOnce(browser.shownTab?.url ?? "")
    }

    func synchronizeAfterLockChange() {
        guard isPrepared else { return }
        synchronizeSelection()
    }

    func synchronizeSelection() {
        browser.consumeMovedTabActivation()
        guard !selectedSpaceIsLocked else {
            pages.deactivatePagePresentation()
            showAddressAtOnce("")
            return
        }
        prepareDeferredContentBlocking()
        if browser.shownTab?.surface.showsPage != true, browser.shownCards.count < 2 {
            pages.leavePagePresentation()
        } else {
            pages.select()
        }
        showAddressAtOnce(browser.shownTab?.url ?? "")
    }

    private func showAddressAtOnce(_ value: String) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { address = value }
    }

    func focusSplitCard(_ tabID: UUID) {
        guard tabID != browser.shownTab?.id,
            presentedSplitMembers.contains(where: { $0.id == tabID })
        else { return }
        browser.selectTab(tabID)
    }

    func commandActions(windows: BrowserMacWindows?, layoutDirection: LayoutDirection) -> BrowserCommandActions {
        BrowserCommandActions(
            browser: browser, pages: pages, chrome: chrome, windows: windows, spaceAccess: spaceAccess,
            targetWindowID: windowID, layoutDirection: layoutDirection)
    }

    func paletteDidCommit() {
        pages.select()
        address = browser.shownTab?.url ?? ""
    }
}

extension BrowserRootModel: BrowserWindowRootModel {}
extension BrowserRootModel: BrowserStoreFirstObservable {}
