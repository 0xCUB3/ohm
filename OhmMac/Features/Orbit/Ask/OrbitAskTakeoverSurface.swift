import AppKit
import SwiftUI

/// macOS interactive surface for `OrbitAskTakeoverView`: draws the remote page
/// and translates mouse, scroll, keyboard, IME, and paste into takeover input.
struct OrbitAskTakeoverSurface: NSViewRepresentable {
    // MARK: - Static Variables

    static let background = Color(nsColor: .windowBackgroundColor)

    // MARK: - Variables

    let image: CGImage
    @Binding var wantsKeyboard: Bool
    @Binding var zoomScale: CGFloat
    @Binding var lastZoomScale: CGFloat
    let onInput: (AskTakeoverInput) -> Void
    let onEscape: () -> Void

    // MARK: - Actions - NSViewRepresentable

    func makeNSView(context: Context) -> TakeoverNSView {
        let view = TakeoverNSView()
        view.onInput = onInput
        view.onEscape = onEscape
        view.image = image
        return view
    }

    func updateNSView(_ nsView: TakeoverNSView, context: Context) {
        nsView.onInput = onInput
        nsView.onEscape = onEscape
        nsView.image = image
    }
}

final class TakeoverNSView: NSView, @preconcurrency NSTextInputClient {
    // MARK: - Variables

    var image: CGImage? {
        didSet { needsDisplay = true }
    }
    var onInput: ((AskTakeoverInput) -> Void)?
    var onEscape: (() -> Void)?

    private var trackingArea: NSTrackingArea?
    private var marked = NSAttributedString()

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    // MARK: - Actions - Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let image else { return }
        let rect = renderedImageRect(for: image)
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    // MARK: - Actions - Pointer & Scroll

    override func mouseMoved(with event: NSEvent) {
        sendPointer(.pointerMove, event: event, button: nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        sendPointer(.pointerDown, event: event, button: 0)
    }

    override func mouseDragged(with event: NSEvent) {
        sendPointer(.pointerMove, event: event, button: 0)
    }

    override func mouseUp(with event: NSEvent) {
        sendPointer(.pointerUp, event: event, button: 0)
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        sendPointer(.pointerDown, event: event, button: 1)
    }

    override func rightMouseDragged(with event: NSEvent) {
        sendPointer(.pointerMove, event: event, button: 1)
    }

    override func rightMouseUp(with event: NSEvent) {
        sendPointer(.pointerUp, event: event, button: 1)
    }

    override func scrollWheel(with event: NSEvent) {
        let scale: Double = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
        onInput?(
            AskTakeoverInput(
                kind: .scroll,
                deltaX: Double(event.scrollingDeltaX) * scale,
                deltaY: Double(event.scrollingDeltaY) * scale,
                modifiers: Self.modifiers(from: event.modifierFlags)
            )
        )
    }

    // MARK: - Actions - Keyboard & Paste

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        if event.modifierFlags.contains(.command),
            event.charactersIgnoringModifiers?.lowercased() == "v"
        {
            if let pasted = NSPasteboard.general.string(forType: .string), !pasted.isEmpty {
                onInput?(AskTakeoverInput(kind: .text, text: pasted))
            }
            return
        }
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if !mods.isEmpty || Self.isSpecialKeyCode(event.keyCode) {
            onInput?(
                AskTakeoverInput(
                    kind: .keyDown,
                    keyCode: event.keyCode,
                    modifiers: Self.modifiers(from: event.modifierFlags),
                    text: event.characters
                )
            )
            return
        }
        interpretKeyEvents([event])
    }

    override func keyUp(with event: NSEvent) {
        onInput?(
            AskTakeoverInput(
                kind: .keyUp,
                keyCode: event.keyCode,
                modifiers: Self.modifiers(from: event.modifierFlags)
            )
        )
    }

    // MARK: - Actions - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = NSAttributedString()
        let text: String? =
            if let str = string as? String {
                str
            } else if let attr = string as? NSAttributedString {
                attr.string
            } else {
                nil
            }
        if let text, !text.isEmpty {
            onInput?(AskTakeoverInput(kind: .text, text: text))
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let attr = string as? NSAttributedString {
            marked = attr
        } else if let str = string as? String {
            marked = NSAttributedString(string: str)
        }
    }

    func unmarkText() { marked = NSAttributedString() }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange {
        marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0)
    }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    override func doCommand(by selector: Selector) {
        let mapped: UInt16? =
            switch selector {
            case #selector(insertNewline(_:)): 36
            case #selector(insertTab(_:)): 48
            case #selector(deleteBackward(_:)): 51
            case #selector(deleteForward(_:)): 117
            case #selector(moveUp(_:)): 126
            case #selector(moveDown(_:)): 125
            case #selector(moveLeft(_:)): 123
            case #selector(moveRight(_:)): 124
            default: nil
            }
        if let keyCode = mapped {
            onInput?(AskTakeoverInput(kind: .keyDown, keyCode: keyCode))
        }
    }

    // MARK: - Actions - Geometry

    private func sendPointer(_ kind: AskTakeoverInput.Kind, event: NSEvent, button: Int?) {
        guard let image else { return }
        let local = convert(event.locationInWindow, from: nil)
        let rect = renderedImageRect(for: image)
        guard rect.width > 0, rect.height > 0, rect.contains(local) else { return }
        let u = Double((local.x - rect.minX) / rect.width)
        let v = Double((local.y - rect.minY) / rect.height)
        onInput?(
            AskTakeoverInput(
                kind: kind,
                u: u,
                v: v,
                button: button,
                clickCount: max(1, event.clickCount),
                modifiers: Self.modifiers(from: event.modifierFlags)
            )
        )
    }

    private func renderedImageRect(for image: CGImage) -> CGRect {
        let imageSize = CGSize(width: max(1, image.width), height: max(1, image.height))
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(
            x: (bounds.width - width) / 2,
            y: (bounds.height - height) / 2,
            width: width,
            height: height
        )
    }

    private static func modifiers(from flags: NSEvent.ModifierFlags) -> UInt64 {
        var bits: UInt64 = 0
        if flags.contains(.shift) { bits |= 1 << 0 }
        if flags.contains(.control) { bits |= 1 << 1 }
        if flags.contains(.option) { bits |= 1 << 2 }
        if flags.contains(.command) { bits |= 1 << 3 }
        return bits
    }

    private static func isSpecialKeyCode(_ code: UInt16) -> Bool {
        [36, 48, 51, 53, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126].contains(code)
    }
}
