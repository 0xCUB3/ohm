import SwiftUI
import UIKit

/// Offers the logins the page's Space keeps for a focused sign-in field, in a
/// bar above the keyboard, and fills the one the person takes once they proved
/// who they are. The system's own AutoFill stays in the keyboard, and the bar
/// shows only where Ohm keeps a login for the site, or offers a strong password
/// for a new one. A password the page signed in with is offered to be saved.
///
/// The page reports its fields and nothing more, and every rule is checked
/// again when a login fills.
@MainActor
final class MobilePageAutofill {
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
    /// Asks whether to save a password; tests answer in the person's place.
    lazy var askToSave:
        (MobileSavePasswordQuestion, @escaping @MainActor (MobileSavePasswordQuestion.Answer) -> Void) -> Void = {
            [weak self] in self?.present($0, answer: $1)
        }
    /// The logins offered for the focused field, best first.
    private(set) var accounts: [AutofillAccount] = []
    /// Whether the focused field takes a new password, which Ohm offers to make.
    private(set) var suggestsPassword = false
    /// The strong password the page's form holds until it is sent, with the
    /// login it is already saved as.
    var strongPassword: (login: CredentialDescriptor, password: String)?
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

    /// Follows the page's requests and submitted passwords from now on.
    func start() {
        withObservationTracking {
            follow(page?.credentialState.fillRequest)
            follow(page?.credentialState.saveCandidate)
        } onChange: { [weak self] in
            Task { @MainActor in self?.start() }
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
        let isNew = request.passwordKind == .new
        let logins =
            isNew ? [] : (try? await browser.credentialSuggestions(for: request.origin, in: page.spaceID)) ?? []
        let holdsFocus = await holdsFocus(in: frame, marks: true)
        guard !Task.isCancelled, requestID == request.id, store(offering: request) != nil else { return }
        guard holdsFocus, isNew || !logins.isEmpty else { return hide() }
        accounts = AutofillAccount.ranked(logins.map { AutofillAccount($0) }, for: request)
        suggestsPassword = isNew
        show()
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

    private func holdsFocus(in frame: BrowserContentFrame, marks: Bool) async -> Bool {
        guard let evaluate = page?.credentialEvaluator else { return false }
        return (try? await evaluate(Self.focusScript, ["marks": marks], frame)) as? Bool == true
    }

    // MARK: - Actions - Rules

    /// The store whose logins `request` may be offered now, or nil when none
    /// may: the field is in another site's frame or asks for something else,
    /// the window is private, or the Space is locked or keeps no passwords.
    func store(offering request: BrowserCredentialFillRequest) -> BrowserStore? {
        guard request.codeFields == nil, request.autofill == nil,
            !request.isCrossOriginFrame, request.origin == request.topLevelOrigin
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
        let reason = String(localized: "fill your sign-in for \(request.origin.host)")
        guard (try? await authenticator.authenticate(reason: reason)) == true else { return }
        do {
            try await fill(account.id, after: request, formID: formID)
            hide()
        } catch {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Couldn’t fill this page."), systemImage: "key.fill"))
        }
    }

    /// Makes a password to the site's rules, saves it, then fills it into the
    /// form's new password fields. It is saved first, so no form ever holds a
    /// password the person can't find again. Asking twice for one form
    /// replaces the first.
    func takeStrongPassword() async {
        guard !isFilling, let request = page?.credentialState.fillRequest, request.passwordKind == .new else { return }
        isFilling = true
        defer { isFilling = false }
        do {
            try await fillStrongPassword(for: request)
            hide()
        } catch {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Couldn’t fill this page."), systemImage: "key.fill"))
        }
    }

    private func fillStrongPassword(for request: BrowserCredentialFillRequest) async throws {
        guard let page, let browser = store(offering: request), let url = URL(string: request.origin.description)
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        let recipe = try browser.core.query(StrongPassword(requirements: request.requirements, style: .grouped))
        guard let password = recipe.drawPassword() else { throw BrowserCredentialFillError.formChanged }
        let earlier = strongPassword.flatMap { $0.login.origins.contains(request.origin) ? $0.login : nil }
        let username = await page.credentialFormUsername(for: request.id) ?? ""
        guard store(offering: request) === browser else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        let login = try await browser.saveCredential(
            username: username, password: password, for: url, in: page.spaceID, replacing: earlier)
        strongPassword = (login, password)
        try await page.fillGeneratedPassword(password, for: request.id)
    }

    /// The vault is asked again for the site and the Space, so a login that
    /// no longer matches never fills.
    private func fill(_ id: UUID, after request: BrowserCredentialFillRequest, formID: String) async throws {
        let stale = BrowserCredentialFillError.staleOrMismatchedRequest
        guard let page, let evaluate = page.credentialEvaluator,
            let live = await liveRequest(after: request, formID: formID), let browser = store(offering: live),
            try await browser.credentialSuggestions(for: live.origin, in: page.spaceID).contains(where: { $0.id == id }
            ),
            let credential = try await browser.credential(id: id, in: page.spaceID),
            store(offering: live) === browser
        else { throw stale }
        try await page.credentialSession.fill(
            credential, for: live.id,
            vaults: try browser.credentialAccess(.fill, in: page.spaceID, origin: live.origin).vaults,
            evaluate: evaluate)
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

    // MARK: - Actions - Bar

    private func show() {
        guard let webView = page?.webView else { return }
        bar?.removeFromSuperview()
        let content = UIHostingConfiguration {
            MobileAutofillBar(
                accounts: accounts, suggestsPassword: suggestsPassword,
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
        accounts = []
        suggestsPassword = false
        bar?.removeFromSuperview()
        bar = nil
    }
}

/// The offered logins side by side, best first; more than fit scroll. A new
/// password's field has a strong password in their place.
private struct MobileAutofillBar: View {
    // MARK: - Variables

    let accounts: [AutofillAccount]
    let suggestsPassword: Bool
    let take: (AutofillAccount) -> Void
    let takeStrongPassword: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(accounts, id: \.id) { account in
                    capsule(account.mark.symbol) {
                        take(account)
                    } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: account.title).font(.subheadline.weight(.medium))
                            Text(verbatim: account.mark.name).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if suggestsPassword {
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
