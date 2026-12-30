import Foundation

/// The Space, tab and page a page's menu was made for. An open menu outlives them: the window can go to another tab or Space, a
/// Space can lock, and a page can go. Its items then do nothing, rather than act on what took their place.
@MainActor
struct BrowserPageMenuTarget {
    // MARK: - Variables

    private let model: BrowserRootModel
    /// Two Spaces that show no tab differ only by this.
    private let space: BrowserSpaceRuntimeAssignment?
    private let tab: BrowserTabRuntimeAssignment?
    private let page: BrowserPage?

    private var shownSpace: BrowserSpaceRuntimeAssignment? {
        model.browser.shownSpace.map { BrowserSpaceRuntimeAssignment(space: $0) }
    }

    /// Whether the window still shows the menu's Space and tab, unlocked, with the page the menu was made for.
    var isCurrent: Bool {
        !model.selectedSpaceIsLocked && shownSpace == space && model.browser.shownTabAssignment == tab
            && model.pages.commandPage === page
    }

    // MARK: - Initializers

    /// - Parameter tab: The tab the menu belongs to, or nil for the one the window shows.
    init(model: BrowserRootModel, tab: BrowserTabRuntimeAssignment? = nil) {
        self.model = model
        self.tab = tab ?? model.browser.shownTabAssignment
        space =
            tab.map { BrowserSpaceRuntimeAssignment(spaceID: $0.spaceID, profileID: $0.profileID) }
            ?? model.browser.shownSpace.map { BrowserSpaceRuntimeAssignment(space: $0) }
        page = model.pages.commandPage
    }

    // MARK: - Actions

    func run(_ action: () -> Void) { if isCurrent { action() } }
}
