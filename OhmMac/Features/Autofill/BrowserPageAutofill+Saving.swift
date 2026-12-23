import AppKit

// MARK: - Actions - Saving

extension BrowserPageAutofill {
    func store(saving candidate: BrowserCredentialSaveCandidate) -> BrowserStore? {
        store(savingFor: candidate.origin)
    }

    func store(savingFor site: CredentialOrigin) -> BrowserStore? {
        guard let page, let browser = page.linkDestinationHost.browser ?? page.host?.browser,
            !page.isSpaceLockedForVault, browser.offersToSaveCredentials(for: site, in: page.spaceID)
        else { return nil }
        return browser
    }

    /// Asks as a sheet on the page's window, unless it shows one already.
    func askToSave(
        _ question: SavePasswordQuestion, answer: @escaping @MainActor (SavePasswordQuestion.Answer) -> Void
    ) {
        guard let window = page?.nativeView.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message ?? ""
        alert.addButton(withTitle: question.saveTitle)
        alert.addButton(withTitle: String(localized: "Not Now")).keyEquivalent = "\u{1b}"
        if question.offersNever { alert.addButton(withTitle: String(localized: "Never for This Website")) }
        alert.beginSheetModal(for: window) { response in
            let answers: [NSApplication.ModalResponse: SavePasswordQuestion.Answer] = [
                .alertFirstButtonReturn: .save, .alertThirdButtonReturn: .never,
            ]
            answer(answers[response] ?? .notNow)
        }
    }
}
