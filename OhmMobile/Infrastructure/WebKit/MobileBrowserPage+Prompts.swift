import UIKit

/// The questions the core asks about the page, shown as alerts over the
/// window, with the person's answers sent back to the core.
extension MobileBrowserPage: BrowserPromptPresenting {
    // MARK: - Actions - Prompts

    func ask(_ asked: ScriptDialogAsked, dismissal: BrowserPromptDismissal) {
        let question = asked.question
        let request = URLRequest(url: URL(string: question.sourceURL) ?? webView.url ?? URL(fileURLWithPath: "/"))
        let corePage = corePage
        let promptID = asked.promptID
        let reply: @MainActor @Sendable (Bool, String?) -> Void = { accepted, text in
            corePage.answer(AnswerScriptDialog(promptID: promptID, accepted: accepted, text: text))
        }
        question.kind.present(
            question, request: request, display: corePage.scriptDialogDisplay(for: promptID),
            dismissal: dismissal, on: self, reply: reply)
    }

    func presentHTTPAuthenticationPrompt(
        _ prompt: BrowserHTTPAuthenticationPrompt,
        dismissal: BrowserPromptDismissal
    ) async -> BrowserHTTPAuthenticationPromptResponse? {
        await MobileBrowserDialogPresenter.presentHTTPAuthentication(
            prompt: prompt, spaceName: spaceName, dismissal: dismissal)
    }
}

/// Each kind of script dialog, shown as an alert over the window. A page
/// asking before it unloads is a confirmation like any other.
extension MobileBrowserPage: BrowserScriptDialogPresenting {
    private typealias Choice = MobileBrowserDialogPresenter.Choice<(accepted: Bool, text: String?)>

    func presentAlert(
        _ question: ScriptDialogQuestion, request: URLRequest, display: PromptDisplay?,
        dismissal: BrowserPromptDismissal, reply: @escaping Reply
    ) {
        show(question, request, display, choices: [okay(display) { _ in (true, nil) }], dismissal, reply)
    }

    func presentConfirm(
        _ question: ScriptDialogQuestion, request: URLRequest, display: PromptDisplay?,
        dismissal: BrowserPromptDismissal, reply: @escaping Reply
    ) {
        show(
            question, request, display, choices: [cancel(display), okay(display) { _ in (true, nil) }], dismissal, reply
        )
    }

    func presentPrompt(
        _ question: ScriptDialogQuestion, request: URLRequest, display: PromptDisplay?,
        dismissal: BrowserPromptDismissal, reply: @escaping Reply
    ) {
        show(
            question, request, display, fields: [{ $0.text = question.defaultText }],
            choices: [cancel(display), okay(display) { (true, $0.first) }], dismissal, reply)
    }

    func presentBeforeUnload(
        _ question: ScriptDialogQuestion, request: URLRequest, display: PromptDisplay?,
        dismissal: BrowserPromptDismissal, reply: @escaping Reply
    ) {
        presentConfirm(question, request: request, display: nil, dismissal: dismissal, reply: reply)
    }

    private func show(
        _ question: ScriptDialogQuestion, _ request: URLRequest, _ display: PromptDisplay?,
        fields: [(UITextField) -> Void] = [], choices: [Choice], _ dismissal: BrowserPromptDismissal,
        _ reply: @escaping Reply
    ) {
        MobileBrowserDialogPresenter.ask(
            display?.title ?? PromptLabel.scriptSource.formatted(Self.sourceLabel(for: request)),
            message: question.message, fields: fields, choices: choices,
            // An alert says nothing the page has to hear, so it counts as read.
            otherwise: (choices.count == 1, nil), dismissal: dismissal
        ) { reply($0.accepted, $0.text) }
    }

    private func cancel(_ display: PromptDisplay?) -> Choice {
        Choice(
            title: display?.actions.first(where: \.answersEscape)?.title ?? String(localized: PromptLabel.cancel.text),
            style: .cancel
        ) { _ in (false, nil) }
    }

    private func okay(
        _ display: PromptDisplay?, answer: @escaping @MainActor ([String]) -> (accepted: Bool, text: String?)
    ) -> Choice {
        Choice(
            title: display?.actions.first(where: \.isDefault)?.title ?? String(localized: PromptLabel.okay.text),
            answer: answer)
    }

    /// The page's server as a dialog names it, which the core formats: its
    /// host, with the port only when it is not the scheme's default.
    private static func sourceLabel(for request: URLRequest) -> String {
        guard let url = request.url, let host = url.host(), !host.isEmpty else { return ProductIdentity.name }
        guard let port = url.port else { return host }
        return AuthenticationSource.label(
            host: host, port: port, scheme: url.scheme, emptyHostLabel: ProductIdentity.name)
    }
}
