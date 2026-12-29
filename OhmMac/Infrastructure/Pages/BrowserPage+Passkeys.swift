import AppKit

/// What a page's passkey requests need to know of a page on the Mac.
extension BrowserPage {
    /// Opens where passkeys are imported, for a page's Space.
    static var importPasskeys: (@MainActor (BrowserPage) -> Void)?

    /// Whether the system gives Ohm its passkeys, which takes a capability
    /// Apple grants a browser. Without it WebKit turns every request down at
    /// once, a security key's too.
    static var systemAnswersPasskeys: @MainActor () -> Bool = BrowserPasskeyAccessSystem.hasManagedCapability

    var passkeySuggestions: (any PageAutofilling)? { autofill }
    var isShownByWebKit: Bool { webKitAdapter != nil }

    /// Whether an agent works in the page's tab, whose policy then decides
    /// over what the page is signed in with. An agent's input counts for the
    /// document it reached and the one it opened, since a page asks for its
    /// passkey a moment after the click.
    var isUsedByAgent: Bool {
        if let agentDocument, committedNavigationCount <= agentDocument + 1 { return true }
        guard let tabID = navigationContext?.tabID else { return credentialSession.isAgentActing }
        return credentialSession.isAgentActing
            || OhmAgentVaultController.active?.hasCustomEvaluationConflict(
                forTab: tabID, documentToken: committedNavigationCount) == true
    }

    /// Marks trusted input from the person (local or a granted control session). Ignored while an agent acts.
    func notePersonInput() {
        guard !credentialSession.isAgentActing else { return }
        agentDocument = nil
    }

    /// Whether the person looks at the page locally or through a granted control session.
    var isSeen: Bool {
        isWatchedRemotely
            || (nativeView.window.map { $0.isVisible && !$0.isMiniaturized } == true
                && !nativeView.isHiddenOrHasHiddenAncestor)
    }

    func runInPage(_ script: String) async {
        _ = await enginePage.evaluate(script, in: .page, timeout: .seconds(5))
    }

    func choosePasskey(
        among accounts: [PasskeyAccount], for site: String, dismissal: BrowserPromptDismissal
    ) async -> UUID? {
        guard let window = nativeView.window else { return nil }
        return await dialogPresenter.presentPasskeyChoice(accounts, site: site, on: window, dismissal: dismissal)
    }

    func explain(_ refusal: PasskeyRefusal, to site: String) async {
        if let window = nativeView.window, window.isVisible && !window.isMiniaturized {
            if await dialogPresenter.presentPasskeyRefusal(refusal, site: site, on: window) {
                Self.importPasskeys?(self)
            }
            return
        }
        BrowserNoticeCenter.shared.post(.info("\(refusal.title(site)) \(refusal.message)"))
    }
}
