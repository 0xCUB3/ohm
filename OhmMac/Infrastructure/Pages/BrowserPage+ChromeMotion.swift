import AppKit

extension BrowserPage {
    // MARK: - Static Variables

    /// The longest a sidebar waits for the page's picture. Without one it moves all the same.
    private static let pictureLimit: Duration = .milliseconds(90)

    // MARK: - Actions - Moving Chrome

    /// Runs `motion`, which opens or closes a sidebar beside the page and changes its width by
    /// `widthChange`. The page is laid out once, at the width it ends up with, under a picture of what it
    /// showed that fades as the sidebar moves. Laying it out for each frame instead wraps its text again
    /// and again, and falls behind the sidebar.
    func settle(widthChange: CGFloat, during motion: @escaping @MainActor () -> Void) async {
        guard let host = nativeView.superview as? BrowserWebHostView, host.presentation == .presented,
            host.window?.isVisible == true, abs(widthChange) > 1, host.bounds.width + widthChange > 200
        else { return motion() }
        let picture = await Self.pictureLimit.awaitAnswer { answer in self.takePicture { answer($0) } }
        // The page may have left the window meanwhile.
        if nativeView.superview === host {
            host.holdLayout(width: host.bounds.width + widthChange, under: picture)
        }
        motion()
    }
}
