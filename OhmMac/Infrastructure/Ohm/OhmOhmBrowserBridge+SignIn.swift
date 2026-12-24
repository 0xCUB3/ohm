import Foundation
import OhmAgentRuntime
import OhmCore

/// Signing a tab in for an agent, which hears how it went and never what was filled.
extension OhmOhmBrowserBridge {
    // MARK: - Actions - Signing in

    /// A hidden copy signs in on a tab of its own, where the person can do their part.
    func tabToSignIn(for tabID: UUID) async throws -> UUID {
        guard let address = hiddenCopies.address(tabID) else { return tabID }
        return try await openTab(url: address, background: true).id
    }

    func signIn(tabID: UUID, _ turn: SignInTurn) async throws -> SignInOutcome {
        let signIn: AgentSignIn
        switch turn {
        case .begin(let account):
            signIn = AgentSignIn(page: TabSignIn(tabID: tabID, bridge: self), account: account)
            signIns[tabID] = signIn
        case .allowed(let id):
            application.vault.allow(id)
            fallthrough
        case .personDone:
            guard let begun = signIns[tabID] else { throw BrowserBridgeError.tabNotFound(tabID) }
            signIn = begun
            // What the person just did there was asked of them, so it interrupts nothing.
            lastMoved[tabID] = nil
        }
        try await takeTurn(on: page(tabID), tabID: tabID)
        defer {
            endTurn(tabID)
            forget(tabID)
        }
        let outcome = try await signIn.run()
        if case .signedIn = outcome { signIns[tabID] = nil }
        return outcome
    }

    /// Whether the page still waits for what the person was asked for. Nil while it doesn't say.
    func isWaiting(for need: SignInNeed, tabID: UUID) async -> Bool? {
        guard let look = try? await TabSignIn(tabID: tabID, bridge: self).look() else { return nil }
        return switch need {
        case .check: look.shows(.check)
        case .code: look.shows(.code)
        case .account, .consent, .page: look.isUnfinished
        }
    }

    /// The saved way in to the site of a page nobody is signed in on, in a few words, or nil.
    func signInHint(tabID: UUID) async -> String? {
        guard !browser.isPrivateBrowsing else { return nil }
        let page = TabSignIn(tabID: tabID, bridge: self)
        var look = try? await page.look()
        // A page that just came says nothing for a moment.
        for _ in 0..<5 where look == nil {
            try? await Task.sleep(for: .milliseconds(100))
            look = try? await page.look()
        }
        guard let look, look.isUnfinished, !look.isAtProvider,
            let ways = try? await savedSignIns(at: look.url, named: nil)
        else { return nil }
        return ways.first?.way.hint
    }

    func savedSignIns(at url: URL, named account: String?) async throws -> [SavedSignIn] {
        try await application.vault.signIns(toSiteOf: url, named: account, asker: vaultAsker, browser: browser)
    }
}

/// A tab an agent signs in on, with the window it opens at a provider.
@MainActor
private final class TabSignIn: AgentSignInPage {
    // MARK: - Variables

    private let tabID: UUID
    private let bridge: OhmOhmBrowserBridge

    // MARK: - Initializers

    init(tabID: UUID, bridge: OhmOhmBrowserBridge) {
        self.tabID = tabID
        self.bridge = bridge
    }

    // MARK: - Actions - Page

    /// Where the sign-in is now: the tab, or the window it opened.
    private func page() throws -> BrowserPage {
        let page = try bridge.page(tabID)
        return page.autofill?.signIn.visitor ?? page
    }

    func look() async throws -> AgentSignIn.Look? {
        let page = try page()
        guard let url = page.live.documentURL,
            let found = try? await page.credentialMainFrameEvaluator?(
                "return globalThis.__ohmCredentialBridge?.signInStep() ?? null;", [:]) as? [String: Bool]
        else { return nil }
        return AgentSignIn.Look(
            url: url, isAtProvider: page.corePage.signInStage == .away,
            parts: Set(found.compactMap { $0.value ? AgentSignIn.Look.Part(rawValue: $0.key) : nil }))
    }

    func press(_ button: AgentSignInButton) async -> Bool {
        guard let page = try? page() else { return false }
        return await page.whileAgentActs { await page.autofill?.signIn.press(button.rawValue) == true }
    }

    // MARK: - Actions - Saved sign-ins

    func ways(at url: URL, named account: String?) async throws -> [SavedSignIn] {
        try await bridge.savedSignIns(at: url, named: account)
    }

    func asksFirst(for way: SavedSignIn) -> Bool {
        bridge.application.vault.asksFirst(for: way, asker: bridge.vaultAsker)
    }

    func offers(_ way: SavedSignIn, on look: AgentSignIn.Look) async -> Bool {
        guard way.fits(look.url) else { return false }
        switch way {
        case .login(let login):
            return look.shows(.code) ? await bridge.makesCodes(login.id) : look.takesText
        case .passkey: return look.shows(.passkey)
        case .provider(let login): return await (try? page())?.autofill?.signIn.offers(login) == true
        }
    }

    func use(_ way: SavedSignIn, on look: AgentSignIn.Look) async throws -> Bool {
        let target = try target(on: look)
        switch way {
        case .login(let login):
            if look.shows(.username) || look.shows(.password) {
                guard try await bridge.fillLogin(login.id, into: target) else { return false }
            }
            guard look.shows(.code) else { return await press(.submit) }
            guard try await bridge.fillCode(login.id, into: target) else { return false }
            // Many sites go on by themselves once the last digit is in.
            _ = await press(.submit)
            return true
        case .passkey(let passkey):
            try await bridge.armPasskey(passkey.id, on: target)
            return await press(.passkey)
        case .provider(let login):
            try await bridge.allowAccount(login.id, on: target)
            return await target.page.whileAgentActs { await target.page.autofill?.signIn.go(on: login) == true }
        }
    }

    /// The page as `look` saw it. One that moved on since is looked at again.
    private func target(on look: AgentSignIn.Look) throws -> OhmOhmBrowserBridge.VaultTarget {
        let target = try bridge.committedVaultTarget(tabID: tabID, in: page())
        guard target.url.host() == look.url.host() else {
            throw OhmVaultError.originMismatch(
                tabOrigin: target.origin, expectedOrigin: look.url.host() ?? "")
        }
        return target
    }
}
