import SwiftUI

/// The window a command acts on, and what its scene does for it.
@MainActor
struct MobileBrowserCommandContext {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    /// Which way the cards are laid out, so a command that names a side of the
    /// screen resolves to the right member. See `BrowserSplitCardMoveDirection`.
    let layoutDirection: LayoutDirection
    let toggleSidebar: () -> Void
    let togglePrivateBrowsing: () -> Void
    let openInPrivateBrowsing: ((URL) -> Void)?

    var browser: BrowserStore { model.browser }
    var activePeekRequest: BrowserPeekRequest? {
        transientBrowsing.peekRequests.last { $0.isSelected(in: browser) }
    }
    var activePeekPage: MobileBrowserPage? {
        guard let request = activePeekRequest else { return nil }
        return model.pages.host.peekPage(over: request.sourceTabID, where: { $0 == request })
    }
    var showsPeek: Bool { activePeekRequest != nil }
    var page: MobileBrowserPage? { showsPeek ? activePeekPage : model.selectedPage }
    var isPrivate: Bool { browser.isPrivateBrowsing }
    var canStepBack: Bool {
        guard !model.selectedSpaceIsLocked, model.presentation.sheet == nil, !model.presentation.isKeyboardShown else {
            return false
        }
        return showsPeek ? page?.live.canGoBack == true : model.canStepBack
    }

    func stepBack() {
        guard canStepBack else { return }
        if showsPeek {
            page?.goBack()
        } else {
            model.stepBack()
        }
    }

    private var assignment: BrowserSpaceRuntimeAssignment? {
        browser.shownSpace.map(BrowserSpaceRuntimeAssignment.init(space:))
    }

    private var showsTransientPage: Bool { showsPeek }

    // MARK: - Variables - Tabs

    var canCloseTab: Bool {
        if showsPeek { return true }
        guard !showsTransientPage, let tab = browser.shownTab, let space = browser.shownSpace else { return false }
        return !browser.closingLeavesOnlyTheWindow(tab.id, in: space.id)
    }

    var canArchiveTab: Bool { !showsTransientPage && browser.allows(.archiveTab) }

    /// Whether the Space the window shows holds another tab.
    var hasOtherTabs: Bool { (browser.shownSpace?.tabs.models.count ?? 0) > 1 }

    /// Whether this window has another tab or split to jump to.
    var canJumpToRecentTab: Bool { browser.recentTabItems().count >= 2 }

    /// The shown page's translation, outside Reader.
    var translation: BrowserPageTranslation? {
        page?.readerModeState.isActive == true ? nil : page?.translation
    }

    var blockingSwitch: SiteContentBlockingSwitch? {
        SiteContentBlockingSwitch(core: browser.core, spaceID: browser.shownSpace?.id, url: page?.live.documentURL)
    }

    var blockedElements: BrowserBlockedElements? {
        page.map { BrowserBlockedElements(core: browser.core, pageURL: $0.live.documentURL) }
    }

    // MARK: - Actions - Tabs

    /// Runs `change` on the window's tabs, and shows what it left them as.
    func change(_ change: (BrowserStore) -> Bool) {
        guard change(browser) else { return }
        model.pages.reconcile()
        model.pages.select()
    }

    /// Pins or unpins the tab the window shows, and tells the person why the
    /// core refused it, such as a full pinned section.
    func togglePin() {
        guard let tab = browser.shownTab else { return }
        do throws(Rejection) {
            guard try browser.togglePin(tab.id) else { return }
        } catch {
            BrowserNoticeCenter.shared.post(.failure(error.explanation))
            return
        }
        change { _ in true }
    }

    /// Moves the shown tab into Saved Tabs, or a saved one back to Current
    /// Tabs, as the sidebar's Save and Move to Current Tabs do.
    func toggleSaved() {
        guard let tab = browser.shownTab, !tab.isStartPage else { return }
        _ = browser.moveTab(tab.id, to: tab.placement == .saved ? .current : .saved)
    }

    func closeTab() {
        if let request = activePeekRequest {
            transientBrowsing.dismissPeek(request)
            return
        }
        guard canCloseTab, let tab = browser.shownTab, let space = browser.shownSpace else { return }
        change { browser in
            // A saved or pinned tab puts its page away, which the page host
            // follows once the core records it.
            if tab.placement.isDurable {
                return BrowserDurableTabCloseAction(browser: browser, spaceAccess: model.spaceAccess).perform(
                    BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
            }
            if tab.surface == .startPage {
                browser.closeTab(tab.id)
                return true
            }
            return browser.archiveSelectedTab() != nil
        }
    }

    func clearTabs(keepingShownTab: Bool) {
        change { $0.clearShownSpaceTabs(accessController: model.spaceAccess, keepingShownTab: keepingShownTab) }
    }

    /// Collapses every open folder of the shown Space, with the sidebar's
    /// disclosure motion.
    func collapseAllFolders() {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .spring(response: 0.22, dampingFraction: 0.9)) {
            _ = browser.collapseShownSpaceFolders(accessController: model.spaceAccess)
        }
    }

    /// Shows the tab or Space a numbered command leads to.
    func select(_ selection: NumberedSelection, as target: NumberedSelectionTarget) {
        change { browser in
            if target == .space {
                browser.selectSpace(selection.spaceID)
                return browser.selectedSpaceID == selection.spaceID
            }
            guard let tabID = selection.tabID, browser.shownSpace?.shownTab(tabID) != nil else { return false }
            browser.selectTab(tabID)
            return true
        }
    }

    // MARK: - Actions - Split View

    /// Moves focus one card along the presented run and wraps at both ends.
    ///
    /// Wrapping, unlike the toolbar swipe: a repeated chord reads as cycling
    /// through the cards, where a repeated spatial gesture reads as a direction
    /// and should stop at the edge.
    func focusSplitCard(offset: Int) {
        let members = browser.shownCards
        guard members.count > 1, let index = members.firstIndex(where: { $0.id == browser.shownTab?.id }) else {
            return
        }
        change { browser in
            browser.selectTab(members[(index + offset + members.count) % members.count].id)
            return true
        }
    }

    /// Adds the next eligible tab in the selected tab's own section to its split,
    /// creating the group when there is none yet.
    func splitWithNextTab() {
        guard let space = browser.shownSpace, let tabID = browser.selectedTabID(in: space.id),
            let candidate = browser.nextSplitJoinCandidate
        else { return }
        change {
            $0.addTabToSplit(
                BrowserTabDragItem(tabID: candidate, spaceID: space.id, profileID: space.profileID), joining: tabID,
                at: nil)
        }
    }

    func canMoveSplitCard(_ direction: BrowserSplitCardMoveDirection) -> Bool {
        guard let assignment, let tabID = browser.selectedTabID(in: assignment.spaceID) else { return false }
        return browser.canMoveSplitMember(
            tabID, by: direction.memberOffset(layoutDirection: layoutDirection), matching: assignment)
    }

    /// Slides the focused card along its run, which leaves the selection and
    /// the pages on screen as they are.
    func moveSplitCard(_ direction: BrowserSplitCardMoveDirection) {
        guard let assignment, let tabID = browser.selectedTabID(in: assignment.spaceID) else { return }
        _ = browser.moveSplitMember(
            tabID, by: direction.memberOffset(layoutDirection: layoutDirection), matching: assignment)
    }

    /// Drops the focused card out of its split and leaves it an ordinary tab.
    func removeTabFromSplit() {
        guard let assignment, let tabID = browser.selectedTabID(in: assignment.spaceID) else { return }
        change { $0.removeTabFromSplit(tabID, matching: assignment) }
    }

    /// "Separate All Tabs": every card in the presented split becomes a tab.
    func separateSplitTabs() {
        guard let assignment, let tabID = browser.selectedTabID(in: assignment.spaceID) else { return }
        change { $0.dissolveSplit(containing: tabID, matching: assignment) }
    }

    // MARK: - Actions - Page

    func findOnPage() {
        if showsPeek {
            activePeekPage?.find.present()
        } else {
            model.findOnPage()
        }
    }

    /// Toggles content blocking for the page the window shows, which finishes
    /// on its own once the engine applies it.
    func toggleContentBlocking() {
        guard let blockingSwitch else { return }
        Task { await model.toggleAdBlocker(blockingSwitch) }
    }

    func showBlockedElements() {
        guard let page, let blockedElements else { return }
        Task {
            await blockedElements.show(
                in: page.cosmeticFilters, refresh: { await model.pages.reloadContentBlocking() },
                reload: { page.reload() })
        }
    }

    /// Clears what the active page's site keeps in `category`, reloads it, and
    /// says how it went.
    func clearSiteData(_ category: BrowsingDataCategory) {
        guard let page else { return }
        Task {
            guard
                let cleared = await page.clearSiteData(
                    [category], ephemeral: model.pages.usesEphemeralWebsiteDataStores)
            else { return }
            model.pages.notices.show(.siteData(category, cleared: cleared))
        }
    }

    /// Opens the active page's address in private browsing.
    func openPageInPrivateBrowsing() {
        guard let url = page?.live.documentURL, ExternalWebLink.accepts(url) else { return }
        openInPrivateBrowsing?(url)
    }
}
