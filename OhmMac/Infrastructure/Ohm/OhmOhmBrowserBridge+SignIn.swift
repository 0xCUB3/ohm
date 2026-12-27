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
        var allowedID: UUID?
        switch turn {
        case .begin(let account):
            signIn = AgentSignIn(page: TabSignIn(tabID: tabID, bridge: self), account: account)
            signIns[tabID] = signIn
        case .allowed(let id):
            allowedID = id
            application.vault.allow(
                id, asOwner: OwnersYesCheck().stands(isPersonHere: isPersonHere, hasFullAccess: hasFullAccess))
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
        // Full Access said yes and the sign-in still asks, so only its owner's own yes will do.
        if case .asksFirst(let id, _, _) = outcome, id == allowedID { throw OhmVaultError.ownerElsewhere }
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

    /// Returns `.check` when a human-verification challenge is active on screen, without requiring vault credentials.
    func challengeNeed(tabID: UUID) async -> SignInNeed? {
        let page = TabSignIn(tabID: tabID, bridge: self)
        guard page.canLook, await page.hasHumanChallenge() else { return nil }
        return .check
    }

    func acknowledgeHumanCheckCleared(tabID: UUID) async {
        lastMoved[tabID] = nil
    }

    /// The saved way in to the site of a page nobody is signed in on, in a few words, or nil.
    func signInHint(tabID: UUID) async -> String? {
        guard !browser.isPrivateBrowsing else { return nil }
        let page = TabSignIn(tabID: tabID, bridge: self)
        guard page.canLook else { return nil }
        var look = try? await page.look()
        // Wait briefly only when an HTTP(S) page is still loading or looks like a sign-in page.
        if look == nil, page.shouldRetryLook {
            for _ in 0..<2 where look == nil && page.canLook {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return nil }
                look = try? await page.look()
            }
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

/// Whether a yes to a sign-in is its owner's, given at the linked device they follow the chat from. Full Access says
/// yes by itself, which is nobody's, so it never stands in for them where a login always asks.
struct OwnersYesCheck {
    // gdp: law Full Access is nobody's yes: hasFullAccess implies !result
    // gdp: law At this Mac the vault asks by itself: isPersonHere implies !result
    // gdp: law An answer from a linked device is its owner's: (!isPersonHere && !hasFullAccess) implies result
    func stands(isPersonHere: Bool, hasFullAccess: Bool) -> Bool {
        return !isPersonHere && !hasFullAccess
    }
}

/// A tab an agent signs in on, with the window it opens at a provider.
@MainActor
private final class TabSignIn: AgentSignInPage {
    // MARK: - Static Variables

    private static let signInURLHints = ["login", "log-in", "signin", "sign-in", "sso", "oauth"]

    // MARK: - Variables

    private let tabID: UUID
    private let bridge: OhmOhmBrowserBridge

    var canLook: Bool {
        guard let page = try? page(),
            page.credentialMainFrameEvaluator != nil,
            let url = page.live.documentURL,
            url.webScheme != nil,
            url.pathExtension.lowercased() != "pdf"
        else { return false }
        return true
    }

    var shouldRetryLook: Bool {
        guard let page = try? page(), let url = page.live.documentURL else { return false }
        if page.live.isLoading || page.live.pendingURL != nil || page.corePage.signInStage != .none { return true }
        let host = (url.host() ?? "").lowercased()
        let path = url.path().lowercased()
        return host.hasPrefix("auth.") || host.hasPrefix("accounts.") || path.contains("/auth")
            || Self.signInURLHints.contains { host.contains($0) || path.contains($0) }
    }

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

    func hasHumanChallenge() async -> Bool {
        guard let page = try? page(),
            let found = try? await page.credentialMainFrameEvaluator?(
                "return globalThis.__ohmCredentialBridge?.humanChallenge() ?? null;", [:]) as? [String: Any],
            let kind = found["kind"] as? String
        else { return false }
        return !kind.isEmpty
    }

    func press(_ button: AgentSignInButton) async -> Bool {
        guard let page = try? page() else { return false }
        return await page.whileAgentActs { await page.autofill?.signIn.press(button.rawValue) == true }
    }

    // MARK: - Actions - Saved sign-ins

    func ways(at url: URL, named account: String?) async throws -> [SavedSignIn] {
        try await bridge.savedSignIns(at: url, named: account)
    }

    func asksFirst(for way: SavedSignIn) async -> Bool {
        await bridge.application.vault.asksFirst(for: way, asker: bridge.vaultAsker)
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
