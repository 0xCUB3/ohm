import SwiftUI
import UIKit

/// What Ohm adds to the system's AutoFill on a page. The system offers saved
/// passwords, passkeys and codes above the keyboard, and Ohm's extension fills
/// them, once the person turned that on, which they are asked at the first
/// field Ohm could fill. A bar of Ohm's own offers only what the system knows
/// nothing of: an account from elsewhere the person signs in to the site with,
/// a strong password that Ohm makes to the site's rules and saves, and, until
/// Apple lets Ohm's pages ask the system, a passkey the page waits for. A
/// password the page signed in with is offered to be saved.
///
/// The page reports its fields and nothing more, and every rule is checked
/// again when something fills.
@MainActor
final class MobilePageAutofill: PageAutofilling {
    // MARK: - Types

    /// What the bar holds for the focused field.
    enum Offer: Equatable {
        /// The passkeys the page waits for and the accounts from elsewhere that
        /// sign in here, best first.
        case accounts([AutofillAccount])
        /// A password Ohm makes.
        case newPassword
    }

    // MARK: - Static Variables

    private static let margin: CGFloat = 8
    /// How often the field is looked at while the bar shows, since a page
    /// doesn't say that the person went to a field that is no sign-in's.
    private static let watchInterval = Duration.milliseconds(500)
    /// Whether the field that asked still holds the focus. The first look
    /// remembers it.
    private static let focusScript = """
        let field = document.activeElement;
        while (field?.shadowRoot?.activeElement) field = field.shadowRoot.activeElement;
        if (!(field instanceof HTMLInputElement)) return false;
        if (marks) globalThis.__ohmAutofillField = new WeakRef(field);
        return globalThis.__ohmAutofillField?.deref() === field;
        """

    // MARK: - Variables

    private(set) weak var page: MobileBrowserPage?
    /// Answers whether to save a password in the person's place, in tests.
    var answersInPlace: ((SavePasswordQuestion, @escaping @MainActor (SavePasswordQuestion.Answer) -> Void) -> Void)?
    private(set) var offer: Offer? { didSet { placeBar() } }
    var strongPassword: AutofillStrongPassword?
    var passkeyAuthenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    /// A page often asks after its field took the focus, so the bar follows.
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
    private var isFilling = false
    private var loading: Task<Void, Never>?

    // MARK: - Initializers

    init(page: MobileBrowserPage) {
        self.page = page
    }

    // MARK: - Actions - Following

    /// Follows the page's requests, submitted passwords and sign-ins from now
    /// on.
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
        await askForSystemAutofill(for: request, from: browser)
        let found = await found(for: request, from: browser)
        let holdsFocus = await holdsFocus(in: frame, marks: true)
        guard !Task.isCancelled, requestID == request.id, store(offering: request) != nil else { return }
        guard holdsFocus, let found else { return hide() }
        offer = found
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.watchInterval)
            guard !Task.isCancelled, !isFilling else { continue }
            if store(offering: request) == nil { return hide() }
            if await !self.holdsFocus(in: frame, marks: false), !Task.isCancelled, !isFilling {
                hide()
                page.credentialState.dismissFillRequest()
                return
            }
        }
    }

    private func found(for request: BrowserCredentialFillRequest, from browser: BrowserStore) async -> Offer? {
        if takesNewPassword(request) { return .newPassword }
        guard request.codeFields == nil else { return nil }
        let accounts = AutofillAccount.ranked(
            await passkeys(for: request).map { AutofillAccount($0) }
                + providerSignIns(for: request, from: browser).map { AutofillAccount($0) }, for: request)
        return accounts.isEmpty ? nil : .accounts(accounts)
    }

    /// Has the system ask, now and then, whether Ohm may fill, as the person comes
    /// to a field it keeps something for. A yes gives the field its suggestions
    /// at once.
    private func askForSystemAutofill(for request: BrowserCredentialFillRequest, from browser: BrowserStore) async {
        guard !takesNewPassword(request), await !logins(for: request, from: browser).isEmpty,
            await SystemAutofill.shared.askOnce()
        else { return }
        page?.webView.reloadInputViews()
    }

    /// Whether `request` asks for a password that is not made yet.
    private func takesNewPassword(_ request: BrowserCredentialFillRequest) -> Bool {
        request.codeFields == nil && request.passwordKind == .new
    }

    private func holdsFocus(in frame: BrowserContentFrame, marks: Bool) async -> Bool {
        guard let evaluate = page?.credentialEvaluator else { return false }
        return (try? await evaluate(Self.focusScript, ["marks": marks], frame)) as? Bool == true
    }

    // MARK: - Actions - Rules

    /// The store whose logins `request` may be offered now, or nil when none
    /// may: the field is in another site's frame or asks for something else,
    /// the window is private, or the Space is locked or keeps no passwords.
    func store(offering request: BrowserCredentialFillRequest) -> BrowserStore? {
        guard !request.isCrossOriginFrame, request.origin == request.topLevelOrigin
        else { return nil }
        return openStore
    }

    /// The store of the page's Space while its passwords may be used: not in
    /// a private window, nor in a Space that is locked or keeps none.
    var openStore: BrowserStore? {
        guard let page, page.credentialSession.isEnabled,
            let browser = page.linkDestinationHost.browser ?? page.host?.browser, !browser.isPrivateBrowsing,
            let space = browser.spaceModel(page.spaceID),
            page.linkDestinationHost.spaceAccess.map({ !$0.isLocked(space) }) ?? !space.settings.requiresAuthentication
        else { return nil }
        return browser
    }

    // MARK: - Actions - Filling

    /// Signs in with `account`: with its passkey, once the person verified
    /// themselves, or with its provider, who asks who they are.
    func take(_ account: AutofillAccount) async {
        guard !isFilling, let request = page?.credentialState.fillRequest else { return }
        isFilling = true
        defer { isFilling = false }
        do {
            if account.mark == .passkey {
                try await sign(with: account.id, for: request)
            } else {
                try await signIn(with: account.id, for: request)
            }
            hide()
        } catch BrowserCredentialSensitiveAccessError.authenticationDenied {
            // The person changed their mind.
        } catch {
            postFailure()
        }
    }

    /// Fills a password Ohm makes and saves for the form.
    func takeStrongPassword() async {
        guard !isFilling, let request = page?.credentialState.fillRequest, takesNewPassword(request) else { return }
        isFilling = true
        defer { isFilling = false }
        do {
            try await fillStrongPassword(for: request)
            hide()
        } catch {
            postFailure()
        }
    }

    private func postFailure() {
        BrowserNoticeCenter.shared.post(
            BrowserNotice(message: String(localized: "Couldn’t fill this page."), systemImage: "key.fill"))
    }

    /// No agent reads a page on iPhone or iPad.
    func keepFromAgents(_ secret: String) {}

    // MARK: - Actions - Bar

    private func placeBar() {
        bar?.removeFromSuperview()
        bar = nil
        guard let offer, let webView = page?.webView else { return }
        let content = UIHostingConfiguration {
            MobileAutofillBar(
                offer: offer,
                take: { [weak self] account in Task { await self?.take(account) } },
                takeStrongPassword: { [weak self] in Task { await self?.takeStrongPassword() } })
        }
        .margins(.all, 0)
        let view = content.makeContentView()
        view.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        webView.addSubview(view)
        // With a keyboard of its own attached, Ohm's toolbar stays where the
        // system's keyboard would be.
        let aboveKeyboard = view.bottomAnchor.constraint(
            equalTo: webView.keyboardLayoutGuide.topAnchor, constant: -Self.margin)
        aboveKeyboard.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: webView.safeAreaLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: webView.safeAreaLayoutGuide.trailingAnchor),
            view.bottomAnchor.constraint(
                lessThanOrEqualTo: webView.bottomAnchor,
                constant: -webView.obscuredContentInsets.bottom - Self.margin),
            aboveKeyboard,
        ])
        bar = view
    }

    /// Takes the bar away.
    func hide() {
        offer = nil
    }
}

/// The offered accounts side by side, best first; more than fit scroll. A new
/// password's field has a strong password in their place.
private struct MobileAutofillBar: View {
    // MARK: - Variables

    let offer: MobilePageAutofill.Offer
    let take: (AutofillAccount) -> Void
    let takeStrongPassword: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                switch offer {
                case .accounts(let accounts):
                    ForEach(accounts, id: \.id) { account in
                        capsule(account.mark.symbol) {
                            take(account)
                        } label: {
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
            }
            .padding(.horizontal, 12)
        }
        .scrollClipDisabled()
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AutoFill")
        .accessibilityIdentifier("ohm-autofill-bar")
    }

    private func capsule(
        _ symbol: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View
    ) -> some View {
        Button(action: action) { [label = label()] in
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.body.weight(.semibold))
                label.lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityHint("Fills this page")
    }
}
