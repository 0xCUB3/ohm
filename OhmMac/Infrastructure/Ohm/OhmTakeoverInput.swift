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

    @MainActor
    struct Desktop {
        var frontmostApplication: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
        var isTrusted: () -> Bool = { AXIsProcessTrusted() }
        var windowQuiet: () -> Bool = {
            [CGEventType.leftMouseDown, .rightMouseDown, .keyDown].allSatisfy {
                CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) > 0.35
            }
        }
        var post: (CGEvent, pid_t?) -> Void = { event, pid in
            if let pid { event.postToPid(pid) } else { event.post(tap: .cgSessionEventTap) }
        }
        var isSecureInputActive: () -> Bool = { IsSecureEventInputEnabled() }
    }

    // MARK: - Static Variables

    private static let mouseDown: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    private static let mouseUp: [CGEventType] = [.leftMouseUp, .rightMouseUp, .otherMouseUp]
    private static let mouseDrag: [CGEventType] = [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    private static let inputTimeout: Duration = .seconds(2)
    /// Where the focused text field is and what kind of field it is, through shadow roots and same-origin frames,
    /// or null for none. Never reads any field value.
    static let focusQueryScript = """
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
        function isVisibleInput(node) {
          if (!node || node.disabled || node.readOnly) return false;
          const r = node.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return false;
          const s = win.getComputedStyle(node);
          return s.visibility !== 'hidden' && s.display !== 'none';
        }
        function isSearchLike(node) {
          const t = (node.type || '').toLowerCase();
          if (t === 'search' || (node.getAttribute('role') || '').toLowerCase() === 'searchbox') return true;
          const h = ((node.name || '') + ' ' + (node.id || '') + ' ' + (node.placeholder || '') + ' '
            + (node.getAttribute('aria-label') || '')).toLowerCase();
          return /\\bsearch\\b/.test(h);
        }
        const root = scope || doc;
        const allInputs = Array.from(root.querySelectorAll('input')).filter(isVisibleInput);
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
        let el = document.activeElement;
        while (el) {
          let inner = el.shadowRoot?.activeElement;
          if (!inner && (el.tagName === 'IFRAME' || el.tagName === 'FRAME')) {
            try { inner = el.contentDocument?.activeElement; } catch {}
          }
          if (!inner) break;
          el = inner;
        }
        if (!el || el.tagName !== 'INPUT' || el.disabled || el.readOnly) return false;
        const doc = el.ownerDocument || document;
        const win = doc.defaultView || window;
        function isVisible(node) {
          if (!node || node.disabled || node.readOnly) return false;
          const r = node.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return false;
          const s = win.getComputedStyle(node);
          return s.visibility !== 'hidden' && s.display !== 'none';
        }
        function setVal(input, text) {
          const proto = win.HTMLInputElement?.prototype || HTMLInputElement.prototype;
          const desc = Object.getOwnPropertyDescriptor(proto, 'value');
          if (desc && desc.set) desc.set.call(input, text);
          else input.value = text;
          input.dispatchEvent(new win.Event('input', { bubbles: true }));
          input.dispatchEvent(new win.Event('change', { bubbles: true }));
        }
        const scope = el.form || null;
        if (role === 'code') {
          const maxLen = parseInt(el.getAttribute('maxlength') || '0', 10);
          if (maxLen === 1) {
            const container = scope || doc;
            const digits = Array.from(container.querySelectorAll('input')).filter(i =>
              isVisible(i) && parseInt(i.getAttribute('maxlength') || '0', 10) === 1);
            if (digits.length >= value.length) {
              for (let i = 0; i < value.length; i++) {
                digits[i].focus({ preventScroll: true });
                setVal(digits[i], value[i]);
              }
              return true;
            }
          }
          if (!isVisible(el)) return false;
          setVal(el, value);
          return true;
        }
        const activeType = (el.type || 'text').toLowerCase();
        if (role === 'password') {
          if (activeType === 'password' && isVisible(el)) {
            setVal(el, value);
            return true;
          }
          const root = scope || doc;
          const passwords = Array.from(root.querySelectorAll('input[type="password"]')).filter(isVisible);
          const target = scope ? passwords[0] : (passwords.length === 1 ? passwords[0] : null);
          if (!target) return false;
          setVal(target, value);
          return true;
        }
        if (role === 'username') {
          const tokens = (el.getAttribute('autocomplete') || '').toLowerCase().split(/\\s+/);
          if (['text','email','tel',''].includes(activeType) && !tokens.includes('one-time-code') && isVisible(el)) {
            setVal(el, value);
            return true;
          }
          const root = scope || doc;
          const candidates = Array.from(root.querySelectorAll('input')).filter(i => {
            if (!isVisible(i)) return false;
            const t = (i.type || 'text').toLowerCase();
            if (!['text','email','tel',''].includes(t)) return false;
            if (t === 'search' || (i.getAttribute('role') || '').toLowerCase() === 'searchbox') return false;
            const h = ((i.name || '') + ' ' + (i.id || '') + ' ' + (i.placeholder || '') + ' '
              + (i.getAttribute('aria-label') || '')).toLowerCase();
            if (/\\bsearch\\b/.test(h)) return false;
            const ac = (i.getAttribute('autocomplete') || '').toLowerCase();
            if (ac.includes('one-time-code')) return false;
            return true;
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
          setVal(target, value);
          return true;
        }
        return false;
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

    private let desktop: Desktop
    private var desktopKeyRecipients: [CGKeyCode: NSRunningApplication] = [:]
    private var desktopButtons: Set<Int> = []
    private lazy var desktopSource = CGEventSource(stateID: .privateState)
    private let marker = Int64.random(in: 1...Int64.max)
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var lastHumanInput: ContinuousClock.Instant?
    private var released = false
    var permitsDesktopEvent: ((TakeoverInputEvent, NSRunningApplication?) -> Bool)?
    private var heldKeyCodes: Set<UInt16> = []
    private var heldMouseButtons: Set<Int> = []
    private(set) var lastPointerPoint: CGPoint = .zero
    private let actOnDevice: @MainActor (OhmTakeoverDevice, OhmDeviceAction) async -> Void
    private var devicePress: DevicePress?
    /// Scrolling too short to swipe for yet.
    private var deviceScroll = CGSize.zero
    private var deviceActions: [OhmDeviceAction] = []
    private var deviceWorker: Task<Void, Never>?

    // MARK: - Initializers

    init(
        desktop: Desktop = Desktop(),
        actOnDevice: (@MainActor (OhmTakeoverDevice, OhmDeviceAction) async -> Void)? = nil
    ) {
        self.desktop = desktop
        self.actOnDevice =
            actOnDevice ?? { device, action in
                _ = try? await OhmDeviceController.shared.act(
                    deviceID: device.id, action: action, owner: device.viewer)
            }
    }

    // MARK: - Actions - Input Dispatch

    @discardableResult
    func apply(
        _ events: [TakeoverInputEvent], to target: Target,
        authorized: @escaping @MainActor () async -> Bool = { true }
    ) async -> Bool {
        // Reject a batch with a focus-changing prefix before posting even its first press.
        if case .display = target, events.dropLast().contains(where: \.endsDesktopBatch) { return false }
        for event in events {
            guard !released, await authorized(), !released, !Task.isCancelled else { return false }
            if let button = event.button, !Self.mouseDown.indices.contains(button) { continue }
            if let count = event.clickCount, !(0...3).contains(count) { continue }
            switch target {
            case .display(let id):
                guard event.secretOrigin == nil else { return false }
                let destination = desktop.frontmostApplication()
                guard permitsDesktopEvent?(event, destination) == true else { return false }
                applyToDisplay(event, display: id, destination: destination)
            case .browserPage(let page):
                if let origin = event.secretOrigin {
                    guard event.kind == .text, let text = event.text, !text.isEmpty,
                        await takesSecret(for: origin, on: page), await authorized(), !released, !Task.isCancelled
                    else { return false }
                    keepFromAgents(text, typedInto: page)
                    if let role = event.secretRole {
                        let filled =
                            (try? await page.credentialMainFrameEvaluator?(
                                Self.fillSecretRoleScript, ["secretRole": role.rawValue, "secretValue": text]))
                            as? Bool
                        guard filled == true else { return false }
                        continue
                    }
                }
                page.notePersonInput()
                await applyToBrowserPage(event, page: page)
            case .appWindow(let window):
                guard event.secretOrigin == nil else { return false }
                applyToAppWindow(event, window: window)
            case .device(let device):
                // No device says which app its text goes to, so a saved secret never goes there.
                guard event.secretOrigin == nil else { return false }
                deviceActions += actions(for: event, on: device)
                actOnQueued(device, authorized: authorized)
            }
        }
        if case .device = target { await waitForDevice(atMost: Self.inputTimeout) }
        return !released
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
        if case .display = target { return releaseDesktopInputs() }
        let buttons = heldMouseButtons
        let keys = heldKeyCodes
        heldMouseButtons.removeAll()
        heldKeyCodes.removeAll()

        switch target {
        case .display: break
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
        case .appWindow(let window):
            for keyCode in keys { postAppKey(keyCode, down: false, window: window) }
            for button in buttons {
                postAppMouse(button == 1 ? .rightMouseUp : .leftMouseUp, at: lastPointerPoint, window: window)
            }
        }
    }

    func releaseHeldInputs(on target: Target) {
        released = true
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        releaseActiveInputs(on: target)
    }

    nonisolated static func clampedPoint(u: Double?, v: Double?, size: CGSize) -> CGPoint? {
        guard let u, let v, u.isFinite, v.isFinite, (0...1).contains(u), (0...1).contains(v),
            size.width > 0, size.height > 0
        else { return nil }
        return CGPoint(x: u * size.width, y: v * size.height)
    }

    // MARK: - Actions - Desktop

    /// Observe only during control. An event posted through Quartz may also return via AppKit.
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
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != marker else { return }
        lastHumanInput = .now
        releaseDesktopInputs()
    }

    private func post(_ event: CGEvent, flags: CGEventFlags, to pid: pid_t? = nil) {
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        desktop.post(event, pid)
    }

    // gdp: law Presses require focus: (result && down) implies frontmost
    // gdp: law Live recipients can always receive releases: (!down && !terminated) implies result
    // gdp: law Never target a terminated recipient: result implies !terminated
    private static func canPostKey(down: Bool, frontmost: Bool, terminated: Bool) -> Bool {
        return !terminated && (!down || frontmost)
    }

    @discardableResult
    private func postDesktopKey(
        _ event: CGEvent?, down: Bool, to recipient: NSRunningApplication, flags: CGEventFlags = []
    ) -> Bool {
        guard let event,
            Self.canPostKey(
                down: down, frontmost: desktop.frontmostApplication() == recipient, terminated: recipient.isTerminated)
        else { return false }
        post(event, flags: flags, to: recipient.processIdentifier)
        return true
    }

    @discardableResult
    private func desktopMouse(
        _ type: CGEventType, button: Int, count: Int = 1, flags: CGEventFlags = []
    ) -> Bool {
        let buttons: [CGMouseButton] = [.left, .right, .center]
        guard buttons.indices.contains(button),
            let event = CGEvent(
                mouseEventSource: desktopSource, mouseType: type, mouseCursorPosition: lastPointerPoint,
                mouseButton: buttons[button])
        else { return false }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, min(3, count))))
        post(event, flags: flags)
        return true
    }

    private func releaseDesktopKey(_ key: CGKeyCode, flags: CGEventFlags = []) {
        guard let recipient = desktopKeyRecipients.removeValue(forKey: key) else { return }
        postDesktopKey(
            CGEvent(keyboardEventSource: desktopSource, virtualKey: key, keyDown: false),
            down: false, to: recipient, flags: flags)
    }

    /// Revocation blocks new input. Balance only presses already posted by this stream, using
    /// the last accepted point and the original running applications even if focus moved.
    func releaseDesktopInputs() {
        for button in desktopButtons {
            desktopMouse(Self.mouseUp[button], button: button)
        }
        desktopButtons.removeAll()
        for key in desktopKeyRecipients.keys { releaseDesktopKey(key) }
    }

    private func applyToDisplay(
        _ event: TakeoverInputEvent, display: CGDirectDisplayID, destination: NSRunningApplication?
    ) {
        guard CGDisplayIsActive(display) != 0, desktop.isTrusted() else { return }
        if let lastHumanInput, ContinuousClock.now - lastHumanInput < .milliseconds(350) { return }
        let flags: CGEventFlags = Self.mapModifiers(
            event.modifierSet, .maskShift, .maskControl, .maskAlternate, .maskCommand)
        let bounds = CGDisplayBounds(display)
        switch event.kind {
        case .pointerMove, .pointerDown, .pointerUp:
            let button = event.button ?? 0
            guard Self.mouseDown.indices.contains(button), let point = event.displayPoint(in: bounds) else { return }
            lastPointerPoint = point
            if event.kind == .pointerMove {
                let held = desktopButtons.min()
                desktopMouse(held.map { Self.mouseDrag[$0] } ?? .mouseMoved, button: held ?? 0, flags: flags)
            } else if event.kind == .pointerDown {
                if desktopMouse(Self.mouseDown[button], button: button, count: event.clickCount ?? 1, flags: flags) {
                    desktopButtons.insert(button)
                }
            } else if desktopButtons.remove(button) != nil {
                desktopMouse(Self.mouseUp[button], button: button, count: event.clickCount ?? 1, flags: flags)
            }
        case .scroll:
            guard let (dx, dy) = prepareScroll(event, at: event.displayPoint(in: bounds)) else { return }
            guard bounds.contains(lastPointerPoint) else { return }
            let scroll = CGEvent(
                scrollWheelEvent2Source: desktopSource, units: .pixel, wheelCount: 2,
                wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
            scroll?.location = lastPointerPoint
            scroll?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            if let scroll { post(scroll, flags: flags) }
        case .keyDown:
            guard let destination, let key = event.keyCode, key < 128 else { return }
            if let original = desktopKeyRecipients[key], original != destination { return }
            if postDesktopKey(
                CGEvent(keyboardEventSource: desktopSource, virtualKey: key, keyDown: true),
                down: true, to: destination, flags: flags)
            {
                desktopKeyRecipients[key] = destination
            }
        case .keyUp:
            guard let key = event.keyCode else { return }
            releaseDesktopKey(key, flags: flags)
        case .text:
            guard let destination, let text = event.text, text.utf16.count <= 4096 else { return }
            for scalar in text.unicodeScalars {
                let units = Array(scalar.utf16)
                for down in [true, false] {
                    let key = CGEvent(keyboardEventSource: desktopSource, virtualKey: 0, keyDown: down)
                    key?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    guard postDesktopKey(key, down: down, to: destination) else { return }
                }
            }
        }
    }

    // MARK: - Actions - Browser Page

    /// A person's input goes in at once. An agent's has pauses between its keys and clicks, which theirs never needs.
    private func applyToBrowserPage(_ event: TakeoverInputEvent, page: BrowserPage) async {
        let agents = page.webKitEnginePage?.binding?.enginePages.agents
        // A page that lost its window since the last event takes native input only once it is staged again.
        _ = agents?.liveInputWindow(for: page.enginePage.id)
        let view = page.nativeView
        let size =
            view.bounds.width > 0 && view.bounds.height > 0 ? view.bounds.size : CGSize(width: 1280, height: 800)
        let mods = Self.nsModifiers(event.modifierSet)

        switch event.kind {
        case .pointerMove:
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size) else { return }
            lastPointerPoint = WebKitPageAgents.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            if heldMouseButtons.isEmpty
                || !dispatchMouse(
                    heldMouseButtons.contains(1) ? .rightMouseDragged : .leftMouseDragged,
                    point: lastPointerPoint, in: view, modifiers: mods, clickCount: 1, pressure: 1)
            {
                _ = await page.enginePage.deliver(
                    .hover(at: PagePoint(x: topLeft.x, y: topLeft.y)), timeout: Self.inputTimeout)
            }

        case .pointerDown:
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size) else { return }
            let button = event.button ?? 0
            let isRight = button == 1
            let count = max(1, event.clickCount ?? 1)
            heldMouseButtons.insert(button)
            lastPointerPoint = WebKitPageAgents.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            view.window?.makeFirstResponder(view)
            if !dispatchMouse(
                isRight ? .rightMouseDown : .leftMouseDown,
                point: lastPointerPoint, in: view, modifiers: mods, clickCount: count, pressure: 1)
            {
                _ = await page.enginePage.deliver(
                    .click(
                        at: PagePoint(x: topLeft.x, y: topLeft.y), button: isRight ? .secondary : .primary,
                        count: count, modifiers: Self.pageModifiers(event.modifierSet)),
                    timeout: Self.inputTimeout)
            }

        case .pointerUp:
            let button = event.button ?? 0
            guard let topLeft = Self.clampedPoint(u: event.u, v: event.v, size: size),
                heldMouseButtons.remove(button) != nil
            else { return }
            lastPointerPoint = WebKitPageAgents.viewPoint(fromTopLeft: topLeft, in: view, size: size)
            _ = dispatchMouse(
                button == 1 ? .rightMouseUp : .leftMouseUp,
                point: lastPointerPoint, in: view, modifiers: mods, clickCount: max(1, event.clickCount ?? 1),
                pressure: 0)

        case .scroll:
            let point = Self.clampedPoint(u: event.u, v: event.v, size: size).map {
                WebKitPageAgents.viewPoint(fromTopLeft: $0, in: view, size: size)
            }
            guard let (dx, dy) = prepareScroll(event, at: point) else { return }
            if let window = view.window,
                let scroll = WebKitPageAgents.scrollEvent(
                    wheelDeltaX: dx, wheelDeltaY: dy, at: view.convert(lastPointerPoint, to: nil), in: window)
            {
                view.scrollWheel(with: scroll)
            } else {
                let y = view.isFlipped ? lastPointerPoint.y : size.height - lastPointerPoint.y
                _ = await page.enginePage.deliver(
                    .scroll(x: lastPointerPoint.x, y: y, deltaX: -dx, deltaY: -dy), timeout: Self.inputTimeout)
            }

        case .keyDown:
            guard let keyCode = event.keyCode else { return }
            let isRepeat = !heldKeyCodes.insert(keyCode).inserted
            if let pageKey = Self.pageKey(for: keyCode) {
                let pageMods = Self.pageModifiers(event.modifierSet)
                if agents?.sendLiveKey(
                    .keyDown, pageKey, modifiers: pageMods, isRepeat: isRepeat, to: page.enginePage.id) != true
                {
                    _ = await page.enginePage.deliver(
                        .press(pageKey, modifiers: pageMods), timeout: Self.inputTimeout)
                }
            } else {
                dispatchKey(.keyDown, keyCode: keyCode, characters: event.text ?? "", modifiers: mods, in: view)
            }

        case .keyUp:
            guard let keyCode = event.keyCode, heldKeyCodes.remove(keyCode) != nil else { return }
            if let pageKey = Self.pageKey(for: keyCode),
                agents?.sendLiveKey(
                    .keyUp, pageKey, modifiers: Self.pageModifiers(event.modifierSet), to: page.enginePage.id) == true
            {
                return
            }
            dispatchKey(.keyUp, keyCode: keyCode, characters: "", modifiers: mods, in: view)

        case .text:
            guard let text = event.text, !text.isEmpty, text.count <= 4096 else { return }
            if agents?.typeLive(text, to: page.enginePage.id) == true { return }
            if let inputClient = view as? NSTextInputClient, view.window != nil {
                inputClient.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            } else {
                _ = await page.enginePage.deliver(.type(text), timeout: Self.inputTimeout)
            }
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

    private func dispatchKey(
        _ type: NSEvent.EventType, keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags,
        in view: NSView
    ) {
        guard let window = view.window,
            let event = WebKitPageAgents.keyEvent(
                type: type, in: window, keyCode: keyCode, characters: characters, modifierFlags: modifiers)
        else { return }
        if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
    }

    // MARK: - Actions - Native App Window

    private func applyToAppWindow(_ event: TakeoverInputEvent, window: OhmMacComputerWindow) {
        // Local activity blocks new presses, but never strands a remote press.
        if event.kind == .keyUp {
            guard let code = event.keyCode, heldKeyCodes.remove(code) != nil else { return }
        } else if event.kind == .pointerUp {
            guard heldMouseButtons.remove(event.button ?? 0) != nil else { return }
        } else if !desktop.windowQuiet() {
            return
        }

        let bounds = window.boundsNow
        let mods = Self.nsModifiers(event.modifierSet)
        let cgMods: CGEventFlags = Self.mapModifiers(
            event.modifierSet, .maskShift, .maskControl, .maskAlternate, .maskCommand)

        switch event.kind {
        case .pointerMove:
            guard let local = Self.clampedPoint(u: event.u, v: event.v, size: bounds.size) else { return }
            lastPointerPoint = local
            guard !heldMouseButtons.isEmpty else { return }
            let type: NSEvent.EventType = heldMouseButtons.contains(1) ? .rightMouseDragged : .leftMouseDragged
            postAppMouse(
                type, at: local, window: window, windowHeight: bounds.height, modifiers: mods, pressure: 1)

        case .pointerDown:
            guard let local = Self.clampedPoint(u: event.u, v: event.v, size: bounds.size) else { return }
            let button = event.button ?? 0
            heldMouseButtons.insert(button)
            lastPointerPoint = local
            postAppMouse(
                button == 1 ? .rightMouseDown : .leftMouseDown, at: local, window: window,
                windowHeight: bounds.height, modifiers: mods, clickCount: max(1, event.clickCount ?? 1), pressure: 1)

        case .pointerUp:
            let button = event.button ?? 0
            let local = Self.clampedPoint(u: event.u, v: event.v, size: bounds.size) ?? lastPointerPoint
            lastPointerPoint = local
            postAppMouse(
                button == 1 ? .rightMouseUp : .leftMouseUp, at: local, window: window,
                windowHeight: bounds.height, modifiers: mods, clickCount: max(1, event.clickCount ?? 1))

        case .scroll:
            let local = Self.clampedPoint(u: event.u, v: event.v, size: bounds.size)
            guard let (dx, dy) = prepareScroll(event, at: local) else { return }
            guard
                let scroll = CGEvent(
                    scrollWheelEvent2Source: CGEventSource(stateID: .privateState), units: .pixel, wheelCount: 2,
                    wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0
                )
            else { return }
            scroll.location = CGPoint(x: bounds.minX + lastPointerPoint.x, y: bounds.minY + lastPointerPoint.y)
            scroll.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            scroll.flags = cgMods
            desktop.post(scroll, window.pid)

        case .keyDown:
            guard let keyCode = event.keyCode else { return }
            heldKeyCodes.insert(keyCode)
            postAppKey(keyCode, down: true, window: window, flags: cgMods)

        case .keyUp:
            guard let keyCode = event.keyCode else { return }
            postAppKey(keyCode, down: false, window: window, flags: cgMods)

        case .text:
            guard let text = event.text, !text.isEmpty, text.count <= 4096 else { return }
            let source = CGEventSource(stateID: .privateState)
            for character in text {
                let units = Array(character.utf16.prefix(20))
                for isDown in [true, false] {
                    if let cg = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown) {
                        cg.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                        desktop.post(cg, window.pid)
                    }
                }
            }
        }
    }

    private func postAppMouse(
        _ type: NSEvent.EventType, at local: CGPoint, window: OhmMacComputerWindow,
        windowHeight: CGFloat? = nil, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1, pressure: Float = 0
    ) {
        let location = OhmMacComputerWindow.eventLocation(for: local)
        guard
            let mouse = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id),
                context: nil, eventNumber: 0, clickCount: clickCount, pressure: pressure
            )?.cgEvent
        else { return }
        desktop.post(mouse, window.pid)
    }

    private func postAppKey(
        _ keyCode: UInt16, down: Bool, window: OhmMacComputerWindow, flags: CGEventFlags = []
    ) {
        guard
            let cg = CGEvent(
                keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: keyCode, keyDown: down)
        else { return }
        cg.flags = flags
        desktop.post(cg, window.pid)
    }

    // MARK: - Actions - Simulator

    /// Works through what is queued in order, and asks again before each action whether the viewer still may. Typing a
    /// long text takes longer than the viewer waits for an answer, so it goes on after one.
    private func actOnQueued(_ device: OhmTakeoverDevice, authorized: @escaping @MainActor () async -> Bool) {
        guard deviceWorker == nil, !deviceActions.isEmpty else { return }
        deviceWorker = Task { [weak self] in
            while let self, !released, !deviceActions.isEmpty {
                guard await authorized(), !released else {
                    deviceActions.removeAll()
                    break
                }
                guard !deviceActions.isEmpty else { break }
                await actOnDevice(device, deviceActions.removeFirst())
            }
            self?.deviceWorker = nil
        }
    }

    /// Holds the viewer's next batch back while the device catches up, so scrolling adds up there meanwhile.
    private func waitForDevice(atMost limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while deviceWorker != nil, !released, .now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Returns once no action is under way, so the viewer's lease can go without one taking it again.
    func finishDeviceActions() async { await deviceWorker?.value }

    private func actions(for event: TakeoverInputEvent, on device: OhmTakeoverDevice) -> [OhmDeviceAction] {
        let unit = CGSize(width: 1, height: 1)
        switch event.kind {
        case .pointerMove, .keyUp: return []
        case .pointerDown:
            guard let point = Self.clampedPoint(u: event.u, v: event.v, size: unit) else { return [] }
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
            else { return [] }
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
            guard let keyCode = event.keyCode else { return [] }
            if event.modifierSet.contains(.command) {
                return Self.deviceShortcuts[Int(keyCode)].map { [.button($0)] } ?? []
            }
            if keyCode == kVK_Home { return [.button(.home)] }
            if let key = Self.deviceKeys[Int(keyCode)] { return [.key(code: key)] }
            // AppKit gives the function keys characters of their own, from U+F700 on, that nobody can type.
            guard !event.modifierSet.contains(.control), let text = event.text,
                text.unicodeScalars.allSatisfy({ $0.value >= 32 && !(0xF700...0xF8FF).contains($0.value) })
            else { return [] }
            return Self.typing(text)
        case .text:
            guard let text = event.text, text.count <= 4096 else { return [] }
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
