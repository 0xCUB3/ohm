import AppKit
import OhmPageProbe

// MARK: - Types

/// The field the person is in, as it sits in its page's view: where it is,
/// how far its text stays from its trailing edge, and whether the page draws
/// it light on dark and at what zoom. A field in a frame Ohm can't place holds no key button,
/// and its suggestions point at the frame.
struct AutofillField: Equatable {
    let rect: CGRect
    let trailingInset: CGFloat
    let isDark: Bool
    let zoom: CGFloat
    let holdsButton: Bool
}

/// Shows a page's password suggestions as Safari does: a key button in the
/// focused sign-in field, a list under it of what the page's Space keeps for
/// the site, and the question whether to save a password the page signed in
/// with.
///
/// The page reports its fields and nothing more. What is offered stays in
/// Ohm's own views, and nothing is filled until the person takes a row of the
/// list, when every rule is checked again.
@MainActor
final class BrowserPageAutofill: PageAutofilling {
    // MARK: - Types

    /// When the list opens next.
    private enum Opening {
        /// As the field's choices load, if one of them opens it.
        case byItself
        /// As they load, whatever they are: the person pressed the key button.
        case byButton
        /// Not for this request, whose list opened already: one the person
        /// closed stays closed.
        case opened
        /// Not while a choice is on its way into the page.
        case choosing
    }

    // MARK: - Static Variables

    /// Opens Ohm's Passwords window on a page's Space.
    static var openPasswords: (@MainActor (BrowserPage) -> Void)?

    /// How long after a click, a key or a scroll the field is looked at
    /// again, once the page has moved its focus.
    private static let settleTime = Duration.milliseconds(80)

    /// Reads the focused field in its own frame, placed in the outermost page
    /// the frame can reach, and how many frames of other sites are around
    /// that one. The first reading of a request remembers the field, and a
    /// later one answers nothing once the focus went elsewhere.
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

    /// Reads how the top page is pinched, and where the frame of another site
    /// that holds the focus sits in it.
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

    /// Moves the focus out of the remembered field and back, so the page
    /// script reads its form again.
    private static let refocusScript = """
        const field = globalThis.__ohmAutofillField?.deref();
        if (!field?.isConnected) return false;
        field.blur();
        field.focus({ preventScroll: true });
        return true;
        """

    // MARK: - Variables

    private(set) weak var page: BrowserPage?
    /// Asks for the person's Touch ID before a saved password or code fills,
    /// where Safari does.
    var authenticator: any BrowserDeviceAuthenticating = AutofillAuthenticator()
    /// Verifies the person before a passkey signs, as every passkey asks.
    var passkeyAuthenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    /// The page's sign-in that waits for a passkey from the suggestions. A
    /// page often asks after its field took the focus, so the field's list
    /// follows.
    var passkeyRequest: PasskeyChoiceRequest? {
        didSet { if passkeyRequest?.id != oldValue?.id { refreshChoices() } }
    }
    var strongPassword: AutofillStrongPassword?
    /// The passwords and codes filled before the page had a tab an agent
    /// could name.
    var unreportedSecrets: [(secret: String, document: Int)] = []

    /// The suggestions for the focused field, best first.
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
    /// Whether the page remembers the request's field, which is the one to
    /// look at again.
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

    /// Follows the page's requests, held keys, submitted passwords and
    /// sign-ins from now on.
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
        let press = page.credentialState.keyPress
        let candidate = page.credentialState.saveCandidate
        if request?.id != requestID {
            requestID = request?.id
            requestChanged(to: request)
        } else if request?.fieldRect != nil {
            checkField(after: .zero)
        }
        if let press, press.id != keyPressID {
            keyPressID = press.id
            answer(press.key)
        }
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
            // The offer went but the field may still hold the focus, with its
            // button.
            choices = []
            checkField()
            return
        }
        frame = target.frame
        load(for: request)
    }

    /// Reads what the focused field offers again, once the page asked for a
    /// passkey or stopped asking.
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
            if menu.isShown {
                menu.update(found)
                return
            }
            switch opening {
            case .byButton: openMenu(selectsFirst: false)
            // Return takes an account at once, but never a command.
            case .byItself where found.contains(where: \.opensMenu): openMenu(selectsFirst: found[0].isAccount)
            case .byItself, .opened, .choosing: break
            }
        }
    }

    // MARK: - Actions - Rules

    /// The store whose passwords `request` may be offered now, or nil when
    /// none may: an agent is acting, its script ran in the document, the
    /// window is private, the Space is locked or keeps no passwords, or an
    /// extension handles them. The core already refused a page or frame that
    /// is not secure.
    func store(offering request: BrowserCredentialFillRequest) -> BrowserStore? {
        guard let page, !page.isPrivateBrowsing, page.isCredentialAccessEnabled,
            !page.credentialState.passwordsHandledElsewhere, !page.credentialSession.isAgentActing,
            !page.isSpaceLockedForVault, !agentScriptRan(in: page),
            let browser = page.linkDestinationHost.browser ?? page.host?.browser, !browser.isPrivateBrowsing
        else { return nil }
        return browser
    }

    /// Whether an agent ran a script of its own in the page's document, which
    /// could read whatever fills it.
    private func agentScriptRan(in page: BrowserPage) -> Bool {
        guard let tabID = page.navigationContext?.tabID else { return false }
        return OhmAgentVaultController.active?.hasCustomEvaluationConflict(
            forTab: tabID, documentToken: page.committedNavigationCount) ?? false
    }

    // MARK: - Actions - Field

    /// Looks at the field again shortly, and takes the button and the list
    /// away once the person left it.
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

    /// Where the focused field sits in the page's view, or nil once the focus
    /// left it.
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
        box = box.applying(CGAffineTransform(scaleX: scale, y: scale))
        box = box.offsetBy(dx: page.contentOrigin.x, dy: page.contentOrigin.y)
        return AutofillField(
            rect: box, trailingInset: number("inset", in: field) * scale, isDark: field["dark"] as? Bool ?? false,
            zoom: scale, holdsButton: depth < 2)
    }

    private func show(_ measured: AutofillField) {
        guard let view = page?.nativeView, let host = view.superview, view.window != nil else { return hide() }
        field = measured
        if pageWatch.superview !== view { view.addSubview(pageWatch) }
        let rect = view.convert(measured.rect.flipped(in: view), to: host)
        let fits =
            measured.holdsButton && rect.width >= 60 && rect.height >= 14
            && view.frame.contains(CGPoint(x: rect.maxX - measured.trailingInset - 1, y: rect.midY))
        if fits {
            button.place(at: rect, of: host, for: measured)
        } else {
            button.removeFromSuperview()
        }
        if menu.isShown { placeMenu() }
        watch()
    }

    /// Takes the button and the list away.
    func hide() {
        loading?.cancel()
        checking?.cancel()
        closeMenu()
        field = nil
        button.removeFromSuperview()
        pageWatch.removeFromSuperview()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        resignation.map(NotificationCenter.default.removeObserver)
        resignation = nil
    }

    /// Watches for the clicks, keys and scrolls that may move the field or
    /// the focus, while the field shows its button.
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
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeMenu() }
            }
        }
    }

    private func observe(_ event: NSEvent) {
        guard let view = page?.nativeView, event.window === view.window else { return }
        // The page hears of a press inside it and closes the list itself.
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
        // A list of commands hangs from the key button; one of accounts hangs
        // from the field, its rows under the field's edge.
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
            // The page gave Return away for good; a list that stays, or shows
            // more, needs it.
            Task { await page.holdCredentialKeys(true, for: requestID) }
        }
        if key.dismissesPopup { closeMenu() }
    }

    // MARK: - Actions - Choosing

    private func choose(_ choice: AutofillChoice) {
        Task { await take(choice) }
    }

    /// Does what the person's choice stands for. A failed fill leaves the
    /// page as it was.
    func take(_ choice: AutofillChoice) async {
        guard let page, let request = page.credentialState.fillRequest else { return }
        if case .choosing = opening { return }
        opening = .choosing
        defer { opening = .opened }
        closeMenu()
        do {
            try await choice.take(request)
        } catch BrowserCredentialSensitiveAccessError.authenticationDenied {
            // The person changed their mind.
        } catch {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Couldn’t fill this page."), systemImage: "key.fill"))
        }
    }

    /// The live request for the form `request` came from, once `reason` was
    /// authenticated. The page asks again when its window takes the focus
    /// back, so the request may be a newer one of the same form and origin.
    func liveRequest(
        after request: BrowserCredentialFillRequest, formID: String?, asking reason: String,
        with authenticator: any BrowserDeviceAuthenticating
    ) async throws -> BrowserCredentialFillRequest {
        do {
            guard try await authenticator.authenticate(reason: reason) else {
                throw BrowserCredentialSensitiveAccessError.authenticationDenied
            }
        } catch {
            throw BrowserCredentialSensitiveAccessError.authenticationDenied
        }
        guard let page, let live = page.credentialState.fillRequest, live.origin == request.origin,
            live.topLevelOrigin == request.topLevelOrigin, live.passwordKind == request.passwordKind,
            let formID, page.credentialState.fillTarget(for: live.id)?.formID == formID,
            store(offering: live) != nil
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        return live
    }

    // MARK: - Actions - Agents

    /// Hides `secret`, which now fills the page, from the agents that may
    /// read its tab, as a password an agent asked Ohm to fill is.
    func keepFromAgents(_ secret: String) {
        guard let page else { return }
        unreportedSecrets.append((secret, page.committedNavigationCount))
        reportFilledSecrets()
    }

    /// Reports the secrets filled so far under the page's tab, once it has
    /// one: a Peek is no tab until the person keeps it.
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
    /// A box a page script answered with, when its numbers can be drawn.
    fileprivate init?(_ values: [String: Any]) {
        let numbers = ["x", "y", "width", "height"].compactMap { (values[$0] as? NSNumber)?.doubleValue }
        guard numbers.count == 4, numbers.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }), numbers[2] > 0,
            numbers[3] > 0
        else { return nil }
        self.init(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }

    /// The rect, measured from the top of `view`, in the view's coordinates.
    @MainActor
    fileprivate func flipped(in view: NSView) -> CGRect {
        view.isFlipped ? self : CGRect(x: minX, y: view.bounds.height - maxY, width: width, height: height)
    }
}
