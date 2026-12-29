import SwiftUI
import UIKit

/// Offers saved logins, passkeys, codes, provider sign-ins, and strong passwords above the keyboard,
/// re-checking every origin, Space-lock, and private-browsing rule at fill time.
@MainActor
final class MobilePageAutofill: PageAutofilling {
    // MARK: - Types

    /// What the bar holds before its Passwords key, which it always ends with.
    enum Offer: Equatable {
        case accounts([AutofillAccount])
        case newPassword
    }

    // MARK: - Static Variables

    private static let margin: CGFloat = 8
    private static let focusScript = """
        let field = document.activeElement;
        while (field?.shadowRoot?.activeElement) field = field.shadowRoot.activeElement;
        if (!(field instanceof HTMLInputElement)) return false;
        if (marks) globalThis.__ohmAutofillField = new WeakRef(field);
        return globalThis.__ohmAutofillField?.deref() === field;
        """

    // MARK: - Variables

    private(set) weak var page: MobileBrowserPage?
    var answersInPlace: ((SavePasswordQuestion, @escaping @MainActor (SavePasswordQuestion.Answer) -> Void) -> Void)?
    private(set) var offer: Offer? { didSet { placeBar() } }
    var strongPassword: AutofillStrongPassword?
    var authenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    var passkeyAuthenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    var passkeyRequest: PasskeyChoiceRequest? {
        didSet {
            guard passkeyRequest?.id != oldValue?.id, let request = page?.credentialState.fillRequest else { return }
            requestID = nil
            follow(request)
        }
    }
    private(set) lazy var signIn = PageSignIn(autofill: self)
    private var requestID: UUID?
    private var candidateID: UUID?
    private var bar: UIView?
    private var group: UIBarButtonItemGroup?
    private var isFilling = false
    private var loading: Task<Void, Never>?
    private var recheckTask: Task<Void, Never>?
    private var watchedOfferID: UUID?
    private nonisolated(unsafe) var watchObservers: [NSObjectProtocol] = []

    // MARK: - Initializers

    init(page: MobileBrowserPage) { self.page = page }

    deinit {
        for observer in watchObservers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - Actions - Following

    func start() {
        signIn.start()
        followState()
    }

    private func followState() {
        withObservationTracking {
            follow(page?.credentialState.fillRequest)
            follow(page?.credentialState.saveCandidate)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followState() }
        }
    }

    private func follow(_ request: BrowserCredentialFillRequest?) {
        guard request?.id != requestID else { return }
        requestID = request?.id
        loading?.cancel()
        stopWatching()
        guard let request, let browser = store(offering: request) else { return hide() }
        loading = Task { [weak self] in await self?.offer(request, from: browser) }
    }

    private func follow(_ candidate: BrowserCredentialSaveCandidate?) {
        guard candidate?.id != candidateID else { return }
        candidateID = candidate?.id
        if let candidate { Task { await offerSaving(candidate) } }
    }

    private func offer(_ request: BrowserCredentialFillRequest, from browser: BrowserStore) async {
        guard let page, let frame = page.credentialState.fillTarget(for: request.id)?.frame else { return hide() }
        let found = await found(for: request, from: browser)
        let holdsFocus = await holdsFocus(in: frame, marks: true)
        guard !Task.isCancelled, requestID == request.id, store(offering: request) != nil else { return }
        guard holdsFocus else { return hide() }
        offer = found
        watchOffer(request)
    }

    private func watchOffer(_ request: BrowserCredentialFillRequest) {
        stopWatching()
        watchedOfferID = request.id
        watchStore(for: request)
        let center = NotificationCenter.default
        watchObservers = [
            center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor [weak self] in self?.recheckFocus(for: request) }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor [weak self] in self?.recheckFocus(for: request) }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.watchedOfferID == request.id else { return }
                    if self.page?.webView.window == nil || self.store(offering: request) == nil {
                        self.hide()
                        self.page?.credentialState.dismissFillRequest()
                    }
                }
            },
        ]
    }

    private func watchStore(for request: BrowserCredentialFillRequest) {
        guard watchedOfferID == request.id, offer != nil else { return }
        var isAllowed = false
        withObservationTracking {
            isAllowed = store(offering: request) != nil
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.watchStore(for: request)
            }
        }
        if !isAllowed {
            hide()
            page?.credentialState.dismissFillRequest()
        }
    }

    private func recheckFocus(for request: BrowserCredentialFillRequest) {
        recheckTask?.cancel()
        recheckTask = Task { @MainActor [weak self] in
            guard let self, self.watchedOfferID == request.id, !self.isFilling, let page = self.page else { return }
            guard page.webView.window != nil, self.store(offering: request) != nil,
                let frame = page.credentialState.fillTarget(for: request.id)?.frame
            else {
                self.hide()
                page.credentialState.dismissFillRequest()
                return
            }
            let stillFocused = await self.holdsFocus(in: frame, marks: false)
            guard !Task.isCancelled, self.watchedOfferID == request.id, !self.isFilling else { return }
            if !stillFocused {
                self.hide()
                page.credentialState.dismissFillRequest()
            }
        }
    }

    private func stopWatching() {
        watchedOfferID = nil
        recheckTask?.cancel()
        recheckTask = nil
        for observer in watchObservers { NotificationCenter.default.removeObserver(observer) }
        watchObservers.removeAll()
    }

    private func found(for request: BrowserCredentialFillRequest, from browser: BrowserStore) async -> Offer {
        if takesNewPassword(request) { return .newPassword }
        let accounts =
            request.codeFields != nil
            ? await codeAccounts(for: request, from: browser)
            : AutofillAccount.ranked(
                await passkeys(for: request).map(AutofillAccount.init)
                    + logins(for: request, from: browser).map { AutofillAccount($0) }
                    + providerSignIns(for: request, from: browser).map { AutofillAccount($0) }, for: request)
        return .accounts(accounts)
    }

    private func takesNewPassword(_ request: BrowserCredentialFillRequest) -> Bool {
        request.codeFields == nil && request.passwordKind == .new
    }

    private func holdsFocus(in frame: BrowserContentFrame, marks: Bool) async -> Bool {
        guard let evaluate = page?.credentialEvaluator else { return false }
        return (try? await evaluate(Self.focusScript, ["marks": marks], frame)) as? Bool == true
    }

    // MARK: - Actions - Rules

    func store(offering request: BrowserCredentialFillRequest) -> BrowserStore? {
        guard !request.isCrossOriginFrame, request.origin == request.topLevelOrigin else { return nil }
        return openStore
    }

    var openStore: BrowserStore? {
        guard let page, page.credentialSession.isEnabled,
            let browser = page.linkDestinationHost.browser ?? page.host?.browser, !browser.isPrivateBrowsing,
            let space = browser.spaceModel(page.spaceID),
            page.linkDestinationHost.spaceAccess.map({ !$0.isLocked(space) }) ?? !space.settings.requiresAuthentication
        else { return nil }
        return browser
    }

    // MARK: - Actions - Filling

    func take(_ account: AutofillAccount) async {
        guard !isFilling, let request = page?.credentialState.fillRequest else { return }
        isFilling = true
        defer { isFilling = false }
        guard await validateFillTarget(for: request) else { return }
        do {
            switch account.mark {
            case .passkey: try await sign(with: account.id, for: request)
            case .provider: try await signIn(with: account.id, for: request)
            case .code: try await fillCode(of: account.id, for: try await proven(request))
            default: try await fillLogin(account.id, for: try await proven(request))
            }
            hide()
        } catch BrowserCredentialSensitiveAccessError.authenticationDenied {
        } catch {
            postFailure()
        }
    }

    func takeStrongPassword() async {
        guard !isFilling, let request = page?.credentialState.fillRequest, takesNewPassword(request) else { return }
        isFilling = true
        defer { isFilling = false }
        guard await validateFillTarget(for: request) else { return }
        do {
            try await fillStrongPassword(for: request)
            hide()
        } catch {
            postFailure()
        }
    }

    private func validateFillTarget(for request: BrowserCredentialFillRequest) async -> Bool {
        guard let page, page.webView.window != nil,
            let frame = page.credentialState.fillTarget(for: request.id)?.frame,
            store(offering: request) != nil,
            await holdsFocus(in: frame, marks: false)
        else {
            hide()
            self.page?.credentialState.dismissFillRequest()
            return false
        }
        return true
    }

    /// Opens the person's saved passwords, by the rules the bar itself was offered under.
    func openPasswords() {
        guard let page, let request = page.credentialState.fillRequest, store(offering: request) != nil else {
            return hide()
        }
        // The field lets go of the keyboard, so coming back to it looks for what was saved meanwhile.
        page.webView.endEditing(true)
        hide()
        page.host?.openPasswords?()
    }

    private func postFailure() {
        BrowserNoticeCenter.shared.post(
            BrowserNotice(message: String(localized: "Couldn’t fill this page."), systemImage: "key.fill"))
    }

    func keepFromAgents(_ secret: String) {}

    // MARK: - Actions - Bar

    private func placeBar() {
        bar?.removeFromSuperview()
        bar = nil
        if let group { page?.webView.inputAssistantItem.leadingBarButtonGroups.removeAll { $0 === group } }
        group = nil
        guard let offer, let webView = page?.webView else { return }
        guard webView.traitCollection.userInterfaceIdiom != .pad else {
            let group = UIBarButtonItemGroup(barButtonItems: items(for: offer), representativeItem: nil)
            webView.inputAssistantItem.leadingBarButtonGroups.append(group)
            self.group = group
            return
        }
        let view = UIHostingConfiguration {
            MobileAutofillBar(
                offer: offer,
                take: { [weak self] account in Task { await self?.take(account) } },
                takeStrongPassword: { [weak self] in Task { await self?.takeStrongPassword() } },
                openPasswords: { [weak self] in self?.openPasswords() })
        }
        .margins(.all, 0).makeContentView()
        view.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        webView.addSubview(view)
        let aboveKeyboard = view.bottomAnchor.constraint(
            equalTo: webView.keyboardLayoutGuide.topAnchor, constant: -Self.margin)
        aboveKeyboard.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: webView.safeAreaLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: webView.safeAreaLayoutGuide.trailingAnchor),
            view.bottomAnchor.constraint(
                lessThanOrEqualTo: webView.bottomAnchor, constant: -webView.obscuredContentInsets.bottom - Self.margin),
            aboveKeyboard,
        ])
        bar = view
    }

    private func items(for offer: Offer) -> [UIBarButtonItem] {
        let passwords = UIBarButtonItem(
            title: String(localized: "Passwords"), image: UIImage(systemName: "key.fill"),
            primaryAction: UIAction(title: String(localized: "Passwords"), image: UIImage(systemName: "key.fill")) {
                [weak self] _ in self?.openPasswords()
            })
        return choices(for: offer) + [passwords]
    }

    private func choices(for offer: Offer) -> [UIBarButtonItem] {
        guard case .accounts(let accounts) = offer else {
            return [
                item(
                    UIAction(title: String(localized: "Suggest New Password"), image: UIImage(systemName: "key.fill")) {
                        [weak self] _ in Task { await self?.takeStrongPassword() }
                    })
            ]
        }
        guard let best = accounts.first else { return [] }
        func action(_ account: AutofillAccount) -> UIAction {
            UIAction(title: account.title, subtitle: account.detail, image: UIImage(systemName: account.mark.symbol)) {
                [weak self] _ in Task { await self?.take(account) }
            }
        }
        guard accounts.count > 1 else { return [item(action(best))] }
        let more = UIBarButtonItem(
            title: String(localized: "More Accounts"), image: UIImage(systemName: "chevron.up.chevron.down"),
            menu: UIMenu(children: accounts.map(action)))
        return [item(action(best)), more]
    }

    private func item(_ action: UIAction) -> UIBarButtonItem {
        var look = UIButton.Configuration.plain()
        look.image = action.image
        look.title = action.title
        look.imagePadding = 6
        look.titleLineBreakMode = .byTruncatingMiddle
        look.baseForegroundColor = .label
        look.preferredSymbolConfigurationForImage = .init(textStyle: .footnote)
        let button = UIButton(configuration: look, primaryAction: action)
        button.accessibilityHint = String(localized: "Fills this page")
        button.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        return UIBarButtonItem(customView: button)
    }

    func hide() {
        stopWatching()
        offer = nil
    }
}

struct MobileAutofillBar: View {
    // MARK: - Variables

    let offer: MobilePageAutofill.Offer
    var showsPasswordsKey = true
    let take: (AutofillAccount) -> Void
    let takeStrongPassword: () -> Void
    let openPasswords: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                switch offer {
                case .accounts(let accounts):
                    ForEach(accounts, id: \.id) { account in
                        capsule(account.mark.symbol, action: { take(account) }) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: account.title).font(.subheadline.weight(.medium))
                                Text(verbatim: account.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                case .newPassword:
                    capsule("key.fill", action: takeStrongPassword) {
                        Text("Suggest New Password").font(.subheadline.weight(.medium))
                    }
                }
                if showsPasswordsKey { passwordsKey }
            }
            .padding(.horizontal, 12)
        }
        .scrollClipDisabled().scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .accessibilityElement(children: .contain).accessibilityLabel("AutoFill")
        .accessibilityIdentifier("ohm-autofill-bar")
    }

    /// A bare key beside suggestions, and one that says what it opens where nothing matched.
    private var passwordsKey: some View {
        Button(action: openPasswords) {
            HStack(spacing: 9) {
                Image(systemName: "key.fill").font(.body.weight(.semibold))
                if offer == .accounts([]) { Text("Passwords…").font(.subheadline.weight(.medium)) }
            }
            .padding(.horizontal, 14).frame(height: 46).contentShape(.capsule)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Passwords").accessibilityIdentifier("ohm-autofill-passwords")
    }

    private func capsule(
        _ symbol: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View
    ) -> some View {
        Button(action: action) { [label = label()] in
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.body.weight(.semibold))
                label.lineLimit(1)
            }
            .padding(.horizontal, 14).frame(height: 46).contentShape(.capsule)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityHint("Fills this page")
    }
}
