import Foundation
import OhmPageProbe

/// Opening the links in Ask's replies here in Ohm, and taking the person to a place in the page a reply is about.
extension MobileBrowserRootModel {
    // MARK: - Actions - Links

    /// Opens `link`, from a reply about `page`: a place in a page this Space shows in its tab, and any other web page in
    /// a new tab next to the one shown, which goes back to the chat. False for what only the system opens.
    func openLink(_ link: URL, from page: BrowserAskReadPage?) -> Bool {
        if let reference = PageReference(link: link, in: page.flatMap { URL(string: $0.address) }),
            openPlace(reference, from: page)
        {
            return true
        }
        return link.webScheme != nil && !selectedSpaceIsLocked && pages.openFromAsk(link)
    }

    /// Opens `link` of run `run` in the run's own Space and turns to the page, whose ✦ leads back to the run.
    func openLink(_ link: URL, from page: BrowserAskReadPage?, of run: UUID) -> Bool {
        let isPlace = PageReference(link: link, in: page.flatMap { URL(string: $0.address) }) != nil
        guard isPlace || link.webScheme != nil, let askStore, let chat = askStore.visibleThreadMetadata(run)
        else { return false }
        let (space, home) = (shownSpaceID, askStore.spaceID(of: chat))
        if let home, home != space { selectSpace(home) }
        guard openLink(link, from: page) else {
            if shownSpaceID != space { selectSpace(space) }
            return false
        }
        if let tabID = shownWebTabID { askStore.chatsBesideTabs[tabID] = run }
        go(.page)
        return true
    }

    // MARK: - Actions - Places

    /// Takes the person to `reference` in this Space's tab showing that page, or opens the page again when the reply is
    /// about it and no tab does. False for any other link.
    private func openPlace(_ reference: PageReference, from page: BrowserAskReadPage?) -> Bool {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return false }
        let showing = space.tabs.models.filter { tab in
            tab.nativeView == nil && tab.url.flatMap(URL.init(string:)).map { isPage($0, of: reference) } == true
        }
        // A reply from a paired Mac names a tab there, so its page is matched by address alone.
        if let tab = showing.first(where: { $0.id == page?.tabID }) ?? showing.first(where: {
            $0.id == browser.shownTab?.id
        })
            ?? showing.first
        {
            selectTab(tab.id)
        } else {
            guard page.flatMap({ URL(string: $0.address) }).map(reference.isPage) == true,
                pages.openFromAsk(reference.page)
            else { return false }
        }
        Task { await showPlace(reference) }
        return true
    }

    private func showPlace(_ reference: PageReference) async {
        let deadline = ContinuousClock.now + .seconds(12)
        while ContinuousClock.now < deadline,
            selectedPage.map({ $0.live.documentURL == nil || $0.live.isLoading }) ?? true
        {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // The tab may have gone elsewhere while it loaded; another page is never acted on.
        guard let shown = selectedPage, let live = shown.live.documentURL, isPage(live, of: reference) else {
            pages.notices.show(.failure(String(localized: "The tab shows another page now")))
            return
        }
        let probe = OhmPageProbeExecutor(page: OhmMobilePageScripts(page: shown))
        let problem: String? =
            switch (try? await probe.show(reference.place)) ?? .failed {
            case .shown, .interrupted: nil
            case .notFound: String(localized: "Those words aren’t on the page now")
            case .noMedia: String(localized: "Nothing has loaded to play here yet")
            case .pastEnd: String(localized: "That time is past the end")
            case .failed: String(localized: "The page didn’t answer")
            }
        if let problem { pages.notices.show(.failure(problem)) }
    }

    private func isPage(_ url: URL, of reference: PageReference) -> Bool {
        if reference.isPage(url) { return true }
        return browser.core.linkToCopy(url).url.map(reference.isPage) == true
    }
}
