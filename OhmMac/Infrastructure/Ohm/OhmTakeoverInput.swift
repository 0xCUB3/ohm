import AppKit
import Carbon.HIToolbox
import Foundation
import OhmAgentRuntime
import OhmDeviceLink
import OhmPageProbe

/// Human-only input boundary translating normalized remote events into native input.
/// Never touches clipboard or logs, and releases held inputs on teardown.
@MainActor
final class OhmTakeoverInput {
    // MARK: - Types

    enum Target {
        case browserPage(BrowserPage)
        case appWindow(OhmMacComputerWindow)
        case display(CGDirectDisplayID)
        case device(OhmTakeoverDevice)
    }

    /// Where a press on a simulator began. It counts as a tap, a hold or a swipe only once it ends.
    private struct DevicePress {
        let point: CGPoint
        let button: Int
        let since: ContinuousClock.Instant
    }

    /// What one update asked of a device, and how that went. It only ever answers for itself.
    @MainActor
    private final class DeviceBatch {
        var remaining = 0
        var rejection: TakeoverInputRejection?
        var isUnderWay: Bool { remaining > 0 && rejection == nil }
    }

    private struct QueuedDeviceAction {
        let action: OhmDeviceAction
        let batch: DeviceBatch
        /// Whether the viewer that asked still may.
        let authorized: @MainActor () async -> Bool
    }

    /// Where a native event ends up.
    enum Destination: Equatable {
        case pointer(CGPoint)
        case keyboard
    }

    /// What this Mac says and does for native input.
    @MainActor
    struct Desktop {
        var isTrusted: () -> Bool = { AXIsProcessTrusted() }
        var isSecureInputActive: () -> Bool = { IsSecureEventInputEnabled() }
        /// Posting to the session, not to a process, is what lets ⌘Tab, ⌘Space and the Dock see it.
        var post: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }
        var windowAt: (CGPoint) -> OhmMacComputerWindow? = { OhmMacComputerWindow.hit(at: $0) }
        var frontApp: () -> pid_t? = { OhmMacComputerSPI.frontApp?.processIdentifier }
        /// The window typing goes to as Accessibility has it, or nil when it doesn't say. Which one lies on top is no
        /// answer, since another window or another app's panel can have the keyboard.
        var keyWindow: () -> OhmMacComputerWindow? = {
            OhmDesktopShield.focusedApp().flatMap(OhmMacComputerWindow.focused)
        }
        /// Whether the first is a sheet or popover of the second's.
        var isAttached: (OhmMacComputerWindow, OhmMacComputerWindow) -> Bool = { $0.isAttached(to: $1) }
        var bringForward: (OhmMacComputerWindow) -> Void = { window in
            window.bringForward()
        }
    }

    // MARK: - Static Variables

    private static let mouseDown: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    private static let mouseUp: [CGEventType] = [.leftMouseUp, .rightMouseUp, .otherMouseUp]
    private static let mouseDrag: [CGEventType] = [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    private static let inputTimeout: Duration = .seconds(2)
    /// How long a window may take to come to the front.
    private static let activationTimeout: Duration = .milliseconds(600)
    /// How long someone at this Mac has it to themselves after a click or key of their own.
    private static let localActivityPause: Duration = .milliseconds(350)
    private static let modifierKeys: [(flag: CGEventFlags, keys: [CGKeyCode])] = [
        (.maskCommand, [CGKeyCode(kVK_Command), CGKeyCode(kVK_RightCommand)]),
        (.maskShift, [CGKeyCode(kVK_Shift), CGKeyCode(kVK_RightShift)]),
        (.maskAlternate, [CGKeyCode(kVK_Option), CGKeyCode(kVK_RightOption)]),
        (.maskControl, [CGKeyCode(kVK_Control), CGKeyCode(kVK_RightControl)]),
    ]
    private static let walkActiveElementJS = """
        let el = document.activeElement, x = 0, y = 0;
        while (el) {
          let inner = el.shadowRoot?.activeElement;
          if (!inner && (el.tagName === 'IFRAME' || el.tagName === 'FRAME')) {
            try { inner = el.contentDocument?.activeElement; } catch {}
            const frame = el.getBoundingClientRect();
            x += frame.x + el.clientLeft;
            y += frame.y + el.clientTop;
          }
          if (!inner) break;
          el = inner;
        }
        """
    private static let isVisibleInputJS = """
        function isVisible(node, docWin) {
          if (!node || node.disabled || node.readOnly) return false;
          const r = node.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return false;
          const s = (docWin || window).getComputedStyle(node);
          return s.visibility !== 'hidden' && s.display !== 'none';
        }
        """
    private static let isSearchLikeJS = """
        function isSearchLike(node) {
          const t = (node.type || '').toLowerCase();
          if (t === 'search' || (node.getAttribute('role') || '').toLowerCase() === 'searchbox') return true;
          const h = ((node.name || '') + ' ' + (node.id || '') + ' ' + (node.placeholder || '') + ' '
            + (node.getAttribute('aria-label') || '')).toLowerCase();
          return /\\bsearch\\b/.test(h);
        }
        """
    private static let setInputValueJS = """
        function setVal(input, text, docWin) {
          const proto = docWin?.HTMLInputElement?.prototype || HTMLInputElement.prototype;
          const desc = Object.getOwnPropertyDescriptor(proto, 'value');
          if (desc && desc.set) desc.set.call(input, text);
          else input.value = text;
          const Evt = docWin?.Event || Event;
          input.dispatchEvent(new Evt('input', { bubbles: true }));
          input.dispatchEvent(new Evt('change', { bubbles: true }));
        }
        """
    /// Where the focused text field is and what kind of field it is, through shadow roots and same-origin frames,
    /// or null for none. Never reads any field value.
    static let focusQueryScript = """
        \(walkActiveElementJS)
        if (!el) return null;
        const tag = (el.tagName || '').toUpperCase();
        const type = (el.type || 'text').toLowerCase();
        const types = !el.disabled && !el.readOnly && (tag === 'TEXTAREA' || tag === 'INPUT'
          && !['button','submit','reset','checkbox','radio','file','image','range','color','hidden']
            .includes(type));
        if (!types && !el.isContentEditable) return null;
        const box = el.getBoundingClientRect();
        const vw = Math.max(1, innerWidth);
        const vh = Math.max(1, innerHeight);
        const part = (at, size) => Math.min(1, Math.max(0, at / size));
        const left = part(x + box.x, vw);
        const top = part(y + box.y, vh);
        const right = part(x + box.x + Math.max(0, box.width), vw);
        const bottom = part(y + box.y + Math.max(0, box.height), vh);
        const u = part(x + box.x + Math.min(box.width / 2, 160), vw);
        const v = part(y + box.y + Math.min(box.height / 2, 60), vh);
        const tokens = (el.getAttribute('autocomplete') || '').toLowerCase().split(/\\s+/).filter(Boolean);
        const hint = ((el.name || '') + ' ' + (el.id || '') + ' ' + (el.placeholder || '') + ' '
          + (el.getAttribute('aria-label') || '')).toLowerCase();
        const maxLen = parseInt(el.getAttribute('maxlength') || '0', 10);
        const inputMode = (el.getAttribute('inputmode') || '').toLowerCase();
        let kind = 'other';
        if (tag === 'INPUT') {
          if (type === 'password') {
            if (tokens.includes('new-password')
              || (!tokens.includes('current-password') && /\\b(new|confirm|create|repeat|verify).{0,12}pass/i.test(hint))) {
              kind = 'newPassword';
            } else {
              kind = 'currentPassword';
            }
          } else if (tokens.includes('current-password')) {
            kind = 'currentPassword';
          } else if (tokens.includes('new-password')) {
            kind = 'newPassword';
          } else if (tokens.includes('one-time-code')
            || (maxLen === 1 && (inputMode === 'numeric' || type === 'number' || /\\d/.test(el.getAttribute('pattern') || '')))
            || /\\b(otp|totp|2fa|mfa|one[-_\\s]?time|passcode|verification[-_\\s]?code|auth[-_\\s]?code|security[-_\\s]?code|authenticator)\\b/i.test(hint)
            || (/\\bcode\\b/i.test(hint) && (inputMode === 'numeric' || type === 'tel' || type === 'number' || (maxLen >= 4 && maxLen <= 8)))) {
            kind = 'oneTimeCode';
          } else if (tokens.includes('username') || tokens.includes('email') || type === 'email'
            || ((type === 'text' || type === 'tel' || type === '')
              && /\\b(user(name)?|e[-_]?mail|login|account|handle|identifier)\\b/i.test(hint))) {
            kind = 'username';
          } else if ((type === 'text' || type === 'tel' || type === '') && el.form) {
            const pw = el.form.querySelector('input[type="password"]:not([disabled]):not([readonly])');
            if (pw && (el.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING)) {
              const fields = Array.from(el.form.querySelectorAll('input'))
                .filter(i => !i.disabled && !i.readOnly && ['text','email','tel',''].includes((i.type || 'text').toLowerCase()));
              if (fields[0] === el) kind = 'username';
            }
          }
        }
        const doc = el.ownerDocument || document;
        const win = doc.defaultView || window;
        const scope = el.form || null;
        \(isVisibleInputJS)
        \(isSearchLikeJS)
        const root = scope || doc;
        const allInputs = Array.from(root.querySelectorAll('input')).filter(n => isVisible(n, win));
        const pwInputs = allInputs.filter(i => (i.type || '').toLowerCase() === 'password');
        const userInputs = allInputs.filter(i => {
          const t = (i.type || 'text').toLowerCase();
          if (!['text','email','tel',''].includes(t) || isSearchLike(i)) return false;
          const ac = (i.getAttribute('autocomplete') || '').toLowerCase();
          return !ac.includes('one-time-code');
        });
        const hasPassword = kind === 'currentPassword' || kind === 'newPassword'
          || (scope ? pwInputs.length > 0 : pwInputs.length === 1);
        const hasUsername = kind === 'username'
          || (userInputs.some(i => {
            const ac = (i.getAttribute('autocomplete') || '').toLowerCase();
            const t = (i.type || '').toLowerCase();
            return ac.includes('username') || ac.includes('email') || t === 'email';
          }))
          || (kind === 'currentPassword' && (scope
            ? userInputs.some(i => i.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING)
            : userInputs.filter(i => i.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING).length === 1));
        return {
          u, v, x: left, y: top, w: Math.max(0, right - left), h: Math.max(0, bottom - top),
          kind, hasUsername, hasPassword
        };
        """

    /// Fills one role (username, password, or one-time code) inside the focused field's same-origin form.
    /// Cross-origin frames are never entered because `contentDocument` throws and leaves the iframe node.
    static let fillSecretRoleScript = """
        const role = String(secretRole ?? '');
        const value = String(secretValue ?? '');
        if (!role || !value) return false;
        \(walkActiveElementJS)
        if (!el || el.tagName !== 'INPUT' || el.disabled || el.readOnly) return false;
        const doc = el.ownerDocument || document;
        const win = doc.defaultView || window;
        \(isVisibleInputJS)
        \(isSearchLikeJS)
        \(setInputValueJS)
        const scope = el.form || null;
        if (role === 'code') {
          const maxLen = parseInt(el.getAttribute('maxlength') || '0', 10);
          if (maxLen === 1) {
            const container = scope || doc;
            const digits = Array.from(container.querySelectorAll('input')).filter(i =>
              isVisible(i, win) && parseInt(i.getAttribute('maxlength') || '0', 10) === 1);
            if (digits.length >= value.length) {
              for (let i = 0; i < value.length; i++) {
                digits[i].focus({ preventScroll: true });
                setVal(digits[i], value[i], win);
              }
              return true;
            }
          }
          if (!isVisible(el, win)) return false;
          setVal(el, value, win);
          return true;
        }
        const activeType = (el.type || 'text').toLowerCase();
        if (role === 'password') {
          if (activeType === 'password' && isVisible(el, win)) {
            setVal(el, value, win);
            return true;
          }
          const root = scope || doc;
          const passwords = Array.from(root.querySelectorAll('input[type="password"]')).filter(n => isVisible(n, win));
          const target = scope ? passwords[0] : (passwords.length === 1 ? passwords[0] : null);
          if (!target) return false;
          setVal(target, value, win);
          return true;
        }
        if (role === 'username') {
          const tokens = (el.getAttribute('autocomplete') || '').toLowerCase().split(/\\s+/);
          if (['text','email','tel',''].includes(activeType) && !tokens.includes('one-time-code') && isVisible(el, win)) {
            setVal(el, value, win);
            return true;
          }
          const root = scope || doc;
          const candidates = Array.from(root.querySelectorAll('input')).filter(i => {
            if (!isVisible(i, win)) return false;
            const t = (i.type || 'text').toLowerCase();
            if (!['text','email','tel',''].includes(t) || isSearchLike(i)) return false;
            const ac = (i.getAttribute('autocomplete') || '').toLowerCase();
            return !ac.includes('one-time-code');
          });
          let target = candidates.find(i => {
            const ac = (i.getAttribute('autocomplete') || '').toLowerCase();
            return ac.includes('username') || ac.includes('email') || (i.type || '').toLowerCase() === 'email';
          });
          if (!target && activeType === 'password') {
            const before = candidates.filter(i => i.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING);
            if (scope) target = before[before.length - 1] || null;
            else if (before.length === 1) target = before[0];
          }
          if (!target) return false;
          setVal(target, value, win);
          return true;
        }
        return false;
        """

    private static let submitCodeScript = """
        const code = String(codeValue ?? '').trim();
        if (!code) return false;
        \(isVisibleInputJS)
        \(setInputValueJS)
        const inputs = Array.from(document.querySelectorAll('input')).filter(el => isVisible(el, window));
        const otpSingle = inputs.find(el => (el.autocomplete || '').toLowerCase() === 'one-time-code')
          || inputs.find(el => /otp|totp|2fa|mfa|code|token|verify|passcode/i.test((el.name || '') + ' ' + (el.id || '') + ' ' + (el.placeholder || '') + ' ' + (el.getAttribute('aria-label') || '')));
        if (otpSingle) {
          const maxLen = parseInt(otpSingle.getAttribute('maxlength') || '0', 10);
          if (maxLen === 1) {
            const digits = inputs.filter(el => parseInt(el.getAttribute('maxlength') || '0', 10) === 1);
            if (digits.length >= code.length) {
              for (let i = 0; i < code.length; i++) {
                digits[i].focus();
                setVal(digits[i], code[i], window);
              }
              return true;
            }
          }
          otpSingle.focus();
          setVal(otpSingle, code, window);
          return true;
        }
        const active = document.activeElement;
        if (active && active.tagName === 'INPUT' && isVisible(active, window)) {
          setVal(active, code, window);
          return true;
        }
        const fallback = inputs.find(el => ['text', 'tel', 'number', 'password', ''].includes((el.type || '').toLowerCase()));
        if (fallback) {
          fallback.focus();
          setVal(fallback, code, window);
          return true;
        }
        return false;
        """

    // MARK: - Variables

    private let desktop: Desktop
    private var desktopKeys: Set<CGKeyCode> = []
    /// Modifiers pressed here for a key that came with them but without their own presses.
    private var chordKeys: Set<CGKeyCode> = []
    private var desktopButtons: Set<Int> = []
    private lazy var desktopSource = CGEventSource(stateID: .privateState)
    private let marker = Int64.random(in: 1...Int64.max)
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var lastHumanInput: ContinuousClock.Instant?
    private var released = false
    /// Why an event for a shared display may not go to its destination, or nil when it may. Without it none may.
    var desktopGate: ((Destination) -> TakeoverInputRejection?)?
    private var heldKeyCodes: Set<UInt16> = []
    private var heldMouseButtons: Set<Int> = []
    private(set) var lastPointerPoint: CGPoint = .zero
    private let actOnDevice: @MainActor (OhmTakeoverDevice, OhmDeviceAction) async -> Bool
    private var devicePress: DevicePress?
    /// Scrolling too short to swipe for yet.
    private var deviceScroll = CGSize.zero
    private var deviceActions: [QueuedDeviceAction] = []
    private var deviceBatch: DeviceBatch?
    private var deviceWorker: Task<Void, Never>?

    // MARK: - Initializers

    init(
        desktop: Desktop = Desktop(),
        actOnDevice: (@MainActor (OhmTakeoverDevice, OhmDeviceAction) async -> Bool)? = nil
    ) {
        self.desktop = desktop
        self.actOnDevice =
            actOnDevice ?? { device, action in
                let result = try? await OhmDeviceController.shared.act(
                    deviceID: device.id, action: action, owner: device.viewer)
                return result?.ok == true
            }
    }

    // MARK: - Actions - Input Dispatch

    /// Acts on `events` in order until one can't be, and answers why, letting go of all that was held. Nil means what
    /// they ask for was done. A pointer that can't go somewhere stays where it was, and a drag goes on beyond it, so
    /// only one that ends there is answered with why.
    @discardableResult
    func apply(
        _ events: [TakeoverInputEvent], to target: Target,
        authorized: @escaping @MainActor () async -> Bool = { true }
    ) async -> TakeoverInputRejection? {
        // What a press brings to the front may not take input, and only shows once it is there.
        if case .display = target, events.desktopBatchLength < events.count { return .invalidTarget }
        let batch = DeviceBatch()
        deviceBatch = batch
        var passedOver: TakeoverInputRejection?
        for event in events {
            let reason = await rejection(applying: event, to: target, authorized: authorized)
            if let reason, event.kind != .pointerMove || !Self.leavesPointer(reason) {
                releaseActiveInputs(on: target)
                return reason
            }
            passedOver = reason
        }
        if case .device = target {
            await wait(for: batch, atMost: Self.inputTimeout)
            if let rejection = batch.rejection { return rejection }
            // It goes on, but nobody can say yet that it was done.
            if batch.isUnderWay { return released ? .notControlling : .unfinished }
        }
        return released ? .notControlling : passedOver
    }

    /// Whether a pointer refused for `reason` only stays where it was. The others end what the viewer is doing.
    private static func leavesPointer(_ reason: TakeoverInputRejection) -> Bool {
        [.protectedTarget, .invalidTarget, .eventFailed].contains(reason)
    }

    private func rejection(
        applying event: TakeoverInputEvent, to target: Target, authorized: @escaping @MainActor () async -> Bool
    ) async -> TakeoverInputRejection? {
        guard !released, await authorized(), !released, !Task.isCancelled else { return .notControlling }
        guard event.button.map(Self.mouseDown.indices.contains) != false,
            event.clickCount.map((0...3).contains) != false
        else { return .invalidTarget }
        if event.secretOrigin != nil {
            // Only a page says which site its text goes to, so a saved secret never goes anywhere else.
            guard case .browserPage = target else { return .protectedTarget }
        }
        switch target {
        case .display(let id):
            guard CGDisplayIsActive(id) != 0 else { return .invalidTarget }
            return await postNative(event, in: CGDisplayBounds(id)) { [desktopGate] destination, _ in
                desktopGate.map { $0(destination) } ?? .protectedTarget
            }
        case .appWindow(let window):
            return await postNative(event, in: window.boundsNow) { [self] destination, mayActivate in
                await reach(window, for: destination, mayActivate: mayActivate) ? nil : .invalidTarget
            }
        case .browserPage(let page):
            if let origin = event.secretOrigin {
                guard event.kind == .text, let text = event.text, !text.isEmpty,
                    await takesSecret(for: origin, on: page), await authorized(), !released, !Task.isCancelled
                else { return .protectedTarget }
                keepFromAgents(text, typedInto: page)
                if let role = event.secretRole {
                    let filled =
                        (try? await page.credentialMainFrameEvaluator?(
                            Self.fillSecretRoleScript, ["secretRole": role.rawValue, "secretValue": text])) as? Bool
                    return filled == true ? nil : .invalidTarget
                }
            }
            page.notePersonInput()
            return await applyToBrowserPage(event, page: page)
        case .device(let device):
            guard let actions = actions(for: event, on: device) else { return .unsupported }
            if let batch = deviceBatch {
                batch.remaining += actions.count
                deviceActions += actions.map { QueuedDeviceAction(action: $0, batch: batch, authorized: authorized) }
            }
            actOnQueued(device)
            return nil
        }
    }

    func submitCode(
        _ code: String, into page: BrowserPage,
        authorized: @MainActor () async -> Bool = { true },
        canSubmitAfterEntry: (@MainActor () async -> Bool)? = nil
    ) async -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32, await authorized() else { return false }
        var entered = false
        if await isTextInputFocused(on: .browserPage(page)) {
            var typedAny = false
            var typedAll = true
            for character in trimmed {
                guard await authorized() else { return false }
                guard
                    await page.enginePage.deliver(.type(String(character)), timeout: Self.inputTimeout)?.delivered
                        == true
                else {
                    typedAll = false
                    break
                }
                typedAny = true
            }
            if typedAny && !typedAll { return false }
            entered = typedAll
        }
        if !entered {
            guard await authorized() else { return false }
            let evaluated = try? await page.credentialMainFrameEvaluator?(Self.submitCodeScript, ["codeValue": trimmed])
            entered = (evaluated as? Bool) == true
        }
        guard entered else { return false }
        if await authorized() {
            _ = await page.enginePage.deliver(.press(BrowserAgentKey.enter.pageKey), timeout: Self.inputTimeout)
            return true
        }
        // If the page auto-submitted and navigated after the last character while the session remains authorized,
        // skip pressing Return on the new page and still treat code entry as complete.
        if let canSubmitAfterEntry { return await canSubmitAfterEntry() }
        return false
    }

    /// Whether macOS's secure event input is currently blocking synthetic typing into a non-page target.
    func isSecureInputBlocked(on target: Target) -> Bool {
        switch target {
        case .display, .appWindow: desktop.isSecureInputActive()
        case .browserPage, .device: false
        }
    }

    func isTextInputFocused(on target: Target) async -> Bool { await focusedField(on: target) != nil }

    /// Where the focused text field is on the page and what kind it is, or nil when none has focus.
    func focusedField(on target: Target) async -> TakeoverFocusedField? {
        guard case .browserPage(let page) = target else { return nil }
        let scripts = OhmEnginePageScripts(page: page.enginePage, timeout: .milliseconds(400))
        guard let result = try? await scripts.runProbe(Self.focusQueryScript) as? [String: Any],
            let u = (result["u"] as? NSNumber)?.doubleValue,
            let v = (result["v"] as? NSNumber)?.doubleValue,
            let x = (result["x"] as? NSNumber)?.doubleValue,
            let y = (result["y"] as? NSNumber)?.doubleValue,
            let w = (result["w"] as? NSNumber)?.doubleValue,
            let h = (result["h"] as? NSNumber)?.doubleValue,
            [u, v, x, y, w, h].allSatisfy(\.isFinite),
            (0...1).contains(u), (0...1).contains(v),
            (0...1).contains(x), (0...1).contains(y), (0...1).contains(w), (0...1).contains(h)
        else { return nil }
        let kind = (result["kind"] as? String).flatMap(TakeoverFieldKind.init(rawValue:)) ?? .other
        let hasUsername = (result["hasUsername"] as? Bool) ?? (kind == .username)
        let hasPassword = (result["hasPassword"] as? Bool) ?? kind.isPassword
        return TakeoverFocusedField(
            point: TakeoverPoint(u: u, v: v),
            rect: TakeoverRect(u: x, v: y, width: w, height: h),
            kind: kind, hasUsername: hasUsername, hasPassword: hasPassword)
    }

    // MARK: - Actions - Saved Secrets

    // gdp: law Another site gets no secret: result implies sameOrigin
    // gdp: law A page that moved on gets no secret: result implies sameDocument
    // gdp: law Nothing is typed blindly: result implies fieldFocused
    // gdp: law The chosen site gets it: (sameOrigin && sameDocument && fieldFocused) implies result
    static func permitsSecret(sameOrigin: Bool, sameDocument: Bool, fieldFocused: Bool) -> Bool {
        return sameOrigin && sameDocument && fieldFocused
    }

    /// Whether the page is still at `origin`, where the person chose the secret, with a text field to take it.
    private func takesSecret(for origin: String, on page: BrowserPage) async -> Bool {
        let document = page.committedNavigationCount
        let focused = await isTextInputFocused(on: .browserPage(page))
        return Self.permitsSecret(
            sameOrigin: page.live.documentURL.flatMap(CredentialOrigin.init(url:))?.description == origin,
            sameDocument: page.committedNavigationCount == document, fieldFocused: focused)
    }

    /// Hides a saved secret from the agents that go on reading the page, as AutoFill on this Mac does.
    private func keepFromAgents(_ secret: String?, typedInto page: BrowserPage) {
        guard let secret, let tabID = page.navigationContext?.tabID, let vault = OhmAgentVaultController.active
        else { return }
        vault.markVaultFilled(forTab: tabID, documentToken: page.committedNavigationCount)
        vault.trackFilledSecret(secret, forTab: tabID)
    }

    /// Releases any currently pressed mouse buttons and keys without ending future input on this session.
    func releaseActiveInputs(on target: Target) {
        let buttons = heldMouseButtons
        let keys = heldKeyCodes
        heldMouseButtons.removeAll()
        heldKeyCodes.removeAll()

        switch target {
        case .display, .appWindow: releaseDesktopInputs()
        case .device:
            // A press reaches a simulator only as a whole gesture, so nothing is ever held down there.
            (devicePress, deviceScroll) = (nil, .zero)
            deviceActions.removeAll()
        case .browserPage(let page):
            let view = page.nativeView
            for button in buttons {
                _ = dispatchMouse(
                    button == 1 ? .rightMouseUp : .leftMouseUp,
                    point: lastPointerPoint, in: view, modifiers: [], clickCount: 1, pressure: 0)
            }
            for keyCode in keys { dispatchKey(.keyUp, keyCode: keyCode, characters: "", modifiers: [], in: view) }
        }
    }

    func releaseHeldInputs(on target: Target) {
        released = true
        stopWatchingLocalInput()
        releaseActiveInputs(on: target)
    }

    func stopWatchingLocalInput() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        lastHumanInput = nil
    }

    nonisolated static func clampedPoint(u: Double?, v: Double?, size: CGSize) -> CGPoint? {
        guard let u, let v, u.isFinite, v.isFinite, (0...1).contains(u), (0...1).contains(v),
            size.width > 0, size.height > 0
        else { return nil }
        return CGPoint(x: u * size.width, y: v * size.height)
    }

    // MARK: - Actions - Displays & Windows

    /// Observes only during control, so the click that allowed it doesn't count. An event posted through Quartz may
    /// also return via AppKit.
    func watchLocalInput() {
        guard localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.observed(event) }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.observed(event) }
        }
    }

    private func observed(_ event: NSEvent) {
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) != marker { noteLocalInput() }
    }

    /// Someone at this Mac used it, so it is theirs for a moment and nothing stays pressed under their hands.
    func noteLocalInput() {
        lastHumanInput = .now
        releaseDesktopInputs()
    }

    private func post(_ event: CGEvent?, flags: CGEventFlags) -> TakeoverInputRejection? {
        guard let event else { return .eventFailed }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        desktop.post(event)
        return nil
    }

    private func postMouse(
        _ type: CGEventType, button: Int, count: Int = 1, flags: CGEventFlags = []
    ) -> TakeoverInputRejection? {
        let buttons: [CGMouseButton] = [.left, .right, .center]
        let event = CGEvent(
            mouseEventSource: desktopSource, mouseType: type, mouseCursorPosition: lastPointerPoint,
            mouseButton: buttons[button])
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, min(3, count))))
        return post(event, flags: flags)
    }

    private func postKey(_ key: CGKeyCode, down: Bool, flags: CGEventFlags = []) -> TakeoverInputRejection? {
        post(CGEvent(keyboardEventSource: desktopSource, virtualKey: key, keyDown: down), flags: flags)
    }

    /// The app switcher and the like watch the modifier keys themselves, which not every viewer sends.
    private func pressKey(_ key: CGKeyCode, flags: CGEventFlags) -> TakeoverInputRejection? {
        if !Self.isModifier(key) {
            for (flag, keys) in Self.modifierKeys where flags.contains(flag) && desktopKeys.isDisjoint(with: keys) {
                guard let modifier = keys.first else { continue }
                if let reason = postKey(modifier, down: true, flags: flags) { return reason }
                desktopKeys.insert(modifier)
                chordKeys.insert(modifier)
            }
        }
        if let reason = postKey(key, down: true, flags: flags) { return reason }
        desktopKeys.insert(key)
        return nil
    }

    private func releaseKey(_ key: CGKeyCode, flags: CGEventFlags = []) {
        guard desktopKeys.remove(key) != nil else { return }
        _ = postKey(key, down: false, flags: flags)
        guard desktopKeys.allSatisfy(Self.isModifier) else { return }
        for modifier in chordKeys where desktopKeys.remove(modifier) != nil { _ = postKey(modifier, down: false) }
        chordKeys.removeAll()
    }

    private static func isModifier(_ key: CGKeyCode) -> Bool { modifierKeys.contains { $0.keys.contains(key) } }

    /// Lets go of what this stream pressed and nothing else, at the last place it was allowed to be.
    func releaseDesktopInputs() {
        for button in desktopButtons { _ = postMouse(Self.mouseUp[button], button: button) }
        desktopButtons.removeAll()
        for key in desktopKeys.filter({ !Self.isModifier($0) }) { releaseKey(key) }
        for key in desktopKeys { releaseKey(key) }
    }

    /// Whether what is posted for `destination` reaches `window`. When it may, it is brought to the front first, and
    /// only its being there counts, since another window of the same app may have stayed in its place.
    private func reach(_ window: OhmMacComputerWindow, for destination: Destination, mayActivate: Bool) async -> Bool {
        func isTarget(_ met: OhmMacComputerWindow) -> Bool {
            met.pid == window.pid && (met.id == window.id || desktop.isAttached(met, window))
        }
        func isReached() -> Bool {
            // Pointing at it needs no focus.
            if mayActivate, desktop.frontApp() != window.pid { return false }
            guard case .pointer(let point) = destination else { return desktop.keyWindow().map(isTarget) == true }
            guard let met = desktop.windowAt(point) else { return false }
            guard met.pid == window.pid, met.layer == CGWindowLevelForKey(.popUpMenuWindow) else {
                return isTarget(met)
            }
            // An open menu belongs to whichever window of its app has the keyboard.
            return !mayActivate || desktop.keyWindow().map(isTarget) == true
        }
        if isReached() { return true }
        guard mayActivate else { return false }
        desktop.bringForward(window)
        let deadline = ContinuousClock.now + Self.activationTimeout
        while !released, !Task.isCancelled, .now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
            if isReached() { return true }
        }
        return false
    }

    /// Posts one event at its place in `bounds`, once `gate` lets it go where it would end up. The gate also hears
    /// whether what it's for may be brought to the front, which moving the pointer never does.
    private func postNative(
        _ event: TakeoverInputEvent, in bounds: CGRect,
        gate: (Destination, Bool) async -> TakeoverInputRejection?
    ) async -> TakeoverInputRejection? {
        guard desktop.isTrusted() else { return .accessibilityMissing }
        let flags: CGEventFlags = Self.mapModifiers(
            event.modifierSet, .maskShift, .maskControl, .maskAlternate, .maskCommand)
        // A release only balances a press that was allowed, so neither focus nor local activity holds it back.
        if event.kind == .keyUp {
            if let key = event.keyCode { releaseKey(key, flags: flags) }
            return nil
        }
        let button = event.button ?? 0
        if event.kind == .pointerUp, !desktopButtons.contains(button) { return nil }
        if event.kind != .pointerUp, let lastHumanInput, .now - lastHumanInput < Self.localActivityPause {
            return .localActivity
        }
        switch event.kind {
        case .pointerMove:
            guard let point = event.displayPoint(in: bounds) else { return .invalidTarget }
            if let reason = await gate(.pointer(point), false) { return reason }
            lastPointerPoint = point
            let held = desktopButtons.min()
            return postMouse(held.map { Self.mouseDrag[$0] } ?? .mouseMoved, button: held ?? 0, flags: flags)
        case .pointerDown:
            guard let point = event.displayPoint(in: bounds) else { return .invalidTarget }
            if let reason = await gate(.pointer(point), true) { return reason }
            lastPointerPoint = point
            let count = event.clickCount ?? 1
            if let reason = postMouse(Self.mouseDown[button], button: button, count: count, flags: flags) {
                return reason
            }
            desktopButtons.insert(button)
        case .pointerUp:
            let point = event.displayPoint(in: bounds) ?? lastPointerPoint
            switch await gate(.pointer(point), false) {
            case nil: lastPointerPoint = point
            // A drag that left its window ends at the window's edge.
            case .invalidTarget: break
            case let reason?: return reason
            }
            desktopButtons.remove(button)
            return postMouse(Self.mouseUp[button], button: button, count: event.clickCount ?? 1, flags: flags)
        case .scroll:
            let from = lastPointerPoint
            guard let (dx, dy) = prepareScroll(event, at: event.displayPoint(in: bounds)),
                bounds.contains(lastPointerPoint)
            else { return .invalidTarget }
            if let reason = await gate(.pointer(lastPointerPoint), true) {
                lastPointerPoint = from
                return reason
            }
            let scroll = CGEvent(
                scrollWheelEvent2Source: desktopSource, units: .pixel, wheelCount: 2,
                wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
            scroll?.location = lastPointerPoint
            scroll?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            return post(scroll, flags: flags)
        case .keyDown:
            guard let key = event.keyCode, key < 128 else { return .invalidTarget }
            if let reason = await typingRejection(gate) { return reason }
            return pressKey(key, flags: flags)
        case .keyUp: break
        case .text:
            guard let text = event.text, !text.isEmpty, text.utf16.count <= 4096 else { return .invalidTarget }
            for (index, character) in text.enumerated() {
                // A long text takes long enough for something else to come to the front.
                if index.isMultiple(of: 16), let reason = await typingRejection(gate) { return reason }
                let units = Array(character.utf16.prefix(20))
                for down in [true, false] {
                    let key = CGEvent(keyboardEventSource: desktopSource, virtualKey: 0, keyDown: down)
                    key?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    if let reason = post(key, flags: []) { return reason }
                }
            }
        }
        return nil
    }

    private func typingRejection(
        _ gate: (Destination, Bool) async -> TakeoverInputRejection?
    ) async -> TakeoverInputRejection? {
        desktop.isSecureInputActive() ? .secureInput : await gate(.keyboard, true)
    }

    // MARK: - Actions - Browser Page

    /// A person's input goes in at once. An agent's has pauses between its keys and clicks, which theirs never needs.
    private func applyToBrowserPage(
        _ event: TakeoverInputEvent, page: BrowserPage
    ) async -> TakeoverInputRejection? {
        // Its view may still be in a window, where events would seem to arrive.
        guard !page.enginePage.closed else { return .eventFailed }
        let agents = page.webKitEnginePage?.binding?.enginePages.agents
        // A page that lost its window since the last event takes native input only once it is staged again.
        _ = agents?.liveInputWindow(for: page.enginePage.id)
        let view = page.nativeView
        let size =
            view.bounds.width > 0 && view.bounds.height > 0 ? view.bounds.size : CGSize(width: 1280, height: 800)
        let mods = Self.nsModifiers(event.modifierSet)
        func deliver(_ input: EnginePageInput) async -> TakeoverInputRejection? {
            await page.enginePage.deliver(input, timeout: Self.inputTimeout)?.delivered == true ? nil : .eventFailed
        }

        switch event.kind {
        case .pointerMove:
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size) else { return .invalidTarget }
            lastPointerPoint = WebKitPageAgents.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            if !heldMouseButtons.isEmpty,
                dispatchMouse(
                    heldMouseButtons.contains(1) ? .rightMouseDragged : .leftMouseDragged,
                    point: lastPointerPoint, in: view, modifiers: mods, clickCount: 1, pressure: 1)
            {
                return nil
            }
            return await deliver(.hover(at: PagePoint(x: topLeft.x, y: topLeft.y)))

        case .pointerDown:
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size) else { return .invalidTarget }
            let button = event.button ?? 0
            let isRight = button == 1
            let count = max(1, event.clickCount ?? 1)
            guard button != 2 else {
                return await deliver(
                    .click(
                        at: PagePoint(x: topLeft.x, y: topLeft.y), button: .middle, count: count,
                        modifiers: Self.pageModifiers(event.modifierSet)))
            }
            lastPointerPoint = WebKitPageAgents.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            view.window?.makeFirstResponder(view)
            if dispatchMouse(
                isRight ? .rightMouseDown : .leftMouseDown,
                point: lastPointerPoint, in: view, modifiers: mods, clickCount: count, pressure: 1)
            {
                heldMouseButtons.insert(button)
                return nil
            }
            // A page in no window takes the whole click at once, so nothing stays held.
            return await deliver(
                .click(
                    at: PagePoint(x: topLeft.x, y: topLeft.y), button: isRight ? .secondary : .primary,
                    count: count, modifiers: Self.pageModifiers(event.modifierSet)))

        case .pointerUp:
            let button = event.button ?? 0
            guard heldMouseButtons.contains(button) else { return nil }
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size) else { return .invalidTarget }
            heldMouseButtons.remove(button)
            lastPointerPoint = WebKitPageAgents.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            let isReleased = dispatchMouse(
                button == 1 ? .rightMouseUp : .leftMouseUp,
                point: lastPointerPoint, in: view, modifiers: mods, clickCount: max(1, event.clickCount ?? 1),
                pressure: 0)
            return isReleased ? nil : .eventFailed

        case .scroll:
            let point = Self.clampedPoint(u: event.u, v: event.v, size: size).map {
                WebKitPageAgents.viewPoint(fromTopLeft: $0, in: view, size: size)
            }
            guard let (dx, dy) = prepareScroll(event, at: point) else { return .invalidTarget }
            if let window = view.window,
                let scroll = WebKitPageAgents.scrollEvent(
                    wheelDeltaX: dx, wheelDeltaY: dy, at: view.convert(lastPointerPoint, to: nil), in: window)
            {
                view.scrollWheel(with: scroll)
                return nil
            }
            let y = view.isFlipped ? lastPointerPoint.y : size.height - lastPointerPoint.y
            return await deliver(.scroll(x: lastPointerPoint.x, y: y, deltaX: -dx, deltaY: -dy))

        case .keyDown:
            guard let keyCode = event.keyCode else { return .invalidTarget }
            let isRepeat = !heldKeyCodes.insert(keyCode).inserted
            if let pageKey = Self.pageKey(for: keyCode) {
                let pageMods = Self.pageModifiers(event.modifierSet)
                if agents?.sendLiveKey(
                    .keyDown, pageKey, modifiers: pageMods, isRepeat: isRepeat, to: page.enginePage.id) == true
                {
                    return nil
                }
                heldKeyCodes.remove(keyCode)
                return await deliver(.press(pageKey, modifiers: pageMods))
            }
            if dispatchKey(.keyDown, keyCode: keyCode, characters: event.text ?? "", modifiers: mods, in: view) {
                return nil
            }
            heldKeyCodes.remove(keyCode)
            // What a modifier does comes with the keys pressed while it is held.
            return Self.isModifier(keyCode) ? nil : .eventFailed

        case .keyUp:
            guard let keyCode = event.keyCode, heldKeyCodes.remove(keyCode) != nil else { return nil }
            if let pageKey = Self.pageKey(for: keyCode),
                agents?.sendLiveKey(
                    .keyUp, pageKey, modifiers: Self.pageModifiers(event.modifierSet), to: page.enginePage.id) == true
            {
                return nil
            }
            let isReleased = dispatchKey(.keyUp, keyCode: keyCode, characters: "", modifiers: mods, in: view)
            return isReleased ? nil : .eventFailed

        case .text:
            guard let text = event.text, !text.isEmpty, text.count <= 4096 else { return .invalidTarget }
            if agents?.typeLive(text, to: page.enginePage.id) == true { return nil }
            guard let inputClient = view as? NSTextInputClient, view.window != nil else {
                return await deliver(.type(text))
            }
            inputClient.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            return nil
        }
    }

    private func dispatchMouse(
        _ type: NSEvent.EventType, point: CGPoint, in view: NSView,
        modifiers: NSEvent.ModifierFlags, clickCount: Int, pressure: Float
    ) -> Bool {
        guard let window = view.window,
            let event = WebKitPageAgents.mouseEvent(
                type: type, location: view.convert(point, to: nil), in: window,
                modifierFlags: modifiers, clickCount: clickCount, pressure: pressure)
        else { return false }
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .rightMouseDown: view.rightMouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .rightMouseDragged: view.rightMouseDragged(with: event)
        case .rightMouseUp: view.rightMouseUp(with: event)
        default: view.mouseUp(with: event)
        }
        return true
    }

    @discardableResult
    private func dispatchKey(
        _ type: NSEvent.EventType, keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags,
        in view: NSView
    ) -> Bool {
        guard let window = view.window,
            let event = WebKitPageAgents.keyEvent(
                type: type, in: window, keyCode: keyCode, characters: characters, modifierFlags: modifiers)
        else { return false }
        if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
        return true
    }

    // MARK: - Actions - Simulator

    /// Works through what is queued in order, and asks again before each action whether the viewer still may. Typing a
    /// long text takes longer than the viewer waits for an answer, so it goes on after one.
    private func actOnQueued(_ device: OhmTakeoverDevice) {
        guard deviceWorker == nil, !deviceActions.isEmpty else { return }
        deviceWorker = Task { [weak self] in
            while let self, !released, let next = deviceActions.first {
                guard await next.authorized(), !released else {
                    next.batch.rejection = .notControlling
                    deviceActions.removeAll { $0.batch === next.batch }
                    continue
                }
                // Letting go of everything empties the queue, and meanwhile another may have come.
                guard deviceActions.first?.batch === next.batch else { continue }
                deviceActions.removeFirst()
                if await !actOnDevice(device, next.action) { next.batch.rejection = .eventFailed }
                next.batch.remaining -= 1
            }
            self?.deviceWorker = nil
        }
    }

    /// Holds the viewer's next batch back while the device does this one, so scrolling adds up there meanwhile.
    private func wait(for batch: DeviceBatch, atMost limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while batch.isUnderWay, !released, .now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Returns once no action is under way, so the viewer's lease can go without one taking it again.
    func finishDeviceActions() async { await deviceWorker?.value }

    /// What `event` comes to on a device, which is nothing yet while a gesture or a scroll goes on, or nil when a device
    /// has nothing like it.
    private func actions(for event: TakeoverInputEvent, on device: OhmTakeoverDevice) -> [OhmDeviceAction]? {
        let unit = CGSize(width: 1, height: 1)
        switch event.kind {
        case .pointerMove, .keyUp: return []
        case .pointerDown:
            guard let point = Self.clampedPoint(u: event.u, v: event.v, size: unit) else { return nil }
            devicePress = DevicePress(point: point, button: event.button ?? 0, since: .now)
            return []
        case .pointerUp:
            guard let press = devicePress, press.button == event.button ?? 0 else { return [] }
            devicePress = nil
            let end = Self.clampedPoint(u: event.u, v: event.v, size: unit) ?? press.point
            return [
                Self.gesture(from: press.point, to: end, held: .now - press.since, button: press.button, on: device)
            ]
        case .scroll:
            guard let anchor = Self.clampedPoint(u: event.u, v: event.v, size: unit),
                let (dx, dy) = prepareScroll(event, at: anchor)
            else { return nil }
            deviceScroll.width += dx
            deviceScroll.height += dy
            let distance = hypot(deviceScroll.width, deviceScroll.height)
            guard distance >= Self.shortestDeviceSwipe else { return [] }
            defer { deviceScroll = .zero }
            return [
                .swipe(
                    durationMs: max(140, min(350, Int(distance * 0.9))), xNorm: anchor.x, yNorm: anchor.y,
                    endXNorm: min(1, max(0, anchor.x + deviceScroll.width / device.size.width)),
                    endYNorm: min(1, max(0, anchor.y + deviceScroll.height / device.size.height)))
            ]
        case .keyDown:
            guard let keyCode = event.keyCode else { return nil }
            // A modifier comes with the keys it is held for.
            if Self.isModifier(keyCode) { return [] }
            if event.modifierSet.contains(.command) {
                return Self.deviceShortcuts[Int(keyCode)].map { [.button($0)] }
            }
            if keyCode == kVK_Home { return [.button(.home)] }
            if let key = Self.deviceKeys[Int(keyCode)] { return [.key(code: key)] }
            // AppKit gives the function keys characters of their own, from U+F700 on, that nobody can type.
            guard !event.modifierSet.contains(.control), let text = event.text,
                text.unicodeScalars.allSatisfy({ $0.value >= 32 && !(0xF700...0xF8FF).contains($0.value) })
            else { return nil }
            return Self.typing(text)
        case .text:
            guard let text = event.text, text.count <= 4096 else { return nil }
            return Self.typing(text)
        }
    }

    static func gesture(
        from start: CGPoint, to end: CGPoint, held: Duration, button: Int, on device: OhmTakeoverDevice
    ) -> OhmDeviceAction {
        let ms = Int(min(3_000, held / .milliseconds(1)))
        let distance = hypot((end.x - start.x) * device.size.width, (end.y - start.y) * device.size.height)
        guard distance < shortestDeviceSwipe else {
            return .swipe(
                durationMs: max(80, min(1_500, ms)), xNorm: start.x, yNorm: start.y, endXNorm: end.x, endYNorm: end.y)
        }
        // A device has no second button, and what one opens elsewhere, a hold opens there.
        guard ms >= longestDeviceTap || button != 0 else { return .tap(xNorm: start.x, yNorm: start.y) }
        return .longPress(durationMs: max(600, ms), xNorm: start.x, yNorm: start.y)
    }

    /// Short enough parts that losing permission stops a long text midway. A line break is a key, which every device
    /// has, while an emulator refuses one in its text.
    private static func typing(_ text: String) -> [OhmDeviceAction] {
        var actions: [OhmDeviceAction] = []
        for (index, line) in text.split(separator: /\r\n|\r|\n/, omittingEmptySubsequences: false).enumerated() {
            if index > 0 { actions.append(.key(code: "return")) }
            var rest = line[...]
            while !rest.isEmpty {
                actions.append(.type(text: String(rest.prefix(40))))
                rest = rest.dropFirst(40)
            }
        }
        return actions
    }

    /// In points of the device.
    private static let shortestDeviceSwipe: CGFloat = 8
    private static let longestDeviceTap = 450
    private static let deviceKeys: [Int: String] = [
        kVK_Return: "return", kVK_ANSI_KeypadEnter: "enter", kVK_Tab: "tab", kVK_Space: "space",
        kVK_Delete: "delete", kVK_ForwardDelete: "forwarddelete", kVK_Escape: "escape",
        kVK_LeftArrow: "left", kVK_RightArrow: "right", kVK_DownArrow: "down", kVK_UpArrow: "up",
    ]
    /// ⌘H and ⌘⌫, as in Simulator and the Android Emulator.
    private static let deviceShortcuts: [Int: OhmDeviceButton] = [kVK_ANSI_H: .home, kVK_Delete: .back]

    // MARK: - Actions - Mapping

    /// Whether `event` can give another field the focus. Typing in one never does.
    static func canMoveFocus(_ event: TakeoverInputEvent) -> Bool {
        switch event.kind {
        case .pointerDown, .pointerUp: true
        case .keyDown: event.modifiers != 0 || event.keyCode.map { focusKeys.contains(Int($0)) } == true
        case .pointerMove, .scroll, .keyUp, .text: false
        }
    }

    private static let focusKeys: Set<Int> = [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape, kVK_Space]

    private func prepareScroll(_ event: TakeoverInputEvent, at point: CGPoint?) -> (Double, Double)? {
        let dx = event.deltaX ?? 0
        let dy = event.deltaY ?? 0
        guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return nil }
        if event.u != nil || event.v != nil {
            guard let point else { return nil }
            lastPointerPoint = point
        }
        return (max(-2400, min(2400, dx)), max(-2400, min(2400, dy)))
    }

    private static func mapModifiers<T: OptionSet>(
        _ m: TakeoverModifiers, _ shift: T, _ control: T, _ option: T, _ command: T
    ) -> T {
        let pairs: [(TakeoverModifiers, T)] = [
            (.shift, shift), (.control, control), (.option, option), (.command, command),
        ]
        return pairs.reduce(into: T()) { if m.contains($1.0) { $0.formUnion($1.1) } }
    }

    private static func nsModifiers(_ m: TakeoverModifiers) -> NSEvent.ModifierFlags {
        mapModifiers(m, .shift, .control, .option, .command)
    }

    private static func pageModifiers(_ m: TakeoverModifiers) -> KeyModifiers {
        mapModifiers(m, .shift, .control, .option, .command)
    }

    private static let pageKeys: [Int: BrowserAgentKey] = [
        kVK_Return: .enter, kVK_ANSI_KeypadEnter: .enter, kVK_Tab: .tab, kVK_Escape: .escape,
        kVK_Delete: .backspace, kVK_ForwardDelete: .delete, kVK_UpArrow: .arrowUp, kVK_DownArrow: .arrowDown,
        kVK_LeftArrow: .arrowLeft, kVK_RightArrow: .arrowRight, kVK_Space: .space, kVK_Home: .home, kVK_End: .end,
        kVK_PageUp: .pageUp, kVK_PageDown: .pageDown,
    ]

    private static func pageKey(for keyCode: UInt16) -> PageKey? { pageKeys[Int(keyCode)]?.pageKey }
}
