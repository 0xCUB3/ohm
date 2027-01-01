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
        let host = OrbitMobileTokens.displayHost(for: tab.url.flatMap(URL.init(string:)))
        return host ?? OrbitMobileTokens.title(for: tab)
    }

    /// Whether what the person types opens in the shown tab: a page or the
    /// Start Page gives way to it, and a native tab stays.
    var opensInShownTab: Bool {
        guard let tab = browser.shownTab else { return false }
        return tab.surface == .webPage || OrbitMobileTokens.isStartSurface(tab)
    }

    func editAddress() {
        send(.search(address: shownAddress, inNewTab: !opensInShownTab))
    }

    /// Asks `question` from the address field. With another prompt left unsent
    /// both stay in the message field, since sending would send that one too.
    func ask(_ question: String) {
        send(.typedSearch(question))
        askOhm()
        if !question.isEmpty, askDraft == question { sendPrompt() }
    }

    /// Opens a tab and, when it is the Start Page, starts a search on it.
    func openNewTabAndSearch() {
        guard !selectedSpaceIsLocked else { return }
        openNewTab()
        send(.search(address: "", inNewTab: !opensInShownTab))
    }

    /// The Space's web tabs in order, which the address goes through on `VersoStage.web`.
    var webTabs: [TabStateModel] {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return [] }
        return OrbitUnboxedTabListView.orderedTabs(in: space)
    }

    /// The tab before (-1) or after (1) the shown one in `tabs`. One that isn't among them lies past both ends.
    func neighbor(_ direction: Int, in tabs: [TabStateModel]) -> TabStateModel? {
        guard let shown = browser.shownTab, let index = tabs.firstIndex(where: { $0.id == shown.id }) else {
            return direction > 0 ? tabs.first : tabs.last
        }
        return tabs.indices.contains(index + direction) ? tabs[index + direction] : nil
    }

    /// Whether past the last of `tabs` comes a new one, unless that one is empty.
    func canAddTab(after tabs: [TabStateModel]) -> Bool {
        guard let shown = browser.shownTab, !selectedSpaceIsLocked else { return false }
        return !OrbitMobileTokens.isStartSurface(shown) && tabs.last?.id == shown.id
    }

    /// Whether Back leads anywhere: on the page, or from what lies over it.
    var canStepBack: Bool {
        guard !selectedSpaceIsLocked else { return false }
        return showsPage ? selectedPage?.live.canGoBack == true : stage.after(.back, in: self) != stage
    }

    func stepBack() {
        guard canStepBack else { return }
        if showsPage { selectedPage?.goBack() } else { go(.back) }
    }

    /// Shows the tab before (-1) or after (1) the shown one, or a new one
    /// after the last, and answers whether the window does. A Settings tab
    /// opens as a sheet over the shown one.
    func showNeighbor(_ direction: Int) -> Bool {
        let tabs = webTabs
        let canAddTab = canAddTab(after: tabs)
        guard let target = neighbor(direction, in: tabs) else {
            guard direction > 0, canAddTab else { return false }
            openNewTab()
            // Wherever new tabs go, this one is where the finger went for it.
            let moved = browser.shownTab.map { browser.moveTab($0.id, to: .current) } == true
            followSelection()
            return moved
        }
        showInPlace(target.id)
        followSelection()
        return browser.shownTab?.id == target.id
    }

    /// Brings up the find bar, looking for `text` when given.
    func findOnPage(_ text: String? = nil) {
        guard let page = selectedPage else { return }
        send(.close)
        if !showsPage { go(.page) }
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
        if !showsPage { go(.page) }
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
        if inNewTab || !showsPage { go(.page) }
        return true
    }
}
