import Foundation

/// Follows a page as it signs in with an account the person has elsewhere. It
/// tells the core what was pressed and what the page shows, saves what the
/// core says worked, and goes on with the account the person chose.
@MainActor
final class PageSignIn {
    // MARK: - Static Variables

    /// How often a page on its way in is looked at.
    private static let lookInterval = Duration.milliseconds(400)

    // MARK: - Variables

    private unowned let autofill: any PageAutofilling
    /// The account to go on with at its provider, until it was pressed there.
    private var chosen: (provider: CredentialProvider, account: String)?
    private var stage = SignInStage.none
    private var looking: Task<Void, Never>?

    private var page: BrowserPlatformPage? { autofill.page }

    // MARK: - Initializers

    init(autofill: any PageAutofilling) {
        self.autofill = autofill
    }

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
        guard next == .away || next == .back else {
            if next == .none { chosen = nil }
            return
        }
        looking = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                try? await Task.sleep(for: Self.lookInterval)
            }
        }
    }

    private func look() async {
        guard let page, let sight = await sight(), !Task.isCancelled else { return }
        page.corePage.saw(sight)
        guard let chosen, !chosen.account.isEmpty, let host = page.live.documentURL?.host(),
            chosen.provider.signsIn(at: host),
            await press("pressAccount(account, clicks)", ["account": chosen.account])
        else { return }
        self.chosen = nil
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
        guard let page, let browser = autofill.store(savingFor: signIn.site) else { return }
        _ = try? await browser.rememberProviderSignIn(signIn, in: page.spaceID)
    }

    // MARK: - Actions - Signing in

    /// Presses the page's button for `login`'s provider, and goes on with its
    /// account there. False when the page has no such button.
    func go(on login: CredentialDescriptor) async -> Bool {
        guard let page, let provider = login.scope.provider,
            let origin = page.live.documentURL.flatMap(CredentialOrigin.init(url:))
        else { return false }
        var way: [String: Any] = ["names": provider.names, "addresses": provider.addresses, "isFrame": false]
        way["control"] = provider.control
        chosen = (provider, login.username)
        // A press Ohm makes is no event of the person's, so the core hears of it here.
        page.corePage.pressed(
            provider.control, at: origin, showing: SignInSight(asks: true, offersWayOut: false, account: nil))
        if await press("pressProvider(provider, clicks)", ["provider": way]) { return true }
        if let frame = page.credentialSession.providerFrame, provider.signsIn(at: frame.host) {
            way["isFrame"] = true
            if await press("pressProvider(provider, clicks)", ["provider": way], in: frame) { return true }
        }
        chosen = nil
        return false
    }

    /// Runs `call`, which presses something or says where it is, in the main
    /// document or in `frame`.
    private func press(_ call: String, _ arguments: [String: Any], in frame: BrowserContentFrame? = nil) async -> Bool {
        guard let page else { return false }
        let body = "return globalThis.__ohmCredentialBridge?.\(call) ?? null;"
        let arguments = arguments.merging(["clicks": !page.pressesThroughEngine]) { $1 }
        let found =
            if let frame { try? await page.credentialEvaluator?(body, arguments, frame) } else {
                try? await page.credentialMainFrameEvaluator?(body, arguments)
            }
        guard let point = found as? [String: Any], let x = point["x"] as? Double, let y = point["y"] as? Double
        else { return false }
        guard page.pressesThroughEngine else { return true }
        let corner = frame?.viewportOffset ?? (0, 0)
        return await page.press(at: CGPoint(x: x + corner.x, y: y + corner.y))
    }
}
