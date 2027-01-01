import WebKit

/// What a page's passkey requests need to know of a page on iPhone and iPad.
extension MobileBrowserPage {
    /// Whether the system gives Ohm its passkeys, Ohm's own among them, which
    /// takes a capability Apple grants a browser. Until then WebKit turns every
    /// request down, and Ohm answers with what it keeps.
    static var systemAnswersPasskeys: @MainActor () -> Bool = BrowserPasskeyAccessSystem.hasManagedCapability

    var passkeySuggestions: (any PageAutofilling)? { autofill }
    var isShownByWebKit: Bool { true }
    /// No agent reads a page on iPhone or iPad.
    var isUsedByAgent: Bool { false }
    var isPrivateBrowsing: Bool { (linkDestinationHost.browser ?? host?.browser)?.isPrivateBrowsing ?? true }
    /// Whether the person looks at the page.
    var isSeen: Bool { webView.window != nil && !webView.isHidden }

    func runInPage(_ script: String) async {
        _ = try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    func choosePasskey(
        among accounts: [PasskeyAccount], for site: String, dismissal: BrowserPromptDismissal
    ) async -> UUID? {
        guard let window = webView.window else { return nil }
        let titles = accounts.map(\.title)
        var choices = accounts.map { account in
            // An alert's buttons hold one line, so what tells accounts apart joins it only where the name doesn't.
            let isAlone = titles.count { $0 == account.title } == 1
            return MobileBrowserDialogPresenter.Choice<UUID?>(
                title: isAlone ? account.title : "\(account.title) (\(account.detail))"
            ) { _ in account.id }
        }
        choices.append(.init(title: String(localized: PromptLabel.cancel.text), style: .cancel) { _ in nil })
        return await MobileBrowserDialogPresenter.ask(
            String(localized: "Choose a Passkey for “\(site)”"), message: "", choices: choices, otherwise: nil,
            dismissal: dismissal, in: window)
    }

    func explain(
        _ refusal: PasskeyRefusal, to site: String, in document: Int, dismissal: BrowserPromptDismissal
    ) async {
        var choices = [
            MobileBrowserDialogPresenter.Choice(title: String(localized: PromptLabel.cancel.text), style: .cancel) {
                _ in false
            }
        ]
        if refusal.offersImport {
            choices.append(.init(title: String(localized: "Import Passkey…")) { _ in true })
        }
        let imports = await MobileBrowserDialogPresenter.ask(
            refusal.title(site), message: refusal.message, choices: choices, otherwise: false,
            dismissal: dismissal)
        if imports, takesPasskeyAnswers(for: document) { host?.openPasswords?() }
    }
}
