import AppKit

/// What a page last showed on the engine it left, which stays over the
/// engine it moved to until that one has painted the page, so the move never
/// shows a bare view between them. It takes the pointer and does nothing
/// with it: the document it shows is gone.
@MainActor
final class BrowserPageEngineCover: NSView {
    // MARK: - Variables

    /// The color the page gave the toolbar, which stays with its picture.
    let toolbarAccent: BrowserTabIconAccent?

    // MARK: - Initializers

    init(picture: NSImage?, toolbarAccent: BrowserTabIconAccent?) {
        self.toolbarAccent = toolbarAccent
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        if let picture { show(picture) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions - Showing

    /// Shows `picture` in place of whatever the cover showed. It keeps its
    /// size and stays at the page's top left when the window changes size.
    func show(_ picture: NSImage) {
        let view = NSImageView(image: picture)
        view.imageScaling = .scaleNone
        view.imageAlignment = .alignTopLeft
        view.setAccessibilityElement(false)
        replaceContent(with: view)
    }

    /// Shows the engine's own `view`, which moves here without leaving its
    /// window, until a picture of it takes its place.
    func hold(_ view: NSView) { replaceContent(with: view) }

    private func replaceContent(with view: NSView) {
        let previous = subviews
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        for view in previous { view.removeFromSuperview() }
    }

    // MARK: - Actions - Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }
}
