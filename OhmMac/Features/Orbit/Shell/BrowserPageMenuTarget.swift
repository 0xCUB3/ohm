import Foundation

/// The tab and page a page's menu was made for. An open menu outlives them: the window can go to another tab or Space, a
/// Space can lock, and a page can go. Its items then do nothing, rather than act on what took their place.
@MainActor
struct BrowserPageMenuTarget {
    // MARK: - Variables

    private let model: BrowserRootModel
    private let assignment: BrowserTabRuntimeAssignment?
    private let page: BrowserPage?

    /// Whether the window still shows the menu's tab, unlocked, with the page the menu was made for.
    var isCurrent: Bool {
        !model.selectedSpaceIsLocked && model.browser.shownTabAssignment == assignment
            && model.pages.commandPage === page
    }

    // MARK: - Initializers

    /// - Parameter tab: The tab the menu belongs to, or nil for the one the window shows.
    init(model: BrowserRootModel, tab: BrowserTabRuntimeAssignment? = nil) {
        self.model = model
        assignment = tab ?? model.browser.shownTabAssignment
        page = model.pages.commandPage
    }

    // MARK: - Actions

    func run(_ action: () -> Void) { if isCurrent { action() } }
}
