import AppKit
import OhmDeviceLink
import SwiftUI

/// The Mac's side of the live viewer: holds the picture and turns the pointer, scrolling and the keyboard into input for
/// the other Mac.
struct OrbitAskTakeoverSurface: NSViewRepresentable {
    // MARK: - Static Variables

    enum ClipboardRead {
        case text(String)
        case concealed
        case empty
    }

    /// Read only when the person sends it. Never returns concealed or transient items such as passwords.
    static var clipboardRead: ClipboardRead {
        let board = NSPasteboard.general
        let types = (board.types ?? []).map(\.rawValue)
        if AskTakeoverController.Clipboard.isConcealed(types: types) { return .concealed }
        if let text = board.string(forType: .string), !text.isEmpty { return .text(text) }
        return .empty
    }

    // MARK: - Variables

    let controller: AskTakeoverController
    let passwords: OrbitLivePasswords?
    let state: OrbitLiveSurfaceState
    @Binding var wantsKeyboard: Bool
    @Binding var zoomMode: OrbitLiveCanvas.ZoomMode
    var fullScreenToggle: Int = 0
    let onTopEdge: (Bool) -> Void
    let onTap: () -> Void
    let onEscape: () -> Void

    // MARK: - Actions - NSViewRepresentable

    func makeNSView(context: Context) -> TakeoverNSView { TakeoverNSView(controller: controller) }

    static func dismantleNSView(_ view: TakeoverNSView, coordinator: ()) {
        view.releaseFocus()
    }

    func updateNSView(_ view: TakeoverNSView, context: Context) {
        (view.onTopEdge, view.onTap, view.onEscape) = (onTopEdge, onTap, onEscape)
        view.onZoomed = { zoomMode = $0 ? .manual : .fit }
        let logins = passwords?.logins(for: state.fieldKind) ?? []
        view.update(
            state, showsActualSize: zoomMode == .actual, manual: zoomMode == .manual,
            fullScreenToggle: fullScreenToggle, passwords: passwords, logins: logins)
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
    private static let modifierKeyCodes: [UInt16: NSEvent.ModifierFlags] = [
        54: .command, 55: .command, 56: .shift, 60: .shift,
        58: .option, 61: .option, 59: .control, 62: .control,
    ]

    // MARK: - Variables

    var onTopEdge: ((Bool) -> Void)?
    var onTap: (() -> Void)?
    var onEscape: (() -> Void)?
    var onZoomed: ((Bool) -> Void)?
    private var isPinching = false

    /// Whether the keyboard is the other Mac's, so none of Ohm's shortcuts may take a key first.
    var sendsKeysToRemote: Bool {
        routesInput(
            controlling: state?.isControlling == true, captured: capturesInput,
            live: state?.hasPicture == true && state?.acceptsInput == true)
    }

    /// Local routing only. The other Mac keeps its grant until the person chooses Only Watch or ends the session.
    private(set) var capturesInput = false
    private var escapeHold: Task<Void, Never>?
    private var pendingEscape: (event: NSEvent, generation: UInt64)?
    private var heldModifiers: Set<UInt16> = []
    private var activeCursor: NSCursor = .arrow
    private var lastFullScreenToggle = 0

    private let controller: AskTakeoverController
    private let autofillMenu = AutofillMenu()
    private var autofillOrigin: String?
    private var autofillKind: TakeoverFieldKind?
    private var autofillLogins: [OrbitLivePasswords.Login] = []
    private var autofillTask: Task<Void, Never>?
    private var blockedNoticeView: NSHostingView<TakeoverSecureInputNotice>?
    private var lastClickPoint: CGPoint?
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
        autofillMenu.chose = { [weak self] choice in
            self?.autofillMenu.close()
            guard let self, let origin = self.state?.siteOrigin,
                let url = URL(string: origin),
                let credentialOrigin = CredentialOrigin(url: url)
            else { return }
            let dummy = BrowserCredentialFillRequest(
                id: UUID(), origin: credentialOrigin, topLevelOrigin: credentialOrigin,
                usernameHint: nil, passwordKind: .current, isCrossOriginFrame: false, requestedAt: .now)
            Task { try? await choice.take(dummy) }
        }
        autofillMenu.resized = { [weak self] in self?.placeAutofillMenu() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions - Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window else { return releaseFocus() }
        center.addObserver(
            self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window)
        window.makeFirstResponder(self)
    }

    override func viewDidHide() {
        super.viewDidHide()
        releaseFocus()
    }

    override func resignFirstResponder() -> Bool {
        releaseFocus()
        return super.resignFirstResponder()
    }

    @objc private func windowResignedKey() { releaseFocus() }

    fileprivate func releaseFocus() {
        pendingEscape = nil
        escapeHold?.cancel()
        escapeHold = nil
        heldModifiers.removeAll()
        autofillTask?.cancel()
        autofillTask = nil
        autofillMenu.close()
        hideBlockedNotice()
        setCursor(.arrow)
        controller.releaseInputs()
    }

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

    func update(
        _ state: OrbitLiveSurfaceState, showsActualSize: Bool, manual: Bool = false, fullScreenToggle: Int = 0,
        passwords: OrbitLivePasswords? = nil, logins: [OrbitLivePasswords.Login] = []
    ) {
        let isNewlyShown = state.isShown && self.state?.isShown != true
        if state.isControlling != self.state?.isControlling { capturesInput = state.isControlling }
        if !manual && !showsActualSize && !isPinching { canvas.show(at: 1) }
        (self.state, self.showsActualSize) = (state, showsActualSize)
        if !sendsKeysToRemote {
            escapeHold?.cancel()
            escapeHold = nil
        }
        setAccessibilityLabel(String(localized: "\(state.mac)’s screen"))
        place()
        updateAutofill(passwords: passwords, logins: logins)
        updateBlockedNotice()
        if fullScreenToggle != lastFullScreenToggle {
            lastFullScreenToggle = fullScreenToggle
            window?.toggleFullScreen(nil)
        }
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
        guard let state, !bounds.isEmpty else { return setCursor(.arrow) }
        (canvas.view, canvas.picture) = (bounds.size, state.picture)
        canvas.cover.top = state.controlsHeight
        // A point there is a point here at its actual size.
        if showsActualSize && !isPinching {
            canvas.show(at: state.remote.width / max(1, canvas.fitted.width))
            canvas.follow(pointer)
        } else {
            canvas.settle()
        }
        updateCursorShape()
        drawPicture()
        if !isPinching { controller.setViewport(canvas.pixelSize(scale: window?.backingScaleFactor ?? 2)) }
    }

    /// The canvas measures from the top, and the layer from the bottom.
    private func drawPicture() {
        var rect = canvas.rect
        rect.origin.y = bounds.height - rect.maxY
        controller.picture.place(in: rect)
        if autofillMenu.isShown { placeAutofillMenu() }
        placeBlockedNotice()
    }

    // MARK: - Actions - Autofill & Secure Input

    private func updateAutofill(passwords: OrbitLivePasswords?, logins: [OrbitLivePasswords.Login]) {
        guard let state, state.isShown, state.hasPicture, state.acceptsInput,
            let passwords, let origin = state.siteOrigin, let kind = state.fieldKind, kind.isCredentialField,
            !logins.isEmpty, window?.isVisible == true
        else {
            autofillOrigin = nil
            autofillKind = nil
            autofillLogins = []
            autofillMenu.close()
            return
        }
        if autofillOrigin == origin, autofillKind == kind, autofillLogins == logins {
            if autofillMenu.isShown { placeAutofillMenu() }
            return
        }
        autofillOrigin = origin
        autofillKind = kind
        autofillLogins = logins
        let host = CredentialOrigin(typed: origin)?.host
        let choices = logins.map { login in
            let mark = login.mark(for: kind)
            return AutofillChoice(
                id: login.id.uuidString, title: login.displayTitle, mark: mark, kind: mark.name,
                site: login.host == host ? nil : login.host, opensMenu: true
            ) { [weak self, weak passwords] _ in
                guard let self, let passwords else { return }
                self.autofillTask?.cancel()
                self.autofillTask = Task {
                    await passwords.fill(login, for: kind, into: self.controller)
                }
            }
        }
        autofillMenu.show(choices, selectsFirst: true)
        placeAutofillMenu()
    }

    private func placeAutofillMenu() {
        guard let window, let anchor = fieldScreenRect(in: window) else { return }
        autofillMenu.place(below: anchor, of: window, listsAccounts: true)
    }

    private func fieldScreenRect(in window: NSWindow) -> CGRect? {
        guard let state else { return nil }
        let pic = canvas.rect
        guard pic.width > 0, pic.height > 0 else { return nil }
        let canvasRect: CGRect
        if let norm = state.fieldRect, norm.width > 0, norm.height > 0 {
            canvasRect = CGRect(
                x: pic.minX + norm.minX * pic.width,
                y: pic.minY + norm.minY * pic.height,
                width: norm.width * pic.width,
                height: norm.height * pic.height)
        } else if let point = state.field {
            canvasRect = CGRect(
                x: pic.minX + point.x * pic.width - 80,
                y: pic.minY + point.y * pic.height - 16,
                width: 160, height: 32)
        } else {
            return nil
        }
        let viewRect = CGRect(
            x: canvasRect.minX, y: bounds.height - canvasRect.maxY,
            width: canvasRect.width, height: canvasRect.height)
        return window.convertToScreen(convert(viewRect, to: nil))
    }

    private func updateBlockedNotice() {
        guard let state, state.isShown, state.hasPicture, state.acceptsInput,
            state.fieldBlocked, state.siteOrigin == nil
        else { return hideBlockedNotice() }
        if blockedNoticeView == nil {
            let hosting = NSHostingView(rootView: TakeoverSecureInputNotice())
            hosting.translatesAutoresizingMaskIntoConstraints = true
            addSubview(hosting)
            blockedNoticeView = hosting
        }
        placeBlockedNotice()
    }

    private func placeBlockedNotice() {
        guard let notice = blockedNoticeView else { return }
        notice.layoutSubtreeIfNeeded()
        let size = notice.fittingSize
        let pic = canvas.rect
        let anchor: CGPoint
        if let point = lastClickPoint ?? state?.field {
            anchor = CGPoint(x: pic.minX + point.x * pic.width, y: pic.minY + point.y * pic.height + 24)
        } else {
            anchor = CGPoint(x: pic.midX, y: pic.minY + 64)
        }
        let x = min(max(12, anchor.x - size.width / 2), max(12, bounds.width - size.width - 12))
        let topY = min(max(56, anchor.y), max(56, bounds.height - size.height - 12))
        let y = bounds.height - topY - size.height
        notice.frame = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    private func hideBlockedNotice() {
        blockedNoticeView?.removeFromSuperview()
        blockedNoticeView = nil
    }

    // MARK: - Actions - Pointer

    override func mouseEntered(with event: NSEvent) { move(event) }
    override func mouseExited(with event: NSEvent) {
        setCursor(.arrow)
        setAtTopEdge(false)
    }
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

    override func magnify(with event: NSEvent) {
        if event.phase == .began || event.phase == .changed {
            isPinching = true
            showsActualSize = false
            canvas.zoom(by: 1 + event.magnification, around: location(of: event))
            drawPicture()
        } else {
            isPinching = false
            onZoomed?(canvas.zoom != 1)
            place()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard !isPinching else { return }
        var dx = event.scrollingDeltaX
        var dy = event.scrollingDeltaY
        // When zoomed in, pan locally first and pass any overflow delta smoothly to the remote Mac.
        if canvas.zoom > 1, !showsActualSize, event.hasPreciseScrollingDeltas {
            let left = canvas.move(by: CGSize(width: dx, height: dy))
            drawPicture()
            dx = left.width
            dy = left.height
            guard dx != 0 || dy != 0 else { return }
        }
        guard sendsKeysToRemote, let point = canvas.point(at: location(of: event)) else { return }
        let scale: Double = event.hasPreciseScrollingDeltas ? 1 : 12
        controller.sendInput(
            AskTakeoverInput(
                kind: .scroll, u: point.u, v: point.v, deltaX: Double(dx) * scale,
                deltaY: Double(dy) * scale, modifiers: Self.modifiers(event.modifierFlags)))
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
        guard canvas.point(at: location(of: event)) != nil else { return }
        window?.makeFirstResponder(self)
        if state?.isControlling != true {
            onTap?()
            return
        }
        if state?.acceptsInput == true, state?.hasPicture == true { capturesInput = true }
        if let pt = canvas.point(at: location(of: event)) {
            lastClickPoint = CGPoint(x: pt.u, y: pt.v)
            placeBlockedNotice()
        }
        send(.pointerDown, event, button: button)
    }

    private func send(_ kind: AskTakeoverInput.Kind, _ event: NSEvent, button: Int?) {
        pointer = location(of: event)
        if showsActualSize {
            canvas.follow(pointer)
            drawPicture()
        }
        if kind == .pointerMove || kind == .pointerDown { updateCursorShape() }
        guard sendsKeysToRemote else { return }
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

    // MARK: - Actions - Local Cursor

    override func cursorUpdate(with event: NSEvent) {
        pointer = location(of: event)
        updateCursorShape()
    }

    /// Keeps the native local cursor visible at 0ms latency and adapts its shape to the remote field.
    private func updateCursorShape() {
        guard sendsKeysToRemote, state?.isPillHovered == false,
            window?.isKeyWindow == true, bounds.contains(pointer),
            let point = canvas.point(at: pointer)
        else { return setCursor(.arrow) }
        let insideField =
            state?.fieldRect.map {
                $0.width > 0 && $0.height > 0 && $0.contains(CGPoint(x: point.u, y: point.v))
            } ?? false
        setCursor(insideField ? .iBeam : .arrow)
    }

    private func setCursor(_ cursor: NSCursor) {
        guard activeCursor !== cursor else { return }
        activeCursor = cursor
        cursor.set()
    }

    // MARK: - Actions - Keyboard

    // gdp: law Remote input requires live Control: result implies (controlling && live)
    // gdp: law A local release keeps shortcuts here: !captured implies !result
    private func routesInput(controlling: Bool, captured: Bool, live: Bool) -> Bool {
        return controlling && captured && live
    }

    /// Takes ⌘W, ⌘C and the rest for the other Mac before the menu bar does.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard sendsKeysToRemote, window?.firstResponder === self, event.type == .keyDown,
            !event.modifierFlags.isDisjoint(with: [.command, .control])
        else { return super.performKeyEquivalent(with: event) }
        flushEscape()
        // AppKit never says when a key pressed with ⌘ comes up.
        press(event.keyCode, modifiers: Self.modifiers(event.modifierFlags), text: event.characters)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        guard sendsKeysToRemote, let flag = Self.modifierKeyCodes[event.keyCode] else {
            return super.flagsChanged(with: event)
        }
        let isDown = event.modifierFlags.contains(flag)
        if isDown {
            guard heldModifiers.insert(event.keyCode).inserted else { return }
        } else {
            guard heldModifiers.remove(event.keyCode) != nil else { return }
        }
        controller.sendInput(
            AskTakeoverInput(
                kind: isDown ? .keyDown : .keyUp, keyCode: event.keyCode,
                modifiers: Self.modifiers(event.modifierFlags)))
    }

    override func keyDown(with event: NSEvent) {
        if autofillMenu.isShown, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
            switch event.keyCode {
            case 125:
                autofillMenu.move(by: 1)
                return
            case 126:
                autofillMenu.move(by: -1)
                return
            case 36, 76:
                if autofillMenu.chooseSelection() { return }
            case Self.escapeKeyCode:
                autofillMenu.close()
                return
            default: break
            }
        }
        if event.keyCode == Self.escapeKeyCode {
            if event.isARepeat || pendingEscape != nil { return }
            guard sendsKeysToRemote else {
                onEscape?()
                return
            }
            if !hasMarkedText() {
                let generation = controller.inputGeneration
                pendingEscape = (event, generation)
                escapeHold = Task { [weak self] in
                    guard (try? await Task.sleep(for: .milliseconds(600))) != nil,
                        let self, sendsKeysToRemote, controller.inputGeneration == generation
                    else { return }
                    escapeHold = nil
                    controller.releaseInputs(discardPending: true)
                    heldModifiers.removeAll()
                    capturesInput = false
                    setCursor(.arrow)
                }
                return
            }
        }
        guard sendsKeysToRemote else { return super.keyDown(with: event) }
        flushEscape()
        // Allow dead keys and Option-typed characters (e.g. Option+E, €) through the input method;
        // Option + special keys (arrows, Delete, Space) and Command/Control shortcuts go over as key chords.
        let types =
            event.modifierFlags.isDisjoint(with: [.command, .control])
            && !Self.specialKeyCodes.contains(event.keyCode)
            && !(event.modifierFlags.contains(.option) && event.keyCode == 49)
        // An input method keeps Return, Escape and the arrows while it composes.
        guard !types, !hasMarkedText() else { return interpretKeyEvents([event]) }
        controller.sendInput(
            AskTakeoverInput(
                kind: .keyDown, keyCode: event.keyCode, modifiers: Self.modifiers(event.modifierFlags),
                text: event.characters))
    }

    /// A second key makes the pending Escape a tap, even when the person has not lifted it yet.
    private func flushEscape() {
        guard let (down, generation) = pendingEscape else { return }
        pendingEscape = nil
        guard let hold = escapeHold else { return }
        hold.cancel()
        escapeHold = nil
        if sendsKeysToRemote, controller.inputGeneration == generation {
            press(down.keyCode, modifiers: Self.modifiers(down.modifierFlags), text: down.characters)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == Self.escapeKeyCode, pendingEscape != nil { return flushEscape() }
        guard sendsKeysToRemote else { return super.keyUp(with: event) }
        flushEscape()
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
        guard sendsKeysToRemote, let text = string as? String ?? (string as? NSAttributedString)?.string, !text.isEmpty
        else { return }
        flushEscape()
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
    /// An input method's choices come up at the focused field when known, or else by the pointer.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        if let window, let rect = fieldScreenRect(in: window) { return rect }
        let place = NSRect(x: pointer.x, y: bounds.height - pointer.y, width: 1, height: 1)
        return window?.convertToScreen(convert(place, to: nil)) ?? .zero
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    /// Every key that is a command went to the other Mac as a key already.
    override func doCommand(by selector: Selector) {}
}

private struct TakeoverSecureInputNotice: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.caption.weight(.semibold))
            Text("macOS blocks typing into this password field from Screen Sharing. Type it on that Mac.")
                .font(.callout)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .orbitFloatingSurface(in: .capsule, prominence: .pill)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("orbit-live-secure-input-notice")
    }
}
