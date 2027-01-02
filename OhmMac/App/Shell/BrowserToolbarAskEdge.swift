import AppKit

/// Where the toolbar divides above Ask. AppKit lays a toolbar out again for every frame that the divider it follows
/// moves in, so it follows this one, which is at the end of a slide from its start.
@MainActor
final class BrowserToolbarAskEdge: NSSplitView {
    // MARK: - Variables

    /// How wide Ask is beside the edge.
    var askWidth: CGFloat = 0 { didSet { if askWidth != oldValue { place() } } }
    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { if userInterfaceLayoutDirection != oldValue { place() } }
    }
    /// Whether Ask is at the left, as it is where the window reads from right to left.
    private var isMirrored: Bool { userInterfaceLayoutDirection == .rightToLeft }

    // MARK: - Initializers

    init() {
        super.init(frame: .zero)
        isVertical = true
        dividerStyle = .thin
        autoresizingMask = [.width, .height]
        for _ in 0..<2 { addArrangedSubview(NSView()) }
        setAccessibilityHidden(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions - Layout

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        place()
    }

    /// Where `split`, which has the sidebar of tabs first, leaves the page beside Ask.
    func page(in split: NSSplitView) -> ClosedRange<CGFloat> {
        let (width, sidebar) = (split.bounds.width, split.arrangedSubviews.first)
        let isShown = sidebar?.isHidden == false
        guard isMirrored else {
            let start = isShown ? max(0, sidebar?.frame.maxX ?? 0) : 0
            return start...max(start, width - askWidth)
        }
        let end = isShown ? min(width, sidebar?.frame.minX ?? width) : width
        return min(askWidth, end)...end
    }

    /// Where Ask is once it is `covered` wide, in a window whose page is `page`.
    func ask(covering covered: CGFloat, beside page: ClosedRange<CGFloat>) -> ClosedRange<CGFloat> {
        guard isMirrored else {
            let end = page.upperBound + askWidth
            return (end - covered)...end
        }
        let start = page.lowerBound - askWidth
        return start...(start + covered)
    }

    private func place() {
        guard bounds.width > askWidth else { return }
        setPosition(isMirrored ? askWidth : bounds.width - askWidth - dividerThickness, ofDividerAt: 0)
    }

    override func drawDivider(in rect: NSRect) {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
