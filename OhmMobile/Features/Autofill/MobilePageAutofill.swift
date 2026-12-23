import SwiftUI
import UIKit

/// Offers what the page's Space keeps for a focused sign-in field, its logins
/// or their verification codes, in a bar above the keyboard, and fills the one
/// the person takes once they proved who they are. The system's own AutoFill
/// stays in the keyboard, and the bar shows only where Ohm keeps something for
/// the site, or offers a strong password for a new one. A password the page
/// signed in with is offered to be saved.
///
/// The page reports its fields and nothing more, and every rule is checked
/// again when a login fills.
@MainActor
final class MobilePageAutofill: PageAutofilling {
    // MARK: - Types

    /// What the bar holds for the focused field.
    enum Offer: Equatable {
        /// The site's logins or codes, best first.
        case accounts([AutofillAccount])
        /// A password Ohm makes.
        case newPassword
    }

    // MARK: - Static Variables

    private static let margin: CGFloat = 8
    /// How often the field is looked at while the bar shows, since a page
    /// doesn't say that the person went to a field that is no sign-in's.
    private static let watchInterval = Duration.milliseconds(500)
    /// How long a page has to ask again after the person was asked who they
    /// are, which can take its field's focus.
    private static let returnTime = Duration.seconds(2)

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
    /// Asks who the person is before a password leaves the vault.
    var authenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    /// Answers whether to save a password in the person's place, in tests.
    var answersInPlace: ((SavePasswordQuestion, @escaping @MainActor (SavePasswordQuestion.Answer) -> Void) -> Void)?
    private(set) var offer: Offer? { didSet { placeBar() } }
    var strongPassword: AutofillStrongPassword?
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
        let accounts =
            request.codeFields != nil
            ? await codeAccounts(for: request, from: browser)
            : AutofillAccount.ranked(
                (await logins(for: request, from: browser) + providerSignIns(for: request, from: browser))
                    .map { AutofillAccount($0) }, for: request)
        return accounts.isEmpty ? nil : .accounts(accounts)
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

    /// Fills `account` once the person proved who they are. A failed fill
    /// leaves the page as it was.
    func take(_ account: AutofillAccount) async {
        guard !isFilling, let page, let request = page.credentialState.fillRequest,
            let formID = page.credentialState.fillTarget(for: request.id)?.formID
        else { return }
        isFilling = true
        defer { isFilling = false }
        // The provider asks who the person is, so Ohm doesn't.
        if account.mark == .provider {
            do {
                try await signIn(with: account.id, for: request)
                hide()
            } catch {
                postFailure()
            }
            return
        }
        let reason = String(localized: "fill your sign-in for \(request.origin.host)")
        guard (try? await authenticator.authenticate(reason: reason)) == true else { return }
        do {
            guard let live = await liveRequest(after: request, formID: formID) else {
                throw BrowserCredentialFillError.staleOrMismatchedRequest
            }
            if account.mark == .code {
                try await fillCode(of: account.id, for: live)
            } else {
                try await fillLogin(account.id, for: live)
            }
            hide()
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

    /// The request of the same form on the same site, which the page may have
    /// made anew as the person came back to it.
    private func liveRequest(
        after request: BrowserCredentialFillRequest, formID: String
    ) async -> BrowserCredentialFillRequest? {
        let deadline = ContinuousClock.now + Self.returnTime
        repeat {
            if let page, let live = page.credentialState.fillRequest, live.origin == request.origin,
                live.topLevelOrigin == request.topLevelOrigin, live.passwordKind == request.passwordKind,
                page.credentialState.fillTarget(for: live.id)?.formID == formID
            {
                return live
            }
            try? await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return nil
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
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: webView.safeAreaLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: webView.safeAreaLayoutGuide.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: webView.keyboardLayoutGuide.topAnchor, constant: -Self.margin),
        ])
        bar = view
    }

    /// Takes the bar away.
    func hide() {
        offer = nil
    }
}

/// The offered logins or codes side by side, best first; more than fit scroll. A new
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
