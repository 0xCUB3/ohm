import AppKit

extension BrowserPagePool {
    // MARK: - Actions - Screen Sharing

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
