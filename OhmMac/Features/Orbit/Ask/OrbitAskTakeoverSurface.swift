import AppKit
import SwiftUI

/// The Mac's side of the live viewer: holds the picture and turns the pointer, scrolling and the keyboard into input for
/// the other Mac.
struct OrbitAskTakeoverSurface: NSViewRepresentable {
    // MARK: - Static Variables

    /// Read only when the person sends it.
    static var clipboardText: String? { NSPasteboard.general.string(forType: .string) }

    // MARK: - Variables

    let controller: AskTakeoverController
    let state: OrbitLiveSurfaceState
    @Binding var wantsKeyboard: Bool
    @Binding var showsActualSize: Bool
    let onTopEdge: (Bool) -> Void
    let onTap: () -> Void
    let onEscape: () -> Void

    // MARK: - Actions - NSViewRepresentable

    func makeNSView(context: Context) -> TakeoverNSView { TakeoverNSView(controller: controller) }

    func updateNSView(_ view: TakeoverNSView, context: Context) {
        (view.onTopEdge, view.onEscape) = (onTopEdge, onEscape)
        view.update(state, showsActualSize: showsActualSize)
    }
}

final class TakeoverNSView: NSView, @preconcurrency NSTextInputClient {
    // MARK: - Static Variables

    private static let escapeKeyCode: UInt16 = 53
    /// Return, Tab, Delete, Escape, the arrows and the like, and F1 to F12: keys that type nothing.
    private static let specialKeyCodes: Set<UInt16> = [
        36, 48, 51, 53, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126,
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
    ]
    private static let topEdgeHeight: CGFloat = 4

    // MARK: - Variables

    var onTopEdge: ((Bool) -> Void)?
    var onEscape: (() -> Void)?

    /// Whether the keyboard is the other Mac's, so none of Ohm's shortcuts may take a key first.
    var sendsKeysToRemote: Bool { state?.isControlling == true }

    private let controller: AskTakeoverController
    private var state: OrbitLiveSurfaceState?
    private var canvas = OrbitLiveCanvas()
    private var showsActualSize = false
    private var isAtTopEdge = false
    private var pointer = CGPoint.zero
    private var marked = NSAttributedString()
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    // MARK: - Initializers

    init(controller: AskTakeoverController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(controller.picture.layer)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions - Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window else { return controller.releaseInputs() }
        center.addObserver(
            self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window)
        window.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        controller.releaseInputs()
        return super.resignFirstResponder()
    }

    @objc private func windowResignedKey() { controller.releaseInputs() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    // MARK: - Actions - Layout

    func update(_ state: OrbitLiveSurfaceState, showsActualSize: Bool) {
        let isNewlyShown = state.isShown && self.state?.isShown != true
        (self.state, self.showsActualSize) = (state, showsActualSize)
        setAccessibilityLabel(String(localized: "\(state.mac)’s screen"))
        place()
        if isNewlyShown { window?.makeFirstResponder(self) }
    }

    override func layout() {
        super.layout()
        place()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        place()
    }

    private func place() {
        guard let state, !bounds.isEmpty else { return }
        (canvas.view, canvas.picture) = (bounds.size, state.picture)
        // A point there is a point here at its actual size.
        canvas.show(at: showsActualSize ? state.remote.width / max(1, canvas.fitted.width) : 1)
        if showsActualSize { canvas.follow(pointer) }
        drawPicture()
        let scale = window?.backingScaleFactor ?? 2
        let shown = showsActualSize ? state.remote : bounds.size
        controller.setViewport(CGSize(width: shown.width * scale, height: shown.height * scale))
    }

    /// The canvas measures from the top, and the layer from the bottom.
    private func drawPicture() {
        var rect = canvas.rect
        rect.origin.y = bounds.height - rect.maxY
        controller.picture.place(in: rect)
    }

    // MARK: - Actions - Pointer

    override func mouseEntered(with event: NSEvent) { move(event) }
    override func mouseExited(with event: NSEvent) { setAtTopEdge(false) }
    override func mouseMoved(with event: NSEvent) { move(event) }

    override func mouseDown(with event: NSEvent) { press(event, button: 0) }
    override func mouseDragged(with event: NSEvent) { send(.pointerMove, event, button: 0) }
    override func mouseUp(with event: NSEvent) { send(.pointerUp, event, button: 0) }

    override func rightMouseDown(with event: NSEvent) { press(event, button: 1) }
    override func rightMouseDragged(with event: NSEvent) { send(.pointerMove, event, button: 1) }
    override func rightMouseUp(with event: NSEvent) { send(.pointerUp, event, button: 1) }

    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { press(event, button: 2) } }
    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { send(.pointerMove, event, button: 2) }
    }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { send(.pointerUp, event, button: 2) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let point = canvas.point(at: location(of: event)) else { return }
        let scale: Double = event.hasPreciseScrollingDeltas ? 1 : 12
        controller.sendInput(
            AskTakeoverInput(
                kind: .scroll, u: point.u, v: point.v, deltaX: Double(event.scrollingDeltaX) * scale,
                deltaY: Double(event.scrollingDeltaY) * scale, modifiers: Self.modifiers(event.modifierFlags)))
    }

    private func location(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: bounds.height - point.y)
    }

    private func move(_ event: NSEvent) {
        send(.pointerMove, event, button: nil)
        setAtTopEdge((0...Self.topEdgeHeight).contains(pointer.y))
    }

    private func press(_ event: NSEvent, button: Int) {
        window?.makeFirstResponder(self)
        send(.pointerDown, event, button: button)
    }

    private func send(_ kind: AskTakeoverInput.Kind, _ event: NSEvent, button: Int?) {
        pointer = location(of: event)
        if showsActualSize {
            canvas.follow(pointer)
            drawPicture()
        }
        // A drag goes on past the edge, and its button still has to come up.
        guard let point = canvas.point(at: pointer, clamps: button != nil && kind != .pointerDown) else { return }
        controller.sendInput(
            AskTakeoverInput(
                kind: kind, u: point.u, v: point.v, button: button,
                clickCount: kind == .pointerMove ? nil : min(3, max(1, event.clickCount)),
                modifiers: Self.modifiers(event.modifierFlags)))
    }

    private func setAtTopEdge(_ isAtTopEdge: Bool) {
        guard isAtTopEdge != self.isAtTopEdge else { return }
        self.isAtTopEdge = isAtTopEdge
        onTopEdge?(isAtTopEdge)
    }

    // MARK: - Actions - Keyboard

    /// Takes ⌘W, ⌘C and the rest for the other Mac before the menu bar does.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard sendsKeysToRemote, window?.firstResponder === self, event.type == .keyDown,
            !event.modifierFlags.isDisjoint(with: [.command, .control])
        else { return super.performKeyEquivalent(with: event) }
        // AppKit never says when a key pressed with ⌘ comes up.
        press(event.keyCode, modifiers: Self.modifiers(event.modifierFlags), text: event.characters)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard sendsKeysToRemote else {
            if event.keyCode == Self.escapeKeyCode { onEscape?() }
            return
        }
        let types =
            event.modifierFlags.isDisjoint(with: [.command, .control, .option])
            && !Self.specialKeyCodes.contains(event.keyCode)
        // An input method keeps Return, Escape and the arrows while it composes.
        guard !types, !hasMarkedText() else { return interpretKeyEvents([event]) }
        controller.sendInput(
            AskTakeoverInput(
                kind: .keyDown, keyCode: event.keyCode, modifiers: Self.modifiers(event.modifierFlags),
                text: event.characters))
    }

    override func keyUp(with event: NSEvent) {
        controller.sendInput(
            AskTakeoverInput(
                kind: .keyUp, keyCode: event.keyCode, modifiers: Self.modifiers(event.modifierFlags)))
    }

    private func press(_ keyCode: UInt16, modifiers: UInt64 = 0, text: String? = nil) {
        controller.sendInput(
            AskTakeoverInput(kind: .keyDown, keyCode: keyCode, modifiers: modifiers, text: text))
        controller.sendInput(AskTakeoverInput(kind: .keyUp, keyCode: keyCode, modifiers: modifiers))
    }

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> UInt64 {
        let bits: [(NSEvent.ModifierFlags, UInt64)] = [(.shift, 1), (.control, 2), (.option, 4), (.command, 8)]
        return bits.reduce(0) { flags.contains($1.0) ? $0 | $1.1 : $0 }
    }

    // MARK: - Actions - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = NSAttributedString()
        guard let text = string as? String ?? (string as? NSAttributedString)?.string, !text.isEmpty else { return }
        controller.sendInput(AskTakeoverInput(kind: .text, text: text))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = string as? NSAttributedString ?? NSAttributedString(string: string as? String ?? "")
    }

    func unmarkText() { marked = NSAttributedString() }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange {
        hasMarkedText() ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0)
    }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    /// An input method's choices come up by the pointer, since the text itself is on the other Mac.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let place = NSRect(x: pointer.x, y: bounds.height - pointer.y, width: 1, height: 1)
        return window?.convertToScreen(convert(place, to: nil)) ?? .zero
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    /// Every key that is a command went to the other Mac as a key already.
    override func doCommand(by selector: Selector) {}
}
