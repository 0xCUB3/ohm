import SwiftUI
import UIKit

/// The iPhone's and iPad's side of the live viewer: holds the picture, zooms and moves it here, and turns taps, drags,
/// scrolling and the keyboard into input for the other Mac.
struct OrbitAskTakeoverSurface: UIViewRepresentable {
    // MARK: - Variables

    let controller: AskTakeoverController
    let state: OrbitLiveSurfaceState
    @Binding var wantsKeyboard: Bool
    @Binding var showsActualSize: Bool
    let onTopEdge: (Bool) -> Void
    let onTap: () -> Void
    let onEscape: () -> Void

    // MARK: - Actions - UIViewRepresentable

    func makeUIView(context: Context) -> TakeoverUIView { TakeoverUIView(controller: controller) }

    func updateUIView(_ view: TakeoverUIView, context: Context) {
        view.onTap = onTap
        view.onKeyboardDismissed = { if wantsKeyboard { wantsKeyboard = false } }
        view.onZoomed = { if showsActualSize { showsActualSize = false } }
        view.update(state, showsActualSize: showsActualSize)
        if wantsKeyboard, !view.isFirstResponder {
            view.becomeFirstResponder()
        } else if !wantsKeyboard, view.isFirstResponder {
            view.resignFirstResponder()
        }
    }
}

final class TakeoverUIView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    // MARK: - Static Variables

    private static let returnKeyCode: UInt16 = 36
    private static let deleteKeyCode: UInt16 = 51
    private static let doubleTapTime: TimeInterval = 0.35
    private static let doubleTapDistance: CGFloat = 24
    private static let scrollSpeed: CGFloat = 1.5
    /// From here on the picture is asked for as large as it comes.
    private static let magnified: CGFloat = 1.5

    // MARK: - Variables

    var onTap: (() -> Void)?
    var onKeyboardDismissed: (() -> Void)?
    /// Called once the person zooms by hand.
    var onZoomed: (() -> Void)?

    private let controller: AskTakeoverController
    private var state: OrbitLiveSurfaceState?
    private var canvas = OrbitLiveCanvas()
    private var showsActualSize = false
    private var isPinching = false
    private var lastTap: (time: TimeInterval, place: CGPoint)?
    private let drag = UIPanGestureRecognizer()
    private var touchedAt = CGPoint.zero

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no

    // MARK: - Initializers

    init(controller: AskTakeoverController) {
        self.controller = controller
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        clipsToBounds = true
        layer.addSublayer(controller.picture.layer)
        isAccessibilityElement = true
        accessibilityTraits = [.image, .allowsDirectInteraction]

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let secondaryTap = UITapGestureRecognizer(target: self, action: #selector(pressedLong))
        secondaryTap.buttonMaskRequired = .secondary
        // The mask says nothing about a finger, whose every tap would count.
        secondaryTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(pressedLong))
        drag.addTarget(self, action: #selector(dragged))
        drag.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        (scroll.minimumNumberOfTouches, scroll.maximumNumberOfTouches) = (2, 2)
        scroll.allowedScrollTypesMask = .all
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for recognizer in [drag, scroll, pinch] { recognizer.delegate = self }
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
        for recognizer in [tap, secondaryTap, longPress, drag, scroll, pinch, hover] {
            addGestureRecognizer(recognizer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions - Layout

    func update(_ state: OrbitLiveSurfaceState, showsActualSize: Bool) {
        self.state = state
        accessibilityLabel = String(localized: "\(state.mac)’s screen")
        canvas.picture = state.picture
        if showsActualSize != self.showsActualSize {
            self.showsActualSize = showsActualSize
            let actual = state.remote.width / max(1, canvas.fitted.width)
            canvas.show(
                at: showsActualSize ? min(OrbitLiveCanvas.zooms.upperBound, max(1, actual)) : 1)
        }
        place()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    private func place() {
        guard !bounds.isEmpty else { return }
        canvas.view = bounds.size
        canvas.settle()
        controller.picture.place(in: canvas.rect)
        guard !isPinching else { return }
        let scale =
            traitCollection.displayScale * (canvas.zoom >= Self.magnified ? OrbitLiveCanvas.zooms.upperBound : 1)
        controller.setViewport(CGSize(width: bounds.width * scale, height: bounds.height * scale))
    }

    // MARK: - Actions - Keyboard

    func insertText(_ text: String) {
        if text == "\n" {
            press(Self.returnKeyCode)
        } else {
            controller.sendInput(AskTakeoverInput(kind: .text, text: text))
        }
    }

    func deleteBackward() { press(Self.deleteKeyCode) }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onKeyboardDismissed?() }
        return resigned
    }

    private func press(_ keyCode: UInt16) {
        controller.sendInput(AskTakeoverInput(kind: .keyDown, keyCode: keyCode))
        controller.sendInput(AskTakeoverInput(kind: .keyUp, keyCode: keyCode))
    }

    // MARK: - Actions - Pointer

    /// Clicks at once. A second tap soon after is the second click of a double-click, as a mouse sends it.
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard state?.isControlling == true else {
            onTap?()
            return
        }
        let (place, now) = (gesture.location(in: self), ProcessInfo.processInfo.systemUptime)
        let isSecond =
            lastTap.map {
                now - $0.time < Self.doubleTapTime
                    && hypot($0.place.x - place.x, $0.place.y - place.y) < Self.doubleTapDistance
            } ?? false
        lastTap = isSecond ? nil : (now, place)
        click(at: place, button: 0, count: isSecond ? 2 : 1)
    }

    @objc private func pressedLong(_ gesture: UIGestureRecognizer) {
        let begins = gesture is UITapGestureRecognizer ? gesture.state == .ended : gesture.state == .began
        if begins { click(at: gesture.location(in: self), button: 1, count: 1) }
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        if gesture.state == .changed { send(.pointerMove, at: gesture.location(in: self)) }
    }

    /// Drags on the other Mac, or moves a magnified picture while only watching.
    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        let (place, moved) = (gesture.location(in: self), gesture.translation(in: self))
        guard state?.isControlling == true else {
            if gesture.state == .changed { _ = move(by: moved) }
            return gesture.setTranslation(.zero, in: self)
        }
        switch gesture.state {
        case .began:
            // It began where the finger came down, not where it was first known to drag.
            send(.pointerDown, at: touchedAt, button: 0, count: 1)
            send(.pointerMove, at: place, button: 0, clamps: true)
        case .changed: send(.pointerMove, at: place, button: 0, clamps: true)
        case .ended, .cancelled, .failed: send(.pointerUp, at: place, button: 0, count: 1, clamps: true)
        default: break
        }
    }

    private func click(at place: CGPoint, button: Int, count: Int) {
        send(.pointerDown, at: place, button: button, count: count)
        send(.pointerUp, at: place, button: button, count: count)
    }

    private func send(
        _ kind: AskTakeoverInput.Kind, at place: CGPoint, button: Int? = nil, count: Int? = nil, clamps: Bool = false
    ) {
        guard let point = canvas.point(at: place, clamps: clamps) else { return }
        controller.sendInput(
            AskTakeoverInput(kind: kind, u: point.u, v: point.v, button: button, clickCount: count))
    }

    // MARK: - Actions - Scrolling & Zooming

    /// Moves a magnified picture first, and scrolls on the other Mac with what is left at its edge.
    @objc private func scrolled(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed else { return }
        let left = move(by: gesture.translation(in: self))
        gesture.setTranslation(.zero, in: self)
        guard !isPinching, left != .zero, let point = canvas.point(at: gesture.location(in: self)) else { return }
        controller.sendInput(
            AskTakeoverInput(
                kind: .scroll, u: point.u, v: point.v, deltaX: Double(left.width * Self.scrollSpeed),
                deltaY: Double(left.height * Self.scrollSpeed)))
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            isPinching = true
            // A drag the first finger began isn't one any more.
            drag.isEnabled = false
            drag.isEnabled = true
        case .changed:
            canvas.zoom(by: gesture.scale, around: gesture.location(in: self))
            gesture.scale = 1
            place()
        case .ended, .cancelled, .failed:
            isPinching = false
            showsActualSize = false
            onZoomed?()
            place()
        default: break
        }
    }

    private func move(by distance: CGPoint) -> CGSize {
        let left = canvas.move(by: CGSize(width: distance.x, height: distance.y))
        controller.picture.place(in: canvas.rect)
        return left
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === drag { touchedAt = touch.location(in: self) }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        // Two fingers zoom and move the picture together. A drag of one finger goes on its own.
        gestureRecognizer !== drag && other !== drag
    }
}
