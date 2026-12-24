import SwiftUI
import UIKit
import WebKit

/// What a page's sign-in field offers. A wide window hangs the list under the
/// field, as the Mac does: saved passwords, passkeys and codes, an account
/// from elsewhere the person signs in to the site with, or a strong password
/// Ohm makes to the site's rules and saves. A narrow one has them in a bar
/// above the keyboard, without what the system offers there itself once the
/// person turned Ohm on for its AutoFill, which they are asked at the first
/// field Ohm could fill. A password the page signed in with is offered to be
/// saved.
///
/// The page reports its fields and nothing more, and every rule is checked
/// again when something fills.
@MainActor
final class MobilePageAutofill: PageAutofilling {
    // MARK: - Types

    /// What the focused field is offered.
    enum Offer: Equatable {
        /// The accounts that sign in here, best first.
        case accounts([AutofillAccount])
        /// A password Ohm makes.
        case newPassword
    }

    // MARK: - Static Variables

    private static let margin: CGFloat = 8
    /// How often the field is looked at while its offer shows, since a page
    /// doesn't say that the person went to a field that is no sign-in's.
    private static let watchInterval = Duration.milliseconds(500)
    /// Where on the page the field that asked is, while it still holds the
    /// focus. The first look remembers it.
    private static let focusScript = """
        let field = document.activeElement;
        while (field?.shadowRoot?.activeElement) field = field.shadowRoot.activeElement;
        if (!(field instanceof HTMLInputElement)) return null;
        if (marks) globalThis.__ohmAutofillField = new WeakRef(field);
        if (globalThis.__ohmAutofillField?.deref() !== field) return null;
        const box = field.getBoundingClientRect();
        let view = window;
        let [x, y] = [box.left, box.top];
        for (let holder = view.frameElement; holder; view = view.parent, holder = view.frameElement) {
          const around = holder.getBoundingClientRect();
          x += around.left + holder.clientLeft;
          y += around.top + holder.clientTop;
        }
        return { x: x + view.scrollX, y: y + view.scrollY, width: box.width, height: box.height };
        """

    // MARK: - Variables

    private(set) weak var page: MobileBrowserPage?
    /// Answers whether to save a password in the person's place, in tests.
    var answersInPlace: ((SavePasswordQuestion, @escaping @MainActor (SavePasswordQuestion.Answer) -> Void) -> Void)?
    private(set) var offer: Offer? { didSet { if offer != oldValue { showOffer() } } }
    /// Asks who the person is before a saved password or code fills.
    var authenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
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
    private var shown: UIView?
    /// The field's place on the page, in the page's own points.
    private var fieldRect: CGRect? { didSet { if fieldRect != oldValue { placeList() } } }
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
        let rect = await focusedField(in: frame, marks: true)
        guard !Task.isCancelled, requestID == request.id, store(offering: request) != nil else { return }
        guard let rect, let found else { return hide() }
        fieldRect = rect
        offer = found
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.watchInterval)
            guard !Task.isCancelled, !isFilling else { continue }
            if store(offering: request) == nil { return hide() }
            let rect = await focusedField(in: frame, marks: false)
            guard !Task.isCancelled, !isFilling else { continue }
            guard let rect else {
                hide()
                page.credentialState.dismissFillRequest()
                return
            }
            fieldRect = rect
        }
    }

    private func found(for request: BrowserCredentialFillRequest, from browser: BrowserStore) async -> Offer? {
        if takesNewPassword(request) { return .newPassword }
        // Above its keyboard the system offers what Ohm keeps by itself.
        let offersSaved = hangsList || SystemAutofill.shared.isOn != true
        if request.codeFields != nil {
            let accounts = offersSaved ? await codeAccounts(for: request, from: browser) : []
            return accounts.isEmpty ? nil : .accounts(accounts)
        }
        let logins =
            await providerSignIns(for: request, from: browser)
            + (offersSaved ? await logins(for: request, from: browser) : [])
        let accounts = AutofillAccount.ranked(
            await passkeys(for: request).map { AutofillAccount($0) } + logins.map { AutofillAccount($0) }, for: request)
        return accounts.isEmpty ? nil : .accounts(accounts)
    }

    /// Whether the window has room for the list under the field.
    private var hangsList: Bool { page?.webView.traitCollection.horizontalSizeClass == .regular }

    /// Has the system ask, once ever, whether Ohm may fill, as the person comes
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

    private func focusedField(in frame: BrowserContentFrame, marks: Bool) async -> CGRect? {
        guard let evaluate = page?.credentialEvaluator,
            let box = (try? await evaluate(Self.focusScript, ["marks": marks], frame)) as? [String: Double],
            let x = box["x"], let y = box["y"], let width = box["width"], let height = box["height"]
        else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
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

    /// Signs in with `account`: with its passkey, password or code, once the
    /// person verified themselves, or with its provider, who asks who they are.
    func take(_ account: AutofillAccount) async {
        guard !isFilling, let request = page?.credentialState.fillRequest else { return }
        isFilling = true
        defer { isFilling = false }
        do {
            switch account.mark {
            case .passkey: try await sign(with: account.id, for: request)
            case .provider: try await signIn(with: account.id, for: request)
            case .code: try await fillCode(of: account.id, for: try await proven(request))
            default: try await fillLogin(account.id, for: try await proven(request))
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

    // MARK: - Actions - Showing

    private func showOffer() {
        shown?.removeFromSuperview()
        shown = nil
        guard let offer, let webView = page?.webView else { return }
        let hangsList = hangsList
        let content = UIHostingConfiguration {
            MobileAutofillOffer(
                offer: offer, isList: hangsList,
                take: { [weak self] account in Task { await self?.take(account) } },
                takeStrongPassword: { [weak self] in Task { await self?.takeStrongPassword() } })
        }
        .margins(.all, 0)
        let view = content.makeContentView()
        view.backgroundColor = .clear
        shown = view
        if hangsList {
            // It lies on the page, and so scrolls with the field.
            webView.scrollView.addSubview(view)
            placeList()
        } else {
            placeBar(view, over: webView)
        }
    }

    /// Hangs the list from the field, or over it where the keyboard leaves no room under it.
    private func placeList() {
        guard let view = shown, let rect = fieldRect, let webView = page?.webView,
            view.superview === webView.scrollView
        else { return }
        let scroll = webView.scrollView
        let zoom = scroll.zoomScale
        let field = CGRect(x: rect.minX * zoom, y: rect.minY * zoom, width: rect.width * zoom, height: rect.height * zoom)
        let size = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let bottom = scroll.convert(webView.keyboardLayoutGuide.layoutFrame, from: webView).minY
        let isUnder = field.maxY + size.height + Self.margin <= bottom
        let right = scroll.bounds.maxX - size.width - Self.margin
        view.frame = CGRect(
            origin: CGPoint(
                x: max(scroll.bounds.minX + Self.margin, min(field.minX, right)),
                y: isUnder ? field.maxY + Self.margin / 2 : field.minY - size.height - Self.margin / 2),
            size: size)
    }

    private func placeBar(_ view: UIView, over webView: WKWebView) {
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
    }

    /// Takes the offer away.
    func hide() {
        offer = nil
        fieldRect = nil
    }
}

/// The offer in the shape its window has room for.
private struct MobileAutofillOffer: View {
    let offer: MobilePageAutofill.Offer
    let isList: Bool
    let take: (AutofillAccount) -> Void
    let takeStrongPassword: () -> Void

    var body: some View {
        if isList {
            MobileAutofillList(offer: offer, take: take, takeStrongPassword: takeStrongPassword)
        } else {
            MobileAutofillBar(offer: offer, take: take, takeStrongPassword: takeStrongPassword)
        }
    }
}

/// The offered accounts under one another, as the Mac's list has them.
private struct MobileAutofillList: View {
    // MARK: - Static Variables

    private static let rowHeight: CGFloat = 52
    /// The rows that show before the list scrolls, with half of the next one to say so.
    private static let shownRows: CGFloat = 5.5
    private static let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    // MARK: - Variables

    let offer: MobilePageAutofill.Offer
    let take: (AutofillAccount) -> Void
    let takeStrongPassword: () -> Void

    var body: some View {
        Group {
            switch offer {
            case .accounts(let accounts):
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(accounts, id: \.id) { account in
                            row(account.title, account.detail, account.mark.symbol) { take(account) }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: Self.rowHeight * min(CGFloat(accounts.count), Self.shownRows))
            case .newPassword:
                row(String(localized: "Suggest New Password"), nil, "key.fill", action: takeStrongPassword)
            }
        }
        .frame(width: 320)
        .padding(6)
        .glassEffect(.regular, in: Self.shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AutoFill")
        .accessibilityIdentifier("ohm-autofill-list")
    }

    private func row(
        _ title: String, _ detail: String?, _ symbol: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color(uiColor: .systemGray), in: .rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).truncationMode(.middle)
                    if let detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityHint("Fills this page")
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
