import AppKit
import Carbon.HIToolbox
import Foundation
import OhmAgentRuntime
import OhmDeviceLink
import OhmPageProbe

/// Human-only input boundary translating normalized remote pointer, scroll, keyboard, and 2FA code
/// events into native host input on a `BrowserPage` or native app window.
///
/// Never writes codes or typed text to the host clipboard, never exposes input to agents, transcripts,
/// receipts, or logs, and always releases any held keys or mouse buttons on teardown.
@MainActor
final class OhmTakeoverInput {
    // MARK: - Types

    enum Target {
        case browserPage(BrowserPage)
        case appWindow(OhmMacComputerWindow)
    }

    // MARK: - Static Variables

    private static let inputTimeout: Duration = .seconds(2)
    private static let focusQueryScript = """
        const el = document.activeElement;
        if (!el) return false;
        const tag = (el.tagName || '').toUpperCase();
        if (tag === 'TEXTAREA') return !el.disabled && !el.readOnly;
        if (tag === 'INPUT') {
          const t = (el.type || 'text').toLowerCase();
          return !['button','submit','reset','checkbox','radio','file','image','range','color','hidden'].includes(t)
            && !el.disabled && !el.readOnly;
        }
        return Boolean(el.isContentEditable);
        """

    private static let submitCodeScript = """
        const code = String(codeValue ?? '').trim();
        if (!code) return false;
        function isVisible(el) {
          if (!el) return false;
          const r = el.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return false;
          const s = getComputedStyle(el);
          return s.visibility !== 'hidden' && s.display !== 'none';
        }
        function setVal(input, value) {
          const proto = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
          if (proto && proto.set) proto.set.call(input, value);
          else input.value = value;
          input.dispatchEvent(new Event('input', { bubbles: true }));
          input.dispatchEvent(new Event('change', { bubbles: true }));
        }
        const inputs = Array.from(document.querySelectorAll('input')).filter(el => !el.disabled && !el.readOnly && isVisible(el));
        const otpSingle = inputs.find(el => (el.autocomplete || '').toLowerCase() === 'one-time-code')
          || inputs.find(el => /otp|totp|2fa|mfa|code|token|verify|passcode/i.test((el.name || '') + ' ' + (el.id || '') + ' ' + (el.placeholder || '') + ' ' + (el.getAttribute('aria-label') || '')));
        if (otpSingle) {
          const maxLen = parseInt(otpSingle.getAttribute('maxlength') || '0', 10);
          if (maxLen === 1) {
            const digits = inputs.filter(el => parseInt(el.getAttribute('maxlength') || '0', 10) === 1);
            if (digits.length >= code.length) {
              for (let i = 0; i < code.length; i++) {
                digits[i].focus();
                setVal(digits[i], code[i]);
              }
              return true;
            }
          }
          otpSingle.focus();
          setVal(otpSingle, code);
          return true;
        }
        const active = document.activeElement;
        if (active && active.tagName === 'INPUT' && isVisible(active)) {
          setVal(active, code);
          return true;
        }
        const fallback = inputs.find(el => ['text', 'tel', 'number', 'password', ''].includes((el.type || '').toLowerCase()));
        if (fallback) {
          fallback.focus();
          setVal(fallback, code);
          return true;
        }
        return false;
        """

    // MARK: - Variables

    private var heldKeyCodes: Set<UInt16> = []
    private var heldMouseButtons: Set<Int> = []
    private var lastPointerPoint: CGPoint = .zero

    // MARK: - Initializers

    init() {}

    // MARK: - Actions - Input Dispatch

    /// Applies one batch of validated human input events to `target`.
    func apply(_ events: [TakeoverInputEvent], to target: Target) async {
        for event in events {
            switch target {
            case .browserPage(let page):
                await applyToBrowserPage(event, page: page)
            case .appWindow(let window):
                applyToAppWindow(event, window: window)
            }
        }
    }

    /// Injects a human-supplied 2FA one-time code directly into the page without touching clipboard or logs.
    func submitCode(_ code: String, into page: BrowserPage) async -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return false }
        if let result = try? await page.credentialMainFrameEvaluator?(
            Self.submitCodeScript, ["codeValue": trimmed]) as? Bool,
            result
        {
            _ = await page.enginePage.deliver(.press(BrowserAgentKey.enter.pageKey), timeout: Self.inputTimeout)
            return true
        }
        // Fallback: type into currently focused field through the engine's direct human-input boundary.
        let delivered = await page.enginePage.deliver(.type(trimmed), timeout: Self.inputTimeout)
        if delivered != nil {
            _ = await page.enginePage.deliver(.press(BrowserAgentKey.enter.pageKey), timeout: Self.inputTimeout)
            return true
        }
        return false
    }

    /// Reports whether the target currently has a text input focused (used by iPhone/iPad to raise keyboard).
    func isTextInputFocused(on target: Target) async -> Bool {
        switch target {
        case .browserPage(let page):
            let scripts = OhmEnginePageScripts(page: page.enginePage, timeout: .milliseconds(400))
            return (try? await OhmPageProbeExecutor(page: scripts).evaluate(Self.focusQueryScript)) as? Bool ?? false
        case .appWindow:
            return false
        }
    }

    /// Releases every currently held key and mouse button on `target` so teardown never leaves stuck modifiers or drags.
    func releaseHeldInputs(on target: Target) {
        let buttons = heldMouseButtons
        let keys = heldKeyCodes
        heldMouseButtons.removeAll()
        heldKeyCodes.removeAll()

        switch target {
        case .browserPage(let page):
            let view = page.nativeView
            guard let window = view.window else { return }
            let windowPoint = view.convert(lastPointerPoint, to: nil)
            for button in buttons {
                let eventType: NSEvent.EventType = button == 1 ? .rightMouseUp : .leftMouseUp
                if let event = NSEvent.mouseEvent(
                    with: eventType, location: windowPoint, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
                {
                    if button == 1 { view.rightMouseUp(with: event) } else { view.mouseUp(with: event) }
                }
            }
            for keyCode in keys {
                if let event = NSEvent.keyEvent(
                    with: .keyUp, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)
                {
                    view.keyUp(with: event)
                }
            }
        case .appWindow(let window):
            let source = CGEventSource(stateID: .privateState)
            for keyCode in keys {
                if let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                    event.postToPid(window.pid)
                }
            }
            for button in buttons {
                let type: NSEvent.EventType = button == 1 ? .rightMouseUp : .leftMouseUp
                let location = CGPoint(
                    x: lastPointerPoint.x,
                    y: CGDisplayBounds(CGMainDisplayID()).height - lastPointerPoint.y)
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id),
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 0)?.cgEvent?.postToPid(window.pid)
            }
        }
    }

    /// Pure geometry helper exposed for unit testing coordinate validation.
    nonisolated static func clampedPoint(u: Double?, v: Double?, size: CGSize) -> CGPoint? {
        guard let u, let v, u.isFinite, v.isFinite,
            u >= 0.0, u <= 1.0, v >= 0.0, v <= 1.0,
            size.width > 0, size.height > 0
        else { return nil }
        return CGPoint(x: u * size.width, y: v * size.height)
    }

    // MARK: - Actions - Browser Page

    private func applyToBrowserPage(_ event: TakeoverInputEvent, page: BrowserPage) async {
        let view = page.nativeView
        let size =
            view.bounds.size.width > 0 && view.bounds.size.height > 0
            ? view.bounds.size : CGSize(width: 1280, height: 800)

        switch event.kind {
        case .pointerMove:
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size) else { return }
            lastPointerPoint = Self.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            if !heldMouseButtons.isEmpty, let window = view.window {
                let windowPoint = view.convert(lastPointerPoint, to: nil)
                let type: NSEvent.EventType = heldMouseButtons.contains(1) ? .rightMouseDragged : .leftMouseDragged
                if let drag = NSEvent.mouseEvent(
                    with: type, location: windowPoint, modifierFlags: Self.nsModifiers(event.modifierSet),
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                {
                    if heldMouseButtons.contains(1) {
                        view.rightMouseDragged(with: drag)
                    } else {
                        view.mouseDragged(with: drag)
                    }
                    return
                }
            }
            _ = await page.enginePage.deliver(
                .hover(at: PagePoint(x: topLeft.x, y: topLeft.y)), timeout: Self.inputTimeout)

        case .pointerDown:
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size) else { return }
            let button = event.button ?? 0
            heldMouseButtons.insert(button)
            lastPointerPoint = Self.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            if let window = view.window {
                window.makeFirstResponder(view)
                let windowPoint = view.convert(lastPointerPoint, to: nil)
                let type: NSEvent.EventType = button == 1 ? .rightMouseDown : .leftMouseDown
                if let mouse = NSEvent.mouseEvent(
                    with: type, location: windowPoint, modifierFlags: Self.nsModifiers(event.modifierSet),
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: max(1, event.clickCount ?? 1), pressure: 1)
                {
                    if button == 1 { view.rightMouseDown(with: mouse) } else { view.mouseDown(with: mouse) }
                    return
                }
            }
            // Background/headless tab fallback via engine direct input.
            let pointerButton: PointerButton = button == 1 ? .secondary : .primary
            _ = await page.enginePage.deliver(
                .click(
                    at: PagePoint(x: topLeft.x, y: topLeft.y), button: pointerButton,
                    count: max(1, event.clickCount ?? 1), modifiers: Self.pageModifiers(event.modifierSet)),
                timeout: Self.inputTimeout)

        case .pointerUp:
            let button = event.button ?? 0
            heldMouseButtons.remove(button)
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size) else { return }
            lastPointerPoint = Self.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            if let window = view.window {
                let windowPoint = view.convert(lastPointerPoint, to: nil)
                let type: NSEvent.EventType = button == 1 ? .rightMouseUp : .leftMouseUp
                if let mouse = NSEvent.mouseEvent(
                    with: type, location: windowPoint, modifierFlags: Self.nsModifiers(event.modifierSet),
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: max(1, event.clickCount ?? 1), pressure: 0)
                {
                    if button == 1 { view.rightMouseUp(with: mouse) } else { view.mouseUp(with: mouse) }
                }
            }

        case .scroll:
            guard let dx = event.deltaX, let dy = event.deltaY, dx.isFinite, dy.isFinite else { return }
            let clampedDX = max(-2400, min(2400, dx))
            let clampedDY = max(-2400, min(2400, dy))
            if let window = view.window,
                let cgEvent = CGEvent(
                    scrollWheelEvent2Source: CGEventSource(stateID: .privateState),
                    units: .pixel,
                    wheelCount: 2,
                    wheel1: Int32(clampedDY.rounded()),
                    wheel2: Int32(clampedDX.rounded()),
                    wheel3: 0),
                let scrollEvent = NSEvent(cgEvent: cgEvent)
            {
                _ = window
                view.scrollWheel(with: scrollEvent)
            } else {
                let script = "window.scrollBy(\((-clampedDX).rounded()), \((-clampedDY).rounded()));"
                _ = await page.enginePage.evaluate(script, in: .agent, timeout: Self.inputTimeout)
            }

        case .keyDown:
            if let keyCode = event.keyCode {
                heldKeyCodes.insert(keyCode)
                if let pageKey = Self.pageKey(for: keyCode) {
                    _ = await page.enginePage.deliver(
                        .press(pageKey, modifiers: Self.pageModifiers(event.modifierSet)),
                        timeout: Self.inputTimeout)
                    return
                }
                if let window = view.window,
                    let keyEvent = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: Self.nsModifiers(event.modifierSet),
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: event.text ?? "", charactersIgnoringModifiers: event.text ?? "",
                        isARepeat: false, keyCode: keyCode)
                {
                    view.keyDown(with: keyEvent)
                }
            }

        case .keyUp:
            if let keyCode = event.keyCode {
                heldKeyCodes.remove(keyCode)
                if let window = view.window,
                    let keyEvent = NSEvent.keyEvent(
                        with: .keyUp, location: .zero, modifierFlags: Self.nsModifiers(event.modifierSet),
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                        keyCode: keyCode)
                {
                    view.keyUp(with: keyEvent)
                }
            }

        case .text:
            guard let text = event.text, !text.isEmpty, text.count <= 4096 else { return }
            if let inputClient = view as? NSTextInputClient, view.window != nil {
                inputClient.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            } else {
                _ = await page.enginePage.deliver(.type(text), timeout: Self.inputTimeout)
            }
        }
    }

    // MARK: - Actions - Native App Window

    private func applyToAppWindow(_ event: TakeoverInputEvent, window: OhmMacComputerWindow) {
        // Pause remote app-window input if the person at the host Mac is actively using local HID.
        let localKinds: [CGEventType] = [.leftMouseDown, .rightMouseDown, .keyDown]
        let quiet =
            localKinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 1
        guard quiet > 0.35 else { return }

        let bounds = window.boundsNow
        switch event.kind {
        case .pointerMove:
            guard let local = Self.clampedPoint(u: event.u, v: event.v, size: bounds.size) else { return }
            lastPointerPoint = local
            guard !heldMouseButtons.isEmpty else { return }
            let location = CGPoint(x: local.x, y: CGDisplayBounds(CGMainDisplayID()).height - local.y)
            let type: NSEvent.EventType = heldMouseButtons.contains(1) ? .rightMouseDragged : .leftMouseDragged
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: Self.nsModifiers(event.modifierSet),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id),
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)?.cgEvent?.postToPid(window.pid)

        case .pointerDown:
            guard let local = Self.clampedPoint(u: event.u, v: event.v, size: bounds.size) else { return }
            let button = event.button ?? 0
            heldMouseButtons.insert(button)
            lastPointerPoint = local
            let location = CGPoint(x: local.x, y: CGDisplayBounds(CGMainDisplayID()).height - local.y)
            let type: NSEvent.EventType = button == 1 ? .rightMouseDown : .leftMouseDown
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: Self.nsModifiers(event.modifierSet),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id),
                context: nil, eventNumber: 0, clickCount: max(1, event.clickCount ?? 1), pressure: 1)?
                .cgEvent?.postToPid(window.pid)

        case .pointerUp:
            let button = event.button ?? 0
            heldMouseButtons.remove(button)
            guard let local = Self.clampedPoint(u: event.u, v: event.v, size: bounds.size) else { return }
            lastPointerPoint = local
            let location = CGPoint(x: local.x, y: CGDisplayBounds(CGMainDisplayID()).height - local.y)
            let type: NSEvent.EventType = button == 1 ? .rightMouseUp : .leftMouseUp
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: Self.nsModifiers(event.modifierSet),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id),
                context: nil, eventNumber: 0, clickCount: max(1, event.clickCount ?? 1), pressure: 0)?
                .cgEvent?.postToPid(window.pid)

        case .scroll:
            guard let dx = event.deltaX, let dy = event.deltaY, dx.isFinite, dy.isFinite else { return }
            let clampedDX = max(-2400, min(2400, dx))
            let clampedDY = max(-2400, min(2400, dy))
            let source = CGEventSource(stateID: .privateState)
            CGEvent(
                scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                wheel1: Int32(clampedDY.rounded()), wheel2: Int32(clampedDX.rounded()), wheel3: 0
            )?.postToPid(window.pid)

        case .keyDown:
            guard let keyCode = event.keyCode else { return }
            heldKeyCodes.insert(keyCode)
            let source = CGEventSource(stateID: .privateState)
            if let cg = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
                cg.flags = Self.cgModifiers(event.modifierSet)
                cg.postToPid(window.pid)
            }

        case .keyUp:
            guard let keyCode = event.keyCode else { return }
            heldKeyCodes.remove(keyCode)
            let source = CGEventSource(stateID: .privateState)
            if let cg = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                cg.flags = Self.cgModifiers(event.modifierSet)
                cg.postToPid(window.pid)
            }

        case .text:
            guard let text = event.text, !text.isEmpty, text.count <= 4096 else { return }
            let source = CGEventSource(stateID: .privateState)
            for character in text {
                let units = Array(character.utf16.prefix(20))
                for isDown in [true, false] {
                    if let cg = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown) {
                        cg.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                        cg.postToPid(window.pid)
                    }
                }
            }
        }
    }

    // MARK: - Actions - Mapping

    private static func viewPoint(fromTopLeft point: CGPoint, in view: NSView, size: CGSize) -> CGPoint {
        view.isFlipped ? point : CGPoint(x: point.x, y: max(0, size.height - point.y))
    }

    private static func nsModifiers(_ modifiers: TakeoverModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    private static func cgModifiers(_ modifiers: TakeoverModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    private static func pageModifiers(_ modifiers: TakeoverModifiers) -> KeyModifiers {
        var flags: KeyModifiers = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    private static func pageKey(for keyCode: UInt16) -> PageKey? {
        switch Int(keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: BrowserAgentKey.enter.pageKey
        case kVK_Tab: BrowserAgentKey.tab.pageKey
        case kVK_Escape: BrowserAgentKey.escape.pageKey
        case kVK_Delete: BrowserAgentKey.backspace.pageKey
        case kVK_ForwardDelete: BrowserAgentKey.delete.pageKey
        case kVK_UpArrow: BrowserAgentKey.arrowUp.pageKey
        case kVK_DownArrow: BrowserAgentKey.arrowDown.pageKey
        case kVK_LeftArrow: BrowserAgentKey.arrowLeft.pageKey
        case kVK_RightArrow: BrowserAgentKey.arrowRight.pageKey
        case kVK_Space: BrowserAgentKey.space.pageKey
        case kVK_Home: BrowserAgentKey.home.pageKey
        case kVK_End: BrowserAgentKey.end.pageKey
        case kVK_PageUp: BrowserAgentKey.pageUp.pageKey
        case kVK_PageDown: BrowserAgentKey.pageDown.pageKey
        default: nil
        }
    }
}
