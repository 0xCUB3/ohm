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
    let layoutPersistence: BrowserWindowLayoutPersistence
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

    var sidebarWidthTransaction: BrowserSidebarWidthTransaction
    var splitWidthTransaction = BrowserSplitWidthTransaction(persistedFractions: [1])
    let extensionSidePanel = BrowserExtensionSidePanelHost()

    init(
        browser: BrowserStore,
        pages: BrowserPagePool,
        chrome: BrowserChromeState,
        spaceAccess: BrowserSpaceAccessController,
        windowState: BrowserWindowStateStore?,
        startupBehavior: StartupBehavior,
        persistedSidebarWidth: CGFloat
    ) {
        self.browser = browser
        self.pages = pages
        self.chrome = chrome
        self.spaceAccess = spaceAccess
        self.windowState = windowState
        layoutPersistence = BrowserWindowLayoutPersistence(windowState: windowState)
        self.startupBehavior = startupBehavior
        sidebarWidthTransaction = BrowserSidebarWidthTransaction(persistedWidth: persistedSidebarWidth)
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
        windowState?.captureSidebar(
            width: Double(sidebarWidth),
            isPresented: chrome.columnVisibility != .detailOnly
        )
        guard !isPrepared, !isPreparingBrowser else { return }
        isPreparingBrowser = true
        defer { isPreparingBrowser = false }

        if startupBehavior == .showStartPage {
            browser.presentStartPageForLaunch()
            address = ""
        }
        if !selectedSpaceIsLocked, pages.showsOnlyNativeContent {
            defersContentBlocking = true
            isPrepared = true
            synchronizeSelection()
            return
        }
        await pages.prepareContentBlocking()
        isPrepared = true
        await pages.reconcileContentBlocking()
        synchronizeSelection()
    }

    @discardableResult
    func prepareDeferredContentBlocking() -> Bool {
        guard defersContentBlocking, !pages.showsOnlyNativeContent else { return false }
        defersContentBlocking = false
        Task { [self] in
            await pages.prepareContentBlocking()
            await pages.reconcileContentBlocking()
            synchronizeSelection()
        }
        return true
    }

    func reconcilePages() {
        pages.reconcile()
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

    var windowTitle: String {
        guard let space = browser.shownSpace, !spaceAccess.isLocked(space), let tab = browser.shownTab else {
            return ProductIdentity.name
        }
        return BrowserWindowTitle.resolve(tab: tab, page: selectedPage)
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

    /// True when the active window surface is the unified New Tab / Ask Home canvas
    /// (non-private, unlocked Space showing an empty Space, Start Page, or Ask tab).
    var isShowingAskSurface: Bool {
        guard !browser.isPrivateBrowsing, !selectedSpaceIsLocked else { return false }
        guard let tab = browser.shownTab else { return true }
        return tab.isStartPage || tab.nativeView == .ask
    }

    func openNewTab() {
        if !browser.isPrivateBrowsing, !selectedSpaceIsLocked {
            if browser.shownTab?.isStartPage != true {
                _ = browser.openNewTab()
                pages.select()
            }
            chrome.openNewTab(isStartPageSelected: true)
            return
        }
        chrome.openNewTab(isStartPageSelected: browser.shownTab?.surface == .startPage)
    }

    func submitAddress() {
        let input = address
        if browser.shownTab?.surface.showsPage == false {
            guard browser.navigateSelectedTab(to: input) else { return }
            pages.select()
        } else {
            pages.select()
            guard pages.navigate(to: input) else { return }
        }
        address = (selectedPage?.live.displayURL ?? browser.shownTab?.address)?.absoluteString ?? input
        isAddressEditing = false
        AddressFocusAction.resign()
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
        if prepareDeferredContentBlocking() {
            showAddressAtOnce(browser.shownTab?.url ?? "")
            return
        }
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
