import Foundation

/// What a tab's page icon follows: the tab's address and icon choices, and
/// the fingerprint of the icon this platform keeps for it.
struct BrowserTabIconSessionItem: Equatable, Sendable {
    let id: UUID
    let url: String?
    let faviconIdentity: BrowserFaviconPayloadIdentity?
    let faviconURL: String?
    let iconAccent: TabIconAccent?
    let iconMode: TabIconMode
    let symbol: String
}

/// What every tab's page icon follows in one workspace, compared between
/// changes so pages are given their tabs' icons only when one moved.
struct BrowserTabIconSessionState: Equatable, Sendable {
    // MARK: - Types

    typealias Item = BrowserTabIconSessionItem

    // MARK: - Variables

    let items: [Item]

    // MARK: - Initializers

    init(items: [Item]) {
        self.items = items
    }

    /// The tabs of `workspace` in the read model, wearing the icons `images`
    /// keeps.
    @MainActor
    init(workspace: WorkspaceModel?, images: FaviconAssets) {
        let spaces = workspace?.spaces.models ?? []
        var items: [Item] = []
        items.reserveCapacity(spaces.reduce(0) { $0 + $1.tabs.models.count })
        for space in spaces {
            for tab in space.tabs.models { items.append(Item(tab, images: images)) }
        }
        self.init(items: items)
    }

    // MARK: - Actions

    /// What `tabID` in `space` wears as its icon, without walking the rest of the workspace.
    @MainActor
    static func item(for tabID: UUID, in space: SpaceModel?, images: FaviconAssets) -> Item? {
        space?.shownTab(tabID).map { Item($0, images: images) }
    }
}

extension BrowserTabIconSessionItem {
    // MARK: - Initializers

    @MainActor
    init(_ tab: TabStateModel, images: FaviconAssets) {
        self.init(
            id: tab.id, url: tab.url, faviconIdentity: images.icon(of: tab.id)?.identity, faviconURL: tab.faviconURL,
            iconAccent: tab.iconAccent, iconMode: tab.iconMode, symbol: tab.symbol)
    }
}
