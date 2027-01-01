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

    /// Whether the page can go on in Chromium, whose own passkey sheet reaches phones and security keys without the
    /// capability WebKit needs. A popup that reports to the page that opened it would lose that page.
    private func canMoveForPasskeys() async -> Bool {
        let engines = downloadCenter.core.state.engines?.engines ?? []
        guard isShownByWebKit, engines.contains(where: { $0.kind == .chromium }) else { return false }
        let answer = await enginePage.evaluate("return window.opener === null", in: .agent, timeout: .seconds(1))
        return answer?.json == "true"
    }

    func explain(
        _ refusal: PasskeyRefusal, to site: String, in document: Int, dismissal: BrowserPromptDismissal
    ) async {
        if let window = nativeView.window, window.isVisible && !window.isMiniaturized {
            var (message, remedies) = (refusal.message, [PasskeyRemedy]())
            if refusal.isAnsweredElsewhere, await canMoveForPasskeys() {
                message += "\n\n"
                message += String(
                    localized:
                        "For a passkey on your phone or a security key, Ohm reloads the page in Chromium, where you sign in again."
                )
                remedies.append(
                    PasskeyRemedy(title: String(localized: "Use Phone or Security Key…")) { [weak self] in
                        Task { await self?.move(to: .chromium, from: document) }
                    })
            }
            if refusal.offersImport {
                remedies.append(
                    PasskeyRemedy(title: String(localized: "Import Passkey…")) { [weak self] in
                        if let self { Self.importPasskeys?(self) }
                    })
            }
            let remedy = await dialogPresenter.presentPasskeyRefusal(
                refusal, site: site, message: message, remedies: remedies, on: window, dismissal: dismissal)
            // The page can change between the person's choice and its question closing.
            if takesPasskeyAnswers(for: document) { remedy?.take() }
            return
        }
        BrowserNoticeCenter.shared.post(.info("\(refusal.title(site)) \(refusal.message)"))
    }
}
