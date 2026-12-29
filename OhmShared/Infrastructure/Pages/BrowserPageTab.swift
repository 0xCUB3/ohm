import Foundation

/// A tab as its page takes it: the core's record of the tab and the icon this
/// platform keeps for it, which never reaches the core.
struct BrowserPageTab: Equatable {
    // MARK: - Variables

    let state: TabState
    /// The icon this platform keeps for the tab, whatever its icon mode.
    let faviconData: Data?

    var id: UUID { state.id }

    /// The address the tab shows, as the platform reads addresses.
    var url: URL? { state.url.flatMap(URL.init(address:)) }

    /// The icon the tab wears, when its mode shows a favicon.
    var displayFaviconData: Data? {
        state.iconMode.showsFavicon ? faviconData : nil
    }

    /// The icon follows the page, and the platform holds the favicon the core
    /// says was taken from the page the tab shows.
    var hasCurrentAutomaticFavicon: Bool {
        state.pageIconIsCurrent && faviconData != nil
    }

    // MARK: - Initializers

    init(state: TabState, faviconData: Data?) {
        self.state = state
        self.faviconData = faviconData
    }

    /// The tab of the read model, wearing the icon `images` keeps for it
    /// without blocking the main thread on an unloaded disk read.
    @MainActor
    init(_ tab: TabStateModel, images: FaviconAssets) {
        self.init(state: tab.value, faviconData: images.icon(of: tab.id)?.data)
    }

    /// The stand-in a transient request's page takes: a current tab showing
    /// `url`, which no Space holds.
    static func transient(showing url: URL) -> BrowserPageTab {
        let title = url.host() ?? url.absoluteString
        return BrowserPageTab(
            state: TabState(
                id: UUID(), title: title, url: url.absoluteString, nativeContent: nil, savedURL: nil, symbol: "globe",
                faviconURL: nil, iconAccent: nil, storedIconMode: nil, placement: .current, folderID: nil,
                splitGroupID: nil, lastActivatedAt: .now, positionModifiedAt: nil, customTitle: nil,
                titleModifiedAt: nil, keepsPageLoaded: false, savedTitle: nil, savedFaviconURL: nil,
                savedIconAccent: nil, agentID: nil, iconMode: .automatic, displayTitle: title,
                isAwayFromSavedAddress: false, pageIconIsCurrent: false, displayAddress: nil, surface: .webPage,
                nativeView: nil),
            faviconData: nil)
    }
}
