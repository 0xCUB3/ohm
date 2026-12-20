import AppKit

extension BrowserPagePool {
    // MARK: - Actions - Screen Sharing

    /// The Space whose tabs `asking` offers to share: the Space the window
    /// shows, when the window keeps `asking` for its tab there, as one page
    /// serves a pinned tab in every Space of the group that shares it, even
    /// when another Space opened it. Otherwise the Space that opened the
    /// page, as for a call floating over a Space outside its group.
    func shareSpace(of asking: BrowserPage) -> SpaceModel? {
        guard let space = browser.shownSpace, let tabID = asking.navigationContext?.tabID else {
            return browser.spaceModel(asking.spaceID)
        }
        let shown = BrowserTabRuntimeAssignment(tabID: tabID, spaceID: space.id, profileID: space.profileID)
        return host.page(matching: shown) === asking ? space : browser.spaceModel(asking.spaceID)
    }

    /// Brings the window forward for a share request one of its pages makes
    /// while another window or app is in front: the person just asked from
    /// Ohm, as from a call's floating window, and the question waits in
    /// this window.
    func revealShareRequest() {
        guard let window = presentationWindow, !(NSApp.isActive && window.isKeyWindow) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}
