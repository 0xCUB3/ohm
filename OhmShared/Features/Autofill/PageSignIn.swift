import Foundation

/// Follows a page as it signs in with an account the person has elsewhere. It
/// tells the core what was pressed and what the page shows, saves what the
/// core says worked, and goes on with the account the person chose.
@MainActor
final class PageSignIn {
    // MARK: - Static Variables

    /// How often a page on its way in is looked at.
    private static let lookInterval = Duration.milliseconds(400)
    /// How long a chosen account waits for its provider's page.
    private static let choiceLifetime: TimeInterval = 120

    /// The accounts to go on with, each until it was pressed at its provider, whose page may be in a window of its own.
    private static var chosen: [(spaceID: UUID, provider: CredentialProvider, account: String, until: Date)] = []
    /// The page in each Space that is at a provider now.
    private static var visitors: [UUID: () -> BrowserPlatformPage?] = [:]

    // MARK: - Variables

    private weak var autofill: (any PageAutofilling)?
    private var stage = SignInStage.none
    private var looking: Task<Void, Never>?

    private var page: BrowserPlatformPage? { autofill?.page }

    /// The page that is at the provider for the sign-in this page set out on: itself, or a window it opened.
    var visitor: BrowserPlatformPage? {
        guard let page, page.corePage.signInStage == .away else { return page }
        guard let visitor = Self.visitors[page.spaceID]?(), !visitor.corePage.isReleased,
            visitor.corePage.signInStage == .away
        else { return page }
        return visitor
    }

    // MARK: - Initializers

    init(autofill: any PageAutofilling) {
        self.autofill = autofill
    }

    deinit { looking?.cancel() }

    // MARK: - Actions - Following

    func start() {
        page?.credentialSession.pressed = { [weak self] message, _, origin in
            guard let sight = message.signIn else { return }
            self?.page?.corePage.pressed(message.control, at: origin, showing: sight)
        }
        page?.corePage.followProviderSignIns(self) { [weak self] change in
            guard let self, change.pageID == page?.corePage.id else { return }
            Task { await self.remember(change.signIn) }
        }
        follow()
    }

    private func follow() {
        withObservationTracking {
            follow(page?.corePage.signInStage ?? .none)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func follow(_ next: SignInStage) {
        guard next != stage else { return }
        stage = next
        looking?.cancel()
        looking = nil
        guard next == .away || next == .back else {
            if next == .none, let page { Self.chosen.removeAll { $0.spaceID == page.spaceID } }
            return
        }
        looking = Task { [weak self] in
            while !Task.isCancelled, self?.page?.corePage.signInStage == next {
                await self?.look()
                guard self?.page?.corePage.signInStage == next else { return }
                do { try await Task.sleep(for: Self.lookInterval) } catch { return }
            }
        }
    }

    private func look() async {
        guard let page, let sight = await sight(), !Task.isCancelled, page.corePage.signInStage == stage else { return }
        page.corePage.saw(sight)
        guard stage == .away, page.corePage.signInStage == stage, let host = page.live.documentURL?.host() else {
            return
        }
        Self.chosen.removeAll { $0.until < .now }
        guard let index = Self.chosen.firstIndex(where: { $0.spaceID == page.spaceID && $0.provider.signsIn(at: host) })
        else { return }
        Self.visitors[page.spaceID] = { [weak page] in page }
        let account = Self.chosen[index].account
        guard !account.isEmpty, await press("pressAccount(account, clicks)", ["account": account]) else { return }
        Self.chosen.removeAll { $0.spaceID == page.spaceID && $0.account == account }
    }

    /// What the page shows about being signed in, or nil while it has no
    /// document to say.
    func sight() async -> SignInSight? {
        guard
            let found = try? await page?.credentialMainFrameEvaluator?(
                "return globalThis.__ohmCredentialBridge?.signInSight() ?? null;", [:]) as? [String: Any],
            let asks = found["asks"] as? Bool, let offersWayOut = found["offersWayOut"] as? Bool
        else { return nil }
        return SignInSight(asks: asks, offersWayOut: offersWayOut, account: found["account"] as? String)
    }

    // MARK: - Actions - Remembering

    /// Keeps `signIn` with the Space's logins, where the page may save one.
    private func remember(_ signIn: ProviderSignIn) async {
        guard let page, let browser = autofill?.store(savingFor: signIn.site) else { return }
        _ = try? await browser.rememberProviderSignIn(signIn, in: page.spaceID)
    }

    // MARK: - Actions - Signing in

    /// Whether the page has a button for `login`'s provider.
    func offers(_ login: CredentialDescriptor) async -> Bool { await button(of: login) != nil }

    /// Presses the page's button for `login`'s provider, and goes on with its
    /// account there. False when the page has no such button.
    func go(on login: CredentialDescriptor) async -> Bool {
        guard let page, let provider = login.scope.provider,
            let origin = page.live.documentURL.flatMap(CredentialOrigin.init(url:)),
            let button = await button(of: login)
        else { return false }
        Self.chosen.append((page.spaceID, provider, login.username, Date().addingTimeInterval(Self.choiceLifetime)))
        // A press Ohm makes is no event of the person's, so the core hears of it here.
        page.corePage.pressed(
            provider.control, at: origin, showing: SignInSight(asks: true, offersWayOut: false, account: nil))
        if await press("pressProvider(provider, clicks)", ["provider": button.way], in: button.frame) { return true }
        Self.chosen.removeLast()
        return false
    }

    /// The page's button for `login`'s provider, as the bridge finds it in the
    /// main document or in the provider's own frame.
    private func button(of login: CredentialDescriptor) async -> (way: [String: Any], frame: BrowserContentFrame?)? {
        guard let page, let provider = login.scope.provider else { return nil }
        var way: [String: Any] = ["names": provider.names, "addresses": provider.addresses, "isFrame": false]
        way["control"] = provider.control
        let call = "pressProvider(provider, clicks)"
        if await place(call, ["provider": way], clicks: false, in: nil) != nil { return (way, nil) }
        guard let frame = page.credentialSession.providerFrame, provider.signsIn(at: frame.host) else { return nil }
        way["isFrame"] = true
        return await place(call, ["provider": way], clicks: false, in: frame) == nil ? nil : (way, frame)
    }

    /// Runs `call`, which presses something, in the main document or in `frame`.
    func press(_ call: String, _ arguments: [String: Any] = [:], in frame: BrowserContentFrame? = nil) async -> Bool {
        guard let page, let place = await place(call, arguments, clicks: !page.pressesThroughEngine, in: frame)
        else { return false }
        guard page.pressesThroughEngine else { return true }
        let corner = frame?.viewportOffset ?? (0, 0)
        return await page.press(at: CGPoint(x: place.x + corner.x, y: place.y + corner.y))
    }

    /// Where `call` finds what it presses, which it does itself only when it `clicks`.
    private func place(
        _ call: String, _ arguments: [String: Any], clicks: Bool, in frame: BrowserContentFrame?
    ) async -> CGPoint? {
        let body = "return globalThis.__ohmCredentialBridge?.\(call) ?? null;"
        let arguments = arguments.merging(["clicks": clicks]) { $1 }
        let found =
            if let frame { try? await page?.credentialEvaluator?(body, arguments, frame) } else {
                try? await page?.credentialMainFrameEvaluator?(body, arguments)
            }
        guard let point = found as? [String: Any], let x = point["x"] as? Double, let y = point["y"] as? Double
        else { return nil }
        return CGPoint(x: x, y: y)
    }
}
