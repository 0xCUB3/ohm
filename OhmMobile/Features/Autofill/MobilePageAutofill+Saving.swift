import UIKit

// MARK: - Actions - Saving

extension MobilePageAutofill {
    /// Nil when another site's frame sent it, the window is private, the Space
    /// is locked or keeps no passwords, or the person asked never to save for
    /// the site.
    func store(saving candidate: BrowserCredentialSaveCandidate) -> BrowserStore? {
        candidate.isCrossOriginFrame || candidate.origin != candidate.topLevelOrigin
            ? nil : store(savingFor: candidate.origin)
    }

    func store(savingFor site: CredentialOrigin) -> BrowserStore? {
        guard let page, let browser = openStore, browser.offersToSaveCredentials(for: site, in: page.spaceID)
        else { return nil }
        return browser
    }

    func askToSave(
        _ question: SavePasswordQuestion, answer: @escaping @MainActor (SavePasswordQuestion.Answer) -> Void
    ) {
        if let answersInPlace { return answersInPlace(question, answer) }
        guard page?.webView.window != nil else { return }
        let alert = UIAlertController(title: question.title, message: question.message, preferredStyle: .alert)
        if question.allowsEditingUsername {
            alert.addTextField { $0.placeholder = String(localized: "Username") }
        }
        let save = UIAlertAction(title: question.saveTitle, style: .default) { _ in
            answer(question.allowsEditingUsername ? .saveAs(alert.textFields?.first?.text ?? "") : .save)
        }
        alert.addAction(save)
        if question.offersNever {
            alert.addAction(
                UIAlertAction(title: String(localized: "Never for This Website"), style: .default) { _ in
                    answer(.never)
                })
        }
        alert.addAction(UIAlertAction(title: String(localized: "Not Now"), style: .cancel) { _ in answer(.notNow) })
        alert.preferredAction = save
        MobileBrowserDialogPresenter.present(alert)
    }
}
