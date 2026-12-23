import Foundation
import OhmCore
import OhmPageProbe

/// Places in the page a reply is about: which page that was, and taking the person to one when they click its link.
/// The click is theirs, so it waits for nothing; the agent that wrote the link moved nothing.
extension OhmOhmBrowserBridge {
    // MARK: - Actions - The page a reply is about

    /// The page of a turn that carried `address`, or else works on tab `tabID`, as its links name it.
    func readPage(address: String?, tabID: UUID?, spaceID: UUID?) -> BrowserAskReadPage? {
        let shown = tabID.flatMap { tabMetadata(for: $0, in: spaceID).address }.flatMap(URL.init(string:))
        guard
            let address = address
                ?? shown.flatMap({ application.browser.core.linkToCopy($0, title: "").url?.absoluteString })
        else { return nil }
        return BrowserAskReadPage(address: address, tabID: tabID, spaceID: spaceID)
    }

    /// The page tab `tabID` shows, as a step that worked in it names it.
    func stepPage(ofTab tabID: UUID?, in spaceID: UUID?) -> AgentStepWork.Page? {
        guard let tabID, let page = readPage(address: nil, tabID: tabID, spaceID: spaceID) else { return nil }
        return .init(title: tabMetadata(for: tabID, in: spaceID).title, address: page.address, tabID: tabID)
    }

    /// `page` with how long its media runs, while its tab still shows it.
    func measuringMedia(of page: BrowserAskReadPage) async -> BrowserAskReadPage {
        guard let tabID = page.tabID, let address = URL(string: page.address),
            let shown = application.pages.residentPage(ofTab: tabID),
            spaces().contains(where: { $0.id == shown.spaceID }),
            let live = shown.live.documentURL, isSamePage(live, address),
            let seconds = try? await probe(shown, timeout: .seconds(1))
                .evaluateJSON(PageMediaScript.longestDurationScript) as? Double, seconds > 0
        else { return page }
        var measured = page
        measured.mediaSeconds = seconds
        return measured
    }

    // MARK: - Actions - Links

    /// Opens `link`, from a reply about `page`, for the person who clicked it: a place in a page of this chat's in the
    /// tab that shows it, and any other web page in a new tab next to the one shown, in the same Space, behind it when
    /// `inBackground`. False for what only the system opens.
    func openLink(_ link: URL, from page: BrowserAskReadPage?, inBackground: Bool) -> Bool {
        if !inBackground, let reference = PageReference(link: link, in: page.flatMap { URL(string: $0.address) }),
            open(reference, from: page)
        {
            return true
        }
        guard link.webScheme != nil, let browser = activeBrowser, let space = browser.shownSpace,
            !application.spaceAccess.isLocked(space)
        else { return false }
        if inBackground {
            guard let tabID = browser.openBackgroundTab(url: link, in: space.id) else { return false }
            // It loads now, as a link opened behind a page does, rather than when it is first shown.
            if let tab = space.tabs.model(tabID) { _ = application.pages.agentPage(for: tab, in: space) }
        } else {
            guard let tabID = browser.openNewTab(url: link, in: space.id) else { return false }
            select(tabID, in: space)
        }
        return true
    }

    // MARK: - Actions - Going there

    /// Takes the person to `reference`, in the tab the reply was about while it still shows that page, else in another
    /// tab that does, else by opening the page again. False when the link is to no page of this chat's.
    func open(_ reference: PageReference, from page: BrowserAskReadPage?) -> Bool {
        let isRepliesPage = page.flatMap { URL(string: $0.address) }.map(reference.isPage) == true
        let space = page?.spaceID.flatMap { id in spaces().first { $0.id == id } }
        if isRepliesPage, page?.spaceID != nil, space == nil {
            notify(String(localized: "That page’s Space is locked"))
            return true
        }
        let reach = space.map { [$0] } ?? spaces()
        let tabs = reach.flatMap { space in
            space.tabs.models.filter { $0.nativeView == nil }.map { (space: space, tab: $0) }
        }
        let showing = tabs.filter { $0.tab.url.flatMap(URL.init(string:)).map { isPage($0, of: reference) } == true }
        guard let found = showing.first(where: { $0.tab.id == page?.tabID }) ?? showing.first else {
            guard isRepliesPage else { return false }
            reopen(reference, in: space)
            return true
        }
        select(found.tab.id, in: found.space)
        Task { await show(reference, inTab: found.tab.id) }
        return true
    }

    private func reopen(_ reference: PageReference, in space: SpaceModel?) {
        guard let browser = normalWindowModels(over: space).first?.browser ?? activeBrowser,
            let space = space ?? browser.shownSpace, let tabID = browser.openNewTab(url: reference.page, in: space.id)
        else {
            notify(String(localized: "Couldn’t open that page again"))
            return
        }
        select(tabID, in: space)
        Task { await show(reference, inTab: tabID) }
    }

    private func select(_ tabID: UUID, in space: SpaceModel) {
        let window = normalWindowModels(over: space).first
        guard let browser = window?.browser ?? activeBrowser else { return }
        // A shared pinned tab shows where the person already is.
        if browser.shownSpace?.shownTab(tabID) == nil { browser.selectSpace(space.id) }
        if browser.shownTab?.id != tabID { browser.selectTab(tabID) }
        (window?.pages ?? application.pages).select()
    }

    private func show(_ reference: PageReference, inTab tabID: UUID) async {
        guard let page = application.pages.residentPage(ofTab: tabID) else {
            notify(String(localized: "Couldn’t open that page again"))
            return
        }
        await settle(page)
        // The tab may have gone elsewhere while it loaded; another page is never acted on.
        guard let live = page.live.documentURL, isPage(live, of: reference) else {
            notify(String(localized: "The tab shows another page now"))
            return
        }
        switch (try? await probe(page).show(reference.place)) ?? .failed {
        case .shown, .interrupted: break
        case .notFound: notify(String(localized: "Those words aren’t on the page now"))
        case .noMedia: notify(String(localized: "Nothing has loaded to play here yet"))
        case .pastEnd: notify(String(localized: "That time is past the end"))
        case .failed: notify(String(localized: "The page didn’t answer"))
        }
    }

    /// Whether `url` shows `reference`'s page, as it stands or as Super Copy, which the reply's address went through,
    /// would write it.
    private func isPage(_ url: URL, of reference: PageReference) -> Bool {
        if reference.isPage(url) { return true }
        return application.browser.core.linkToCopy(url, title: "").url.map(reference.isPage) == true
    }

    private func isSamePage(_ url: URL, _ page: URL) -> Bool {
        isPage(url, of: PageReference(page: page, place: .moment(seconds: 0)))
    }

    private func notify(_ message: String) {
        normalWindowModels().first?.chrome.showNotice(.failure(message))
    }
}
