import AppKit
import OhmPageProbe

// MARK: - Types

/// Geometry and style of the focused field; cross-origin nested fields carry `holdsButton = false`.
struct AutofillField: Equatable {
    let rect: CGRect
    let trailingInset: CGFloat
    let isDark: Bool
    let zoom: CGFloat
    let holdsButton: Bool
}

/// Manages a page's password key button, suggestion list, and save prompts.
/// Nothing is filled until the person selects a row, when every rule is checked again.
@MainActor
final class BrowserPageAutofill: PageAutofilling {
    // MARK: - Types

    private enum Opening {
        case byItself
        case byButton
        case opened
        case choosing
    }

    // MARK: - Static Variables

    static var openPasswords: (@MainActor (BrowserPage) -> Void)?
    private static let settleTime = Duration.milliseconds(80)

    private static let fieldScript = """
        let field = document.activeElement;
        while (field?.shadowRoot?.activeElement) field = field.shadowRoot.activeElement;
        if (!(field instanceof HTMLInputElement)) return null;
        if (marks) globalThis.__ohmAutofillField = new WeakRef(field);
        else if (globalThis.__ohmAutofillField?.deref() !== field) return null;
        const box = field.getBoundingClientRect();
        const style = getComputedStyle(field);
        const ink = (style.color.match(/[\\d.]+/g) || []).slice(0, 3).map(Number);
        let view = window;
        let x = box.left;
        let y = box.top;
        for (let holder = view.frameElement; holder; view = view.parent, holder = view.frameElement) {
          const around = holder.getBoundingClientRect();
          const edge = view.parent.getComputedStyle(holder);
          x += around.left + holder.clientLeft + (parseFloat(edge.paddingLeft) || 0);
          y += around.top + holder.clientTop + (parseFloat(edge.paddingTop) || 0);
        }
        return {
          x, y, width: box.width, height: box.height,
          inset: parseFloat(style.paddingRight) + parseFloat(style.borderRightWidth) || 0,
          dark: (ink[0] * 0.299 + ink[1] * 0.587 + ink[2] * 0.114) > 140,
          depth: view === view.top ? 0 : view.parent === view.top ? 1 : 2
        };
        """

    private static let pageScript = """
        const view = globalThis.visualViewport;
        const frame = document.activeElement;
        const answer = { scale: view?.scale || 1, left: view?.offsetLeft || 0, top: view?.offsetTop || 0 };
        if (frame instanceof HTMLIFrameElement || frame instanceof HTMLFrameElement) {
          const box = frame.getBoundingClientRect();
          const style = getComputedStyle(frame);
          answer.frame = {
            x: box.left + frame.clientLeft + (parseFloat(style.paddingLeft) || 0),
            y: box.top + frame.clientTop + (parseFloat(style.paddingTop) || 0),
            width: box.width, height: box.height
          };
        }
        return answer;
        """

    private static let refocusScript = """
        const field = globalThis.__ohmAutofillField?.deref();
        if (!field?.isConnected) return false;
        field.blur();
        field.focus({ preventScroll: true });
        return true;
        """

    // MARK: - Variables

    private(set) weak var page: BrowserPage?
    var authenticator: any BrowserDeviceAuthenticating = AutofillAuthenticator()
    var passkeyAuthenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    var passkeyRequest: PasskeyChoiceRequest? {
        didSet { if passkeyRequest?.id != oldValue?.id { refreshChoices() } }
    }
    var strongPassword: AutofillStrongPassword?
    var unreportedSecrets: [(secret: String, document: Int)] = []

    private(set) var choices: [AutofillChoice] = []
    private(set) lazy var signIn = PageSignIn(autofill: self)
    private let menu = AutofillMenu()
    private let button = AutofillKeyButton()
    private let pageWatch = AutofillPageWatch()

    private var requestID: UUID?
    private var frame: BrowserContentFrame?
    private var field: AutofillField?
    private var keyPressID: UUID?
    private var candidateID: UUID?
    private var opening = Opening.byItself
    private var isMarked = false
    private var loading: Task<Void, Never>?
    private var checking: Task<Void, Never>?
    private var monitor: Any?
    private var resignation: (any NSObjectProtocol)?

    // MARK: - Initializers

    init(page: BrowserPage) {
        self.page = page
        button.pressed = { [weak self] in self?.toggleMenu() }
        pageWatch.left = { [weak self] in self?.hide() }
        menu.chose = { [weak self] in self?.choose($0) }
        menu.resized = { [weak self] in self?.placeMenu() }
    }

    // MARK: - Actions - Following

    func start() {
        signIn.start()
        followState()
    }

    private func followState() {
        withObservationTracking {
            follow()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followState() }
        }
    }

    private func follow() {
        guard let page else { return }
        let request = page.credentialState.fillRequest
        if request?.id != requestID {
            requestID = request?.id
            requestChanged(to: request)
        } else if request?.fieldRect != nil {
            checkField(after: .zero)
        }
        if let press = page.credentialState.keyPress, press.id != keyPressID {
            keyPressID = press.id
            answer(press.key)
        }
        let candidate = page.credentialState.saveCandidate
        if candidate?.id != candidateID {
            candidateID = candidate?.id
            if let candidate { Task { await offerSaving(candidate) } }
        }
    }

    private func requestChanged(to request: BrowserCredentialFillRequest?) {
        loading?.cancel()
        closeMenu()
        if case .opened = opening { opening = .byItself }
        isMarked = false
        guard let page, let request, store(offering: request) != nil,
            let target = page.credentialState.fillTarget(for: request.id)
        else {
            choices = []
            checkField()
            return
        }
        frame = target.frame
        load(for: request)
    }

    private func refreshChoices() {
        guard let request = page?.credentialState.fillRequest, request.id == requestID else { return }
        loading?.cancel()
        load(for: request)
    }

    private func load(for request: BrowserCredentialFillRequest) {
        guard let browser = store(offering: request) else { return }
        loading = Task { [weak self] in
            guard let self else { return }
            let measured = await measure(marks: !isMarked)
            guard !Task.isCancelled else { return }
            isMarked = isMarked || measured != nil
            let found = await loadChoices(for: request, from: browser)
            guard !Task.isCancelled, requestID == request.id, store(offering: request) != nil else { return }
            choices = found
            guard let measured, !found.isEmpty else {
                if case .byButton = opening { opening = .byItself }
                return hide()
            }
            show(measured)
            if menu.isShown { return menu.update(found) }
            switch opening {
            case .byButton: openMenu(selectsFirst: false)
            // Return takes an account immediately, never a command.
            case .byItself where found.contains(where: \.opensMenu): openMenu(selectsFirst: found[0].isAccount)
            case .byItself, .opened, .choosing: break
            }
        }
    }

    // MARK: - Actions - Rules

    /// Returns the store allowed to offer passwords for `request`, or nil when policy forbids it.
    func store(offering request: BrowserCredentialFillRequest) -> BrowserStore? {
        guard let page, !page.isPrivateBrowsing, page.isCredentialAccessEnabled,
            !page.credentialState.passwordsHandledElsewhere, !page.credentialSession.isAgentActing,
            !page.isSpaceLockedForVault, !agentScriptRan(in: page),
            let browser = page.linkDestinationHost.browser ?? page.host?.browser, !browser.isPrivateBrowsing
        else { return nil }
        return browser
    }

    private func agentScriptRan(in page: BrowserPage) -> Bool {
        guard let tabID = page.navigationContext?.tabID else { return false }
        return OhmAgentVaultController.active?.hasCustomEvaluationConflict(
            forTab: tabID, documentToken: page.committedNavigationCount) ?? false
    }

    // MARK: - Actions - Field

    private func checkField(after delay: Duration = settleTime) {
        guard field != nil else { return }
        checking?.cancel()
        checking = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            let measured = await measure(marks: false)
            guard !Task.isCancelled else { return }
            if let measured {
                show(measured)
            } else {
                hide()
                page?.credentialState.dismissFillRequest()
            }
        }
    }

    private func measure(marks: Bool) async -> AutofillField? {
        guard let page, let frame, let evaluate = page.credentialEvaluator,
            let evaluateInPage = page.credentialMainFrameEvaluator,
            let field = try? await evaluate(Self.fieldScript, ["marks": marks], frame) as? [String: Any],
            let whole = try? await evaluateInPage(Self.pageScript, [:]) as? [String: Any],
            var box = CGRect(field), let depth = (field["depth"] as? NSNumber)?.intValue
        else { return nil }
        if depth > 0 {
            guard let holder = (whole["frame"] as? [String: Any]).flatMap(CGRect.init) else { return nil }
            box = depth == 1 ? box.offsetBy(dx: holder.minX, dy: holder.minY) : holder
        }
        func number(_ key: String, in values: [String: Any]) -> CGFloat {
            CGFloat((values[key] as? NSNumber)?.doubleValue ?? 0)
        }
        let scale = page.pageZoom * max(number("scale", in: whole), 0.1)
        box = box.offsetBy(dx: -number("left", in: whole), dy: -number("top", in: whole))
            .applying(CGAffineTransform(scaleX: scale, y: scale))
            .offsetBy(dx: page.contentOrigin.x, dy: page.contentOrigin.y)
        return AutofillField(
            rect: box, trailingInset: number("inset", in: field) * scale,
            isDark: field["dark"] as? Bool ?? false, zoom: scale, holdsButton: depth < 2)
    }

    private func show(_ measured: AutofillField) {
        guard let view = page?.nativeView, let host = view.superview, view.window != nil else { return hide() }
        field = measured
        if pageWatch.superview !== view { view.addSubview(pageWatch) }
        let rect = view.convert(measured.rect.flipped(in: view), to: host)
        let fits =
            measured.holdsButton && rect.width >= 60 && rect.height >= 14
            && view.frame.contains(CGPoint(x: rect.maxX - measured.trailingInset - 1, y: rect.midY))
        if fits { button.place(at: rect, of: host, for: measured) } else { button.removeFromSuperview() }
        if menu.isShown { placeMenu() }
        watch()
    }

    func hide() {
        loading?.cancel()
        checking?.cancel()
        closeMenu()
        field = nil
        button.removeFromSuperview()
        pageWatch.removeFromSuperview()
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        resignation.map(NotificationCenter.default.removeObserver)
        resignation = nil
    }

    private func watch() {
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .keyDown, .scrollWheel]
            ) { [weak self] event in
                MainActor.assumeIsolated { self?.observe(event) }
                return event
            }
        }
        if resignation == nil {
            resignation = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: page?.nativeView.window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.closeMenu() } }
        }
    }

    private func observe(_ event: NSEvent) {
        guard let view = page?.nativeView, event.window === view.window else { return }
        let isPress = event.type == .leftMouseDown || event.type == .rightMouseDown
        let isInPage = view.superview.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false
        if isPress, !isInPage { closeMenu() }
        checkField()
    }

    // MARK: - Actions - List

    private func toggleMenu() {
        if menu.isShown { return closeMenu() }
        if case .choosing = opening { return }
        if page?.credentialState.fillRequest != nil, !choices.isEmpty { return openMenu(selectsFirst: false) }
        guard let frame, let evaluate = page?.credentialEvaluator else { return }
        opening = .byButton
        Task { _ = try? await evaluate(Self.refocusScript, [:], frame) }
    }

    private func openMenu(selectsFirst: Bool) {
        guard field != nil, let page, let requestID, page.nativeView.window?.isVisible == true else { return }
        opening = .opened
        menu.show(choices, selectsFirst: selectsFirst)
        placeMenu()
        Task { await page.holdCredentialKeys(true, for: requestID) }
    }

    private func placeMenu() {
        guard let field, let view = page?.nativeView, let window = view.window else { return }
        let isList = choices.contains(where: \.isAccount)
        let anchor =
            isList || button.superview == nil
            ? view.convert(field.rect.flipped(in: view), to: nil) : button.convert(button.bounds, to: nil)
        menu.place(below: window.convertToScreen(anchor), of: window, listsAccounts: isList)
    }

    private func closeMenu() {
        guard menu.isShown else { return }
        menu.close()
        guard let page, let requestID else { return }
        Task { await page.holdCredentialKeys(false, for: requestID) }
    }

    private func answer(_ key: BrowserCredentialPopupKey) {
        guard menu.isShown else { return }
        if key.step != 0 { menu.move(by: key.step) }
        if key.choosesSelection, !menu.chooseSelection(), let page, let requestID {
            Task { await page.holdCredentialKeys(true, for: requestID) }
        }
        if key.dismissesPopup { closeMenu() }
    }

    // MARK: - Actions - Choosing

    private func choose(_ choice: AutofillChoice) { Task { await take(choice) } }

    func take(_ choice: AutofillChoice) async {
        guard let page, let request = page.credentialState.fillRequest else { return }
        if case .choosing = opening { return }
        opening = .choosing
        defer { opening = .opened }
        closeMenu()
        do {
            try await choice.take(request)
        } catch BrowserCredentialSensitiveAccessError.authenticationDenied {
        } catch {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Couldn’t fill this page."), systemImage: "key.fill"))
        }
    }

    // MARK: - Actions - Agents

    func keepFromAgents(_ secret: String) {
        guard let page else { return }
        unreportedSecrets.append((secret, page.committedNavigationCount))
        reportFilledSecrets()
    }

    func reportFilledSecrets() {
        guard !unreportedSecrets.isEmpty, let tabID = page?.navigationContext?.tabID,
            let vault = OhmAgentVaultController.active
        else { return }
        for (secret, document) in unreportedSecrets {
            vault.markVaultFilled(forTab: tabID, documentToken: document)
            vault.trackFilledSecret(secret, forTab: tabID)
        }
        unreportedSecrets = []
    }
}

// MARK: - Geometry

extension CGRect {
    fileprivate init?(_ values: [String: Any]) {
        let coords = ["x", "y", "width", "height"].compactMap { (values[$0] as? NSNumber)?.doubleValue }
        guard coords.count == 4, coords.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }),
            coords[2] > 0, coords[3] > 0
        else { return nil }
        self.init(x: coords[0], y: coords[1], width: coords[2], height: coords[3])
    }

    @MainActor
    fileprivate func flipped(in view: NSView) -> CGRect {
        view.isFlipped ? self : CGRect(x: minX, y: view.bounds.height - maxY, width: width, height: height)
    }
}
