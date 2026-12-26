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

    static func dismantleUIView(_ view: TakeoverUIView, coordinator: Void) {
        view.releaseKeyboard()
    }

    func updateUIView(_ view: TakeoverUIView, context: Context) {
        view.onTap = onTap
        view.onKeyboardDismissed = { if wantsKeyboard { wantsKeyboard = false } }
        view.onZoomed = { if showsActualSize { showsActualSize = false } }
        view.update(state, showsActualSize: showsActualSize)
        view.updateKeyboard(isShown: wantsKeyboard)
    }
}

final class TakeoverUIView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    // MARK: - Static Variables

    private static let returnKeyCode: UInt16 = 36
    private static let deleteKeyCode: UInt16 = 51
    private static let escapeKeyCode: UInt16 = 53
    /// The Mac's codes for the keys that type nothing, which always go over as keys.
    private static let specialKeys: [UIKeyboardHIDUsage: UInt16] = [
        .keyboardTab: 48, .keyboardEscape: escapeKeyCode, .keyboardDeleteForward: 117,
        .keyboardHome: 115, .keyboardEnd: 119, .keyboardPageUp: 116, .keyboardPageDown: 121,
        .keyboardLeftArrow: 123, .keyboardRightArrow: 124, .keyboardDownArrow: 125, .keyboardUpArrow: 126,
        .keyboardF1: 122, .keyboardF2: 120, .keyboardF3: 99, .keyboardF4: 118, .keyboardF5: 96, .keyboardF6: 97,
        .keyboardF7: 98, .keyboardF8: 100, .keyboardF9: 101, .keyboardF10: 109, .keyboardF11: 103, .keyboardF12: 111,
    ]
    /// Those the system types itself, until a modifier makes something else of them.
    private static let editingKeys: [UIKeyboardHIDUsage: UInt16] = [
        .keyboardReturnOrEnter: returnKeyCode, .keypadEnter: 76, .keyboardDeleteOrBackspace: deleteKeyCode,
    ]
    /// Those that type a character, by their place on the keyboard. They go over as keys only in a shortcut.
    private static let characterKeys: [UIKeyboardHIDUsage: UInt16] = [
        .keyboardA: 0, .keyboardB: 11, .keyboardC: 8, .keyboardD: 2, .keyboardE: 14, .keyboardF: 3, .keyboardG: 5,
        .keyboardH: 4, .keyboardI: 34, .keyboardJ: 38, .keyboardK: 40, .keyboardL: 37, .keyboardM: 46, .keyboardN: 45,
        .keyboardO: 31, .keyboardP: 35, .keyboardQ: 12, .keyboardR: 15, .keyboardS: 1, .keyboardT: 17, .keyboardU: 32,
        .keyboardV: 9, .keyboardW: 13, .keyboardX: 7, .keyboardY: 16, .keyboardZ: 6,
        .keyboard1: 18, .keyboard2: 19, .keyboard3: 20, .keyboard4: 21, .keyboard5: 23, .keyboard6: 22, .keyboard7: 26,
        .keyboard8: 28, .keyboard9: 25, .keyboard0: 29,
        .keyboardHyphen: 27, .keyboardEqualSign: 24, .keyboardOpenBracket: 33, .keyboardCloseBracket: 30,
        .keyboardBackslash: 42, .keyboardNonUSBackslash: 10, .keyboardSemicolon: 41, .keyboardQuote: 39,
        .keyboardGraveAccentAndTilde: 50, .keyboardComma: 43, .keyboardPeriod: 47, .keyboardSlash: 44,
        .keyboardSpacebar: 49,
    ]
    private static let shortcutModifiers: UIKeyModifierFlags = [.command, .control]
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
    private var showsKeyboard = false
    private let noKeyboard = UIView()
    private var repeating: (keyCode: UInt16, task: Task<Void, Never>)?

    override var canBecomeFirstResponder: Bool { true }
    /// Nothing in place of the on-screen keyboard while only a hardware one is in use.
    override var inputView: UIView? { showsKeyboard ? nil : noKeyboard }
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

    /// Holds the keyboard all through Control, so a hardware one works at once, with or without the one on screen.
    func updateKeyboard(isShown: Bool) {
        if isShown != showsKeyboard {
            showsKeyboard = isShown
            if isFirstResponder { reloadInputViews() }
        }
        let holds = isShown || state?.isControlling == true
        if holds, !isFirstResponder {
            becomeFirstResponder()
        } else if !holds, isFirstResponder {
            resignFirstResponder()
        }
    }

    func insertText(_ text: String) {
        if text == "\n" {
            press(Self.returnKeyCode)
        } else {
            controller.sendInput(AskTakeoverInput(kind: .text, text: text))
        }
    }

    func deleteBackward() { press(Self.deleteKeyCode) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { releaseKeyboard() }
    }

    fileprivate func releaseKeyboard() {
        stopRepeating()
        controller.releaseInputs()
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            releaseKeyboard()
            onKeyboardDismissed?()
        }
        return resigned
    }

    private func press(_ keyCode: UInt16, modifiers: UInt64 = 0, text: String? = nil) {
        controller.sendInput(AskTakeoverInput(kind: .keyDown, keyCode: keyCode, modifiers: modifiers, text: text))
        controller.sendInput(AskTakeoverInput(kind: .keyUp, keyCode: keyCode, modifiers: modifiers))
    }

    // MARK: - Actions - Hardware Keyboard

    /// Takes ⌘W, Tab and the rest for the other Mac before Ohm's own shortcuts do, and leaves typing to the system.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let left = presses.filter { $0.key.map(take) != true }
        if !left.isEmpty { super.pressesBegan(left, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses)
        super.pressesCancelled(presses, with: event)
    }

    private func take(_ key: UIKey) -> Bool {
        guard state?.isControlling == true, let keyCode = Self.keyCode(for: key) else { return false }
        let modifiers = Self.modifiers(key.modifierFlags)
        guard key.modifierFlags.isDisjoint(with: Self.shortcutModifiers) else {
            // It comes up at once, as from a Mac, so nothing stays down there when ⌘ is let go of first.
            press(keyCode, modifiers: modifiers, text: Self.characterKeys[key.keyCode].map { _ in key.characters })
            return true
        }
        hold(AskTakeoverInput(kind: .keyDown, keyCode: keyCode, modifiers: modifiers))
        return true
    }

    /// Presses a key until it is let go of. The system repeats only what it types itself, so this repeats the rest.
    private func hold(_ input: AskTakeoverInput) {
        stopRepeating()
        guard window != nil, controller.sendInput(input), let keyCode = input.keyCode, keyCode != Self.escapeKeyCode
        else { return }
        let generation = controller.inputGeneration
        let task = Task { [weak self, weak controller] in
            var pause = Duration.milliseconds(400)
            while (try? await Task.sleep(for: pause)) != nil {
                guard !Task.isCancelled, self?.window != nil, let controller,
                    controller.inputGeneration == generation, controller.isControlling, controller.sendInput(input)
                else { return }
                pause = .milliseconds(50)
            }
        }
        repeating = (keyCode, task)
    }

    /// The controller drops the release of a key it never pressed, such as one the system typed.
    private func release(_ presses: Set<UIPress>) {
        for key in presses.compactMap(\.key) {
            guard let keyCode = Self.specialKeys[key.keyCode] ?? Self.editingKeys[key.keyCode] else { continue }
            if repeating?.keyCode == keyCode { stopRepeating() }
            controller.sendInput(
                AskTakeoverInput(kind: .keyUp, keyCode: keyCode, modifiers: Self.modifiers(key.modifierFlags)))
        }
    }

    private func stopRepeating() {
        repeating?.task.cancel()
        repeating = nil
    }

    /// The Mac's code for a key that goes over as one, or nil for one the system types.
    private static func keyCode(for key: UIKey) -> UInt16? {
        if let special = specialKeys[key.keyCode] { return special }
        if let editing = editingKeys[key.keyCode] { return modifiers(key.modifierFlags) == 0 ? nil : editing }
        return key.modifierFlags.isDisjoint(with: shortcutModifiers) ? nil : characterKeys[key.keyCode]
    }

    private static func modifiers(_ flags: UIKeyModifierFlags) -> UInt64 {
        let bits: [(UIKeyModifierFlags, UInt64)] = [(.shift, 1), (.control, 2), (.alternate, 4), (.command, 8)]
        return bits.reduce(0) { flags.contains($1.0) ? $0 | $1.1 : $0 }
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
