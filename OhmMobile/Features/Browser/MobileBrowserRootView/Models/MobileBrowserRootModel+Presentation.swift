import Foundation

// MARK: - Actions - Presentation

extension MobileBrowserRootModel {
    /// The address the field stands for: the page's, or none on a tab that
    /// has no page.
    var shownAddress: String {
        guard !selectedSpaceIsLocked, browser.shownTab?.surface == .webPage else { return "" }
        return selectedPage?.live.displayURL?.absoluteString ?? browser.shownTab?.url ?? ""
    }

    /// What the address bar calls the shown tab.
    var addressTitle: String {
        if selectedSpaceIsLocked { return String(localized: "Locked Space") }
        guard let tab = browser.shownTab else { return String(localized: "Search or enter website") }
        if tab.surface == .webPage, let page = selectedPage {
            if let host = OrbitMobileTokens.displayHost(for: page.live.displayURL) { return host }
            if !page.live.title.isEmpty { return page.live.title }
        }
        return addressTitle(for: tab)
    }

    /// What the address bar calls `tab` before its page is the shown one.
    func addressTitle(for tab: TabStateModel) -> String {
        if OrbitMobileTokens.isStartSurface(tab) { return String(localized: "Search or enter website") }
        if tab.nativeView != .ask, let host = OrbitMobileTokens.displayHost(for: tab.url.flatMap(URL.init(string:))) {
            return host
        }
        return OrbitMobileTokens.title(for: tab, chat: shownChat)
    }

    /// Whether what the person types opens in the shown tab: a page or the
    /// Start Page gives way to it, and a native tab such as Ask stays.
    var opensInShownTab: Bool {
        guard let tab = browser.shownTab else { return false }
        return tab.surface == .webPage || OrbitMobileTokens.isStartSurface(tab)
    }

    func editAddress() {
        send(.search(address: shownAddress, inNewTab: !opensInShownTab))
    }

    func switchToSearch() {
        send(.switchToSearch(address: shownAddress, inNewTab: !opensInShownTab))
    }

    /// Asks about the page when there is one: from the address field, or in a wide window beside the chats, with one
    /// tap to any of them.
    func startAsking() {
        startAsking(attachingPage: nil)
    }

    /// Asks about the page when `attachingPage` is true, or without it when false; `nil` follows
    /// `attachesPageByDefault`. In a wide window this opens an Ask tab and attaches the page there.
    func startAsking(attachingPage: Bool?) {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing, !selectedSpaceIsLocked else { return }
        _ = ohm?.activate()
        ensureLocalProvidersLoaded()
        if let space = browser.shownSpace, let shown = browser.shownTab, shown.surface == .webPage {
            askPageReturn = MobileAskPageReturn(tabID: shown.id, spaceID: space.id, chatID: nil)
        }
        let shownPage = browser.shownTab?.surface == .webPage ? browser.shownTab : nil
        let shouldAttach = attachingPage ?? attachesPageByDefault
        let page = shouldAttach ? shownPage : nil
        send(.ask(attachingPage: page != nil))
        guard isWide else { return }
        openAskTab()
        if let page { attachTab(page.id) }
    }

    /// Asks `question` from the address field. With another prompt left unsent
    /// both stay in the field, since sending would send that one too.
    func ask(_ question: String) {
        send(.typedSearch(question))
        startAsking()
        if !question.isEmpty, presentation.draft == question { sendPrompt() }
    }

    /// Opens a tab and, when it is the Start Page, starts a search on it.
    func openNewTabAndSearch() {
        guard !selectedSpaceIsLocked else { return }
        openNewTab()
        send(.search(address: "", inNewTab: !opensInShownTab))
    }

    /// The tabs a swipe along the address goes through, none of them a locked Space's.
    var neighboringTabs: [TabStateModel] {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return [] }
        return OrbitUnboxedTabListView.orderedTabs(in: space)
    }

    /// Whether past the last of `tabs` comes a new one, unless that one is empty.
    func canAddTab(after tabs: [TabStateModel]) -> Bool {
        guard let shown = browser.shownTab, !selectedSpaceIsLocked else { return false }
        return !OrbitMobileTokens.isStartSurface(shown) && tabs.last?.id == shown.id
    }

    /// Shows the tab before (-1) or after (1) the shown one, or a new one
    /// after the last, and answers whether the window does. A Settings tab
    /// opens as a sheet over the shown one.
    func showNeighbor(_ direction: Int) -> Bool {
        let tabs = neighboringTabs
        let canAddTab = canAddTab(after: tabs)
        guard let target = OrbitMobilePageDrag.neighbor(direction, of: browser.shownTab, in: tabs) else {
            guard direction > 0, canAddTab else { return false }
            openNewTab()
            // Wherever new tabs go, this one is where the finger went for it.
            return browser.shownTab.map { browser.moveTab($0.id, to: .current) } == true
        }
        showInPlace(target.id)
        return browser.shownTab?.id == target.id
    }

    /// Brings up the find bar, looking for `text` when given.
    func findOnPage(_ text: String? = nil) {
        guard let page = selectedPage else { return }
        send(.close)
        page.find.present(searchingFor: text)
    }

    /// Whether the person can hide things on the shown page: its site is
    /// blocked, and the window keeps what they hide.
    var canHideElements: Bool {
        guard !browser.isPrivateBrowsing, let page = selectedPage, page.cosmeticFilters != nil else { return false }
        return SiteContentBlockingSwitch(
            core: browser.core, spaceID: browser.shownSpace?.id, url: page.live.documentURL)?.blocks == true
    }

    /// Lets the person tap away what they don't want on the shown page.
    func hideElements() {
        guard canHideElements, let page = selectedPage else { return }
        send(.close)
        Task { await page.pickElementToBlock() }
    }

    func presentDownloads() {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return }
        _ = pages.downloadCenter.acknowledgeItems(for: space.profileID)
        send(.present(.downloads))
    }

    func perform(_ effect: BrowserPresentation.Effect) {
        switch effect {
        case .open(let text, let inNewTab): if open(text, inNewTab: inNewTab) { send(.opened) }
        case .ask(let prompt): ask(prompt)
        case .endFind: pages.activePage?.find.dismiss()
        }
    }

    // MARK: - Actions - Search

    /// Opens what the person typed, which the core resolves by the Space's
    /// address rules. False when a rule refused it, which leaves the field as
    /// it is.
    @discardableResult
    func open(_ text: String, inNewTab: Bool) -> Bool {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !selectedSpaceIsLocked else { return false }
        if inNewTab {
            guard let space = browser.shownSpace,
                let resolved = try? browser.core.query(
                    ResolveAddress(workspaceID: browser.window.workspaceID, spaceID: space.id, input: input)),
                let url = resolved.url.flatMap(URL.init(string:)),
                browser.openAddress(url, in: space.id, placesAsNewTab: true)
            else { return false }
        } else {
            if browser.shownTab?.surface.showsPage != true {
                guard browser.navigateSelectedTab(to: input) else { return false }
            }
            guard pages.selectAndNavigate(to: input) else { return false }
        }
        pages.select()
        return true
    }
}
