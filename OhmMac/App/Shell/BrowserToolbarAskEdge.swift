import AppKit

/// Where the toolbar divides above Ask. AppKit lays a toolbar out again for every frame that the divider it follows
/// moves in, so it follows this one, which is at the end of a slide from its start.
@MainActor
final class BrowserToolbarAskEdge: NSSplitView {
    // MARK: - Variables

    /// How wide Ask is beside the edge.
    var askWidth: CGFloat = 0 { didSet { if askWidth != oldValue { place() } } }

    // MARK: - Initializers

    init() {
        super.init(frame: .zero)
        isVertical = true
        dividerStyle = .thin
        autoresizingMask = [.width, .height]
        for _ in 0..<2 { addArrangedSubview(NSView()) }
        setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        setAccessibilityHidden(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions - Layout

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        place()
    }

    private func place() {
        guard bounds.width > askWidth else { return }
        let isMirrored = userInterfaceLayoutDirection == .rightToLeft
        setPosition(isMirrored ? askWidth : bounds.width - askWidth - dividerThickness, ofDividerAt: 0)
    }

    override func drawDivider(in rect: NSRect) {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
