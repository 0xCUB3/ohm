import AppKit
import SwiftUI

// MARK: - Types

/// The commands of the window a view is in, as its menu bar runs them, with the keys the person set.
struct BrowserWindowCommands {
    let actions: BrowserCommandActions
    let shortcuts: BrowserShortcutStore?
}

extension EnvironmentValues {
    @Entry var browserWindowCommands: BrowserWindowCommands? = nil
}

/// Every command Ohm's Mac shell can run, shared by the menu bar and command palette.
@MainActor
struct BrowserCommandActions: BrowserNumberedSelectionPerformer {
    // MARK: - Variables

    let browser: BrowserStore
    let pages: BrowserPagePool
    let chrome: BrowserChromeState
    let windows: BrowserMacWindows?
    var spaceAccess: BrowserSpaceAccessController
    var targetWindowID: UUID?
    var quickWindowPage: BrowserPage?
    var layoutDirection: LayoutDirection = .leftToRight

    var commandPage: BrowserPage? { quickWindowPage ?? pages.commandPage }
    var shownPage: BrowserPage? { quickWindowPage ?? pages.activePage }
    var commandPageShowsSite: Bool { commandPage?.live.displayURL?.host()?.isEmpty == false }
    var canFind: Bool { commandPageSupports(.find) }
    var canFindAgain: Bool { commandPageSupports(.find) && commandPage?.canFindAgain == true }
    var hasCommandPage: Bool { commandPage?.live.documentURL != nil }
    var defaultZoom: CGFloat { CGFloat(browser.core.state.pagePreferences.defaultZoom) }
    var canZoom: Bool { commandPageSupports(.zoom) }
    var numberedSelections: [ShortcutCommand: NumberedSelection] {
        browser.core.numberedSelections(windowID: browser.windowID)
    }
    var presentedSplitMembers: [TabStateModel] { browser.shownCards }
    var canCollapseAllFolders: Bool { browser.canCollapseShownSpaceFolders(accessController: spaceAccess) }

    var shownPageSpace: SpaceModel? {
        guard let page = quickWindowPage else { return browser.shownSpace }
        return browser.spaceModel(
            matching: BrowserSpaceRuntimeAssignment(spaceID: page.spaceID, profileID: page.profileID))
    }

    private var activeSplitTarget: (tabID: UUID, space: SpaceModel, assignment: BrowserSpaceRuntimeAssignment)? {
        guard let space = browser.shownSpace, let tabID = browser.selectedTabID(in: space.id) else { return nil }
        return (tabID, space, BrowserSpaceRuntimeAssignment(space: space))
    }

    // MARK: - Actions - Dispatch

    func perform(_ command: ShortcutCommand) { _ = runCommand(command, alwaysDismiss: false) }
    func performFromPalette(_ command: ShortcutCommand) -> Bool { runCommand(command, alwaysDismiss: true) }

    func canPerform(_ command: ShortcutCommand) -> Bool {
        guard let action = BrowserMacCommand.of(command) else { return false }
        return windowAllows(action, command) && action.isAvailable(self, command)
    }

    /// Keep the titles that agents can invoke independent of display preferences.
    func displayMenuTitle(of command: ShortcutCommand) -> LocalizedStringResource? {
        if let title = BrowserMacCommand.of(command)?.clankerTitle, AgentTerminology.shared.clankerMode {
            return title(self)
        }
        return menuTitle(of: command)
    }

    func menuTitle(of command: ShortcutCommand) -> LocalizedStringResource? {
        BrowserMacCommand.of(command)?.title(self)
    }

    func isOn(_ command: ShortcutCommand) -> Bool? { BrowserMacCommand.of(command)?.isOn(self) }
    func select(_ selection: NumberedSelection) { selection.select(on: self) }

    private func runCommand(_ command: ShortcutCommand, alwaysDismiss: Bool) -> Bool {
        guard let action = BrowserMacCommand.of(command), windowAllows(action, command),
            action.isAvailable(self, command)
        else { return false }
        if alwaysDismiss || !action.managesPalette { chrome.dismissCommandPalette() }
        action.run(self, command)
        return true
    }

    private func windowAllows(_ action: BrowserMacCommand, _ command: ShortcutCommand) -> Bool {
        quickWindowPage == nil ? browser.allows(command) : action.actsOnPage
    }

    // MARK: - Actions - Capabilities

    var pictureInPicture: (any BrowserPagePictureInPictureController)? {
        guard browser.core.state.setupCompleted != false, let space = shownPageSpace, !spaceAccess.isLocked(space)
        else {
            return nil
        }
        // A floating player owns the toggle even while another tab has focus.
        // Check the live snapshot before asking an engine about its player.
        for page in pages.livePages where page.live.media.contains(.pictureInPicture) {
            guard let source = browser.spaceModel(page.spaceID), !spaceAccess.isLocked(source),
                let controller = page.pictureInPicture, controller.isPictureInPictureActive
            else { continue }
            return controller
        }
        return shownPage?.pictureInPicture
    }

    func togglePictureInPicture() {
        guard let controller = pictureInPicture, controller.canTogglePictureInPicture else { return }
        if controller.isPictureInPictureActive {
            controller.exitPictureInPicture()
        } else {
            controller.enterPictureInPicture()
        }
    }

    func presentFind() { commandPage?.presentFind() }
    func commandPageSupports(_ capability: EngineCapability) -> Bool { supports(capability, on: commandPage) }
    func supportsPageCapability(_ capability: EngineCapability) -> Bool { supports(capability, on: shownPage) }

    func supportsEngineCapability(_ capability: EngineCapability) -> Bool {
        shownPage?.pageEngine.registration.supports(capability)
            ?? browser.core.state.defaultEngineSupports(capability)
    }

    private func supports(_ capability: EngineCapability, on page: BrowserPage?) -> Bool {
        page?.live.documentURL != nil && page?.pageEngine.registration.supports(capability) == true
    }

    // MARK: - Actions - Windows

    func openNewTab() { chrome.openNewTab(in: browser, pages: pages, spaceAccess: spaceAccess) }
    func openNewWindow() { windows?.openNewWindow(beside: targetWindowID) }
    func openQuickWindow() { windows?.openNewQuickWindow(beside: targetWindowID) }
    func openPrivateWindow() { windows?.openPrivateWindow() }
    func closeKeyWindow() { NSApp.keyWindow?.performClose(nil) }

    func openBlankWindow() {
        guard !browser.isPrivateBrowsing, let space = browser.shownSpace, !spaceAccess.isLocked(space) else { return }
        windows?.open(
            .temporary(sourceWindowID: targetWindowID, assignment: BrowserSpaceRuntimeAssignment(space: space)),
            activation: .key)
    }

    /// An inline location editor belongs to the tab; only the other palettes intercept closing.
    func closeTabOrWindow() {
        if chrome.isCommandPalettePresented {
            let inline = chrome.isEditingLocation
            chrome.dismissCommandPalette()
            if !inline { return }
        }
        if pages.closePeek() { return }
        guard let space = browser.shownSpace, let tab = browser.tabToClose else { return closeKeyWindow() }
        if tab.placement.isDurable {
            selectPages(
                BrowserDurableTabCloseAction(browser: browser, spaceAccess: spaceAccess).perform(
                    BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)))
        } else {
            reconcileAndSelect(browser.closeTab(tab.id, in: space.id))
        }
    }

    // MARK: - Actions - Conditions

    var siteContentBlocking: SiteContentBlockingSwitch? {
        SiteContentBlockingSwitch(core: browser.core, spaceID: shownPageSpace?.id, url: shownPage?.live.documentURL)
    }
    var contentBlockingActionTitle: LocalizedStringResource {
        siteContentBlocking?.title ?? "Turn Off Blocking on This Site"
    }
    var pageEngineRows: [BrowserEngineRow] { shownPage?.corePage.engineRows ?? [] }
    var commandPageBlockedElements: BrowserBlockedElements {
        BrowserBlockedElements(core: browser.core, pageURL: commandPage?.live.displayURL)
    }

    // MARK: - Actions - Chrome

    func toggleSidebar() { chrome.toggleSidebar() }
    func openLocation() {
        guard quickWindowPage == nil else { return }
        chrome.openLocation(pages.shownAddress)
    }
    func copy(_ text: String) { chrome.copy(text) }

    /// Opens local documents as ordinary tabs using the active engine's supported archive format.
    func openFile() {
        guard let space = browser.shownSpace else { return }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let format = pages.activePage?.pageEngine.registration.archiveFormat ?? .registered
        let actions = self
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = format.openableContentTypes
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.title = String(localized: "Open File")
            panel.prompt = String(localized: "Open")
            let response =
                if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { panel.runModal() }
            guard response == .OK else { return }
            actions.openLocalDocuments(panel.urls, in: assignment)
        }
    }

    func openLocalDocuments(_ urls: [URL], in assignment: BrowserSpaceRuntimeAssignment) {
        var selected: URL?
        for url in urls where ExternalLocalDocument.accepts(url) {
            if browser.openNewTab(url: url, matching: assignment) != nil { selected = url }
        }
        guard let selected else { return }
        pages.select()
        pages.load(selected)
        chrome.dismissCommandPalette()
    }

    // MARK: - Actions - Page

    func chooseEngine(_ choice: MenuChoice) { shownPage?.choose(choice) }
    func copyPageLink() { copyLink { $0.copyPageLink() } }
    func copyPageLinkAsMarkdown() { copyLink { $0.copyPageLinkAsMarkdown() } }
    func zoomIn() { changeZoom { $0.zoomIn() } }
    func zoomOut() { changeZoom { $0.zoomOut() } }
    func resetZoom() { changeZoom { $0.resetZoom() } }

    func clearCommandPageSiteData(_ category: BrowsingDataCategory) {
        guard let page = commandPage else { return }
        Task { [chrome] in await page.clearSiteData(category) { chrome.showNotice($0) } }
    }

    func copyPageTitle() {
        guard let title = commandPage?.live.title, !title.isEmpty else { return }
        chrome.copy(title)
    }

    func openPageInPrivateWindow() {
        guard let url = commandPage?.live.documentURL else { return }
        windows?.openInPrivateWindow(url)
    }

    func toggleContentBlocking() {
        guard let page = shownPage else { return }
        OrbitAdBlockAction(core: browser.core, spaceID: page.spaceID, url: page.live.documentURL)?
            .perform(core: browser.core, pages: pages, targetPage: page)
    }

    func blockElement() {
        guard let page = commandPage else { return }
        Task { await page.pickElementToBlock() }
    }

    func showBlockedElements() {
        let elements = commandPageBlockedElements
        let filters = commandPage?.cosmeticFilters
        Task {
            await elements.show(
                in: filters, refresh: { await pages.reloadContentBlocking() }, reload: { pages.reload(.standard) })
        }
    }

    func reload(_ mode: BrowserPageReloadMode) {
        if let page = quickWindowPage ?? pages.peekPage { page.performReload(mode) } else { pages.reload(mode) }
    }

    private func copyLink(_ copy: (BrowserPage) -> Bool) {
        guard let page = commandPage, copy(page) else { return }
        chrome.showURLCopiedFeedback()
    }

    private func changeZoom(_ apply: (BrowserPage) -> Bool) {
        guard let page = commandPage else { return }
        _ = apply(page)
        let url = page.live.documentURL
        chrome.showPageZoomFeedback(page.pageZoom, defaultZoom: defaultZoom) { [weak page] in
            guard let page, commandPage === page, page.live.documentURL == url else { return }
            resetZoom()
        }
    }

    // MARK: - Actions - Tabs

    func toggleSelectedTabPinned() {
        guard let tab = browser.shownTab else { return }
        do throws(Rejection) {
            selectPages(try browser.togglePin(tab.id))
        } catch {
            BrowserNoticeCenter.shared.post(.failure(error.explanation))
        }
    }

    func toggleSelectedTabSaved() {
        guard let tab = browser.shownTab, !tab.isStartPage else { return }
        selectPages(browser.moveTab(tab.id, to: tab.placement == .saved ? .current : .saved))
    }

    func returnSelectedTabToSavedAddress() {
        guard let assignment = browser.shownTabAssignment,
            let savedURL = browser.shownTab?.savedURL.flatMap(URL.init(address:))
        else { return }
        browser.selectTab(assignment.tabID)
        pages.select()
        if let page = pages.activePage(matching: assignment) {
            page.load(savedURL)
        } else {
            _ = pages.load(savedURL)
        }
    }

    func duplicateSelectedTab() { reconcileAndSelect(browser.duplicateSelectedTab() != nil) }
    func reopenClosedTab() { selectPages(browser.reopenClosedTab()) }
    func archiveSelectedTab() { reconcileAndSelect(browser.archiveSelectedTab() != nil) }
    func selectPreviousTab() { selectAdjacentTab(.previous) }
    func selectNextTab() { selectAdjacentTab(.next) }
    func selectMostRecentTab() { selectPages(browser.showMostRecentTab()) }
    func selectLeastRecentTab() { selectPages(browser.showLeastRecentTab()) }
    func selectAdjacentTab(_ direction: AdjacentDirection) { selectPages(browser.selectAdjacentTab(direction) != nil) }

    func clearCurrentTabs(keepingShownTab: Bool) {
        reconcileAndSelect(
            browser.clearShownSpaceTabs(accessController: spaceAccess, keepingShownTab: keepingShownTab))
    }

    func collapseAllFolders() {
        let motion: Animation? =
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil : .spring(response: 0.22, dampingFraction: 0.9)
        withAnimation(motion) { _ = browser.collapseShownSpaceFolders(accessController: spaceAccess) }
    }

    func selectTab(_ tabID: UUID?, in spaceID: UUID) {
        guard let tabID, spaceID == browser.selectedSpaceID else { return }
        browser.selectTab(tabID)
        pages.select()
    }

    private func selectPages(_ performed: Bool) { if performed { pages.select() } }
    private func reconcileAndSelect(_ performed: Bool) {
        guard performed else { return }
        pages.reconcile()
        pages.select()
    }

    // MARK: - Actions - Split View

    func splitWithNextTab() {
        guard let target = activeSplitTarget, let candidate = browser.nextSplitJoinCandidate else { return }
        selectPages(
            browser.addTabToSplit(
                BrowserTabDragItem(
                    tabID: candidate, spaceID: target.space.id, profileID: target.space.profileID),
                joining: target.tabID, at: nil))
    }

    /// Moves focus one card along the presented run and wraps at both ends.
    func focusAdjacentSplitCard(offset: Int) {
        let members = presentedSplitMembers
        guard members.count > 1, let selectedTabID = browser.shownTab?.id,
            let index = members.firstIndex(where: { $0.id == selectedTabID })
        else { return }
        browser.selectTab(members[(index + offset % members.count + members.count) % members.count].id)
        pages.select()
    }

    func canMoveFocusedSplitCard(_ direction: BrowserSplitCardMoveDirection) -> Bool {
        canMoveFocusedSplitCard(offset: direction.memberOffset(layoutDirection: layoutDirection))
    }

    func moveFocusedSplitCard(_ direction: BrowserSplitCardMoveDirection) {
        moveFocusedSplitCard(offset: direction.memberOffset(layoutDirection: layoutDirection))
    }

    func canMoveFocusedSplitCard(offset: Int) -> Bool {
        guard let target = activeSplitTarget else { return false }
        return browser.canMoveSplitMember(target.tabID, by: offset, matching: target.assignment)
    }

    /// No `pages.select()` afterwards: selection and visible cards stay identical; only member order shifts.
    func moveFocusedSplitCard(offset: Int) {
        guard let target = activeSplitTarget else { return }
        browser.moveSplitMember(target.tabID, by: offset, matching: target.assignment)
    }

    func removeSelectedTabFromSplit() {
        guard let target = activeSplitTarget else { return }
        selectPages(browser.removeTabFromSplit(target.tabID, matching: target.assignment))
    }

    func separateSplitTabs() {
        guard let target = activeSplitTarget else { return }
        selectPages(browser.dissolveSplit(containing: target.tabID, matching: target.assignment))
    }

    // MARK: - Actions - Spaces

    func selectPreviousSpace() { selectAdjacentSpace(.previous) }
    func selectNextSpace() { selectAdjacentSpace(.next) }

    func selectAdjacentSpace(_ direction: AdjacentDirection) {
        guard browser.selectAdjacentSpace(direction) != nil else { return }
        pages.selectSpace(accessController: spaceAccess)
    }

    func selectSpace(_ spaceID: UUID) {
        let previousSpaceID = browser.selectedSpaceID
        browser.selectSpace(spaceID)
        guard browser.selectedSpaceID != previousSpaceID else { return }
        pages.selectSpace(accessController: spaceAccess)
    }
}
