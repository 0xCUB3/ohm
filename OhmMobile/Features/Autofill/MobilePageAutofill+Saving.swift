import UIKit

/// What the person is asked after a page signed in with a password that is
/// not saved, or not the one saved.
struct MobileSavePasswordQuestion {
    // MARK: - Types

    enum Answer {
        case save, notNow, never
    }

    // MARK: - Variables

    let title: String
    var message: String?
    let saveTitle: String
    /// Whether the person may ask never to be asked on the site again.
    var offersNever = false
}

// MARK: - Actions - Saving

extension MobilePageAutofill {
    /// Asks whether to save the password the page just signed in with, or to
    /// update the one saved. A password that is saved already asks nothing, and
    /// neither does one Ohm made.
    func offerSaving(_ submitted: BrowserCredentialSaveCandidate) async {
        guard let page else { return }
        defer { if page.credentialSaveCandidate?.id == submitted.id { page.dismissCredentialSaveCandidate() } }
        guard let browser = store(saving: submitted) else { return }
        if let made = strongPassword, made.password == submitted.password,
            made.login.origins.contains(submitted.origin)
        {
            strongPassword = nil
            return await name(made.login, as: submitted.username, in: browser)
        }
        var candidate = submitted
        if candidate.needsAccount {
            guard let account = try? await browser.accountHoldingCurrentPassword(of: candidate, in: page.spaceID)
            else { return }
            candidate = candidate.naming(account)
        }
        guard let plan = try? await browser.credentialSavePlan(for: candidate, in: page.spaceID),
            let question = Self.question(plan.promptPhase, for: candidate), store(saving: candidate) != nil
        else { return }
        let asked = candidate
        askToSave(question) { [weak self] answer in Task { await self?.finish(asked, with: answer) } }
    }

    /// Gives a password Ohm made the username its form was sent with, which
    /// the form may not have held when the password was made.
    private func name(_ login: CredentialDescriptor, as username: String, in browser: BrowserStore) async {
        guard let page, !username.isEmpty, login.username != username else { return }
        _ = try? await browser.editCredential(
            id: login.id, in: page.spaceID,
            edit: BrowserCredentialEdit(
                title: login.displayName ?? "", username: username, sites: login.sites, password: nil, extras: nil))
    }

    /// The store that may keep `candidate` now, or nil when none may: another
    /// site's frame sent it, the window is private, the Space is locked or
    /// keeps no passwords, or the person asked never to save for the site.
    func store(saving candidate: BrowserCredentialSaveCandidate) -> BrowserStore? {
        guard !candidate.isCrossOriginFrame, candidate.origin == candidate.topLevelOrigin, let page,
            let browser = openStore, browser.offersToSaveCredentials(for: candidate.origin, in: page.spaceID)
        else { return nil }
        return browser
    }

    /// The rules are asked again, since the Space may have locked meanwhile.
    private func finish(
        _ candidate: BrowserCredentialSaveCandidate, with answer: MobileSavePasswordQuestion.Answer
    ) async {
        guard answer != .notNow, let page, let browser = store(saving: candidate) else { return }
        if answer == .never { return browser.neverSaveCredentials(for: candidate.origin, in: page.spaceID) }
        do {
            // The person may take longer to answer than a submission lasts.
            _ = try await browser.commitCredentialSave(candidate.reoffered(at: .now), in: page.spaceID)
        } catch {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Couldn’t save the password."), systemImage: "key.fill"))
        }
    }

    private static func question(
        _ phase: BrowserCredentialSavePromptPhase, for candidate: BrowserCredentialSaveCandidate
    ) -> MobileSavePasswordQuestion? {
        let site = candidate.origin.host
        switch phase {
        case .create:
            return MobileSavePasswordQuestion(
                title: String(localized: "Do you want to save your password for “\(site)”?"),
                message: String(
                    localized: "Your passwords can be securely stored in Ohm and filled automatically when you sign in."
                ),
                saveTitle: String(localized: "Save Password"), offersNever: true)
        case .update:
            return MobileSavePasswordQuestion(
                title: String(
                    localized: "Do you want to update the password saved for “\(candidate.username)” on “\(site)”?"),
                saveTitle: String(localized: "Update Password"))
        default: return nil
        }
    }

    /// Asks in an alert over the page. A page no window shows asks nothing.
    func present(
        _ question: MobileSavePasswordQuestion, answer: @escaping @MainActor (MobileSavePasswordQuestion.Answer) -> Void
    ) {
        guard page?.webView.window != nil else { return }
        let alert = UIAlertController(title: question.title, message: question.message, preferredStyle: .alert)
        let save = UIAlertAction(title: question.saveTitle, style: .default) { _ in answer(.save) }
        alert.addAction(save)
        if question.offersNever {
            alert.addAction(
                UIAlertAction(title: String(localized: "Never for This Website"), style: .default) { _ in
                    answer(.never)
                })
        }
        alert.addAction(UIAlertAction(title: String(localized: "Not Now"), style: .cancel) { _ in answer(.notNow) })
        alert.preferredAction = save
        MobileBrowserDialogPresenter.present(alert, fallback: {})
    }
}
