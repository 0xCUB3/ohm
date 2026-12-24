import AppKit

/// The key Safari shows at the end of a focused sign-in field, which opens
/// the field's suggestions. It lies over the page in Ohm's own view, so the
/// page can neither see nor press it.
final class AutofillKeyButton: NSButton {
    // MARK: - Static Variables

    private static let side: CGFloat = 22
    /// The space WebKit leaves between the button and the field's text area.
    private static let margin: CGFloat = 2

    // MARK: - Variables

    var pressed: (@MainActor () -> Void)?

    // MARK: - Initializers

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        isBordered = false
        title = ""
        refusesFirstResponder = true
        target = self
        action = #selector(press)
        setAccessibilityLabel(String(localized: "Password AutoFill"))
        setAccessibilityIdentifier("ohm-autofill-key")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Actions - Placing

    /// Puts the button at the trailing end of `field`, at `rect` of `host`.
    func place(at rect: CGRect, of host: NSView, for field: AutofillField) {
        let side = min(Self.side * field.zoom, rect.height)
        let appearanceName: NSAppearance.Name = field.isDark ? .darkAqua : .aqua
        if appearance?.name != appearanceName {
            appearance = NSAppearance(named: appearanceName)
            needsDisplay = true
        }
        if superview !== host { host.addSubview(self) }
        let targetFrame = CGRect(
            x: rect.maxX - field.trailingInset - Self.margin * field.zoom - side, y: rect.midY - side / 2, width: side,
            height: side)
        if frame != targetFrame {
            frame = targetFrame
            needsDisplay = true
        }
    }

    // MARK: - Actions - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : 0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        draw("key.fill", size: 13, weight: .medium, centeredAt: 8)
        draw("chevron.down", size: 6, weight: .bold, centeredAt: 16.5)
    }

    private func draw(_ symbol: String, size: CGFloat, weight: NSFont.Weight, centeredAt x: CGFloat) {
        let scale = bounds.width / Self.side
        let configuration = NSImage.SymbolConfiguration(pointSize: size * scale, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.labelColor]))
        guard
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else { return }
        image.draw(
            in: CGRect(
                x: x * scale - image.size.width / 2, y: bounds.midY - image.size.height / 2,
                width: image.size.width, height: image.size.height),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // MARK: - Actions - Input

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    @objc private func press() { pressed?() }
}

/// Lies unseen in a page's own view and tells when the page leaves the
/// screen, as when another tab takes its place in the same pane.
final class AutofillPageWatch: NSView {
    var left: (@MainActor () -> Void)?

    override func viewDidHide() {
        super.viewDidHide()
        report()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, superview != nil { report() }
    }

    /// Told once AppKit is through moving the views.
    private func report() {
        Task { [weak self] in self?.left?() }
    }
}
