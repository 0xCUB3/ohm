import Foundation

/// What the person is asked after a page signed in with a password that is
/// not saved, or not the one saved.
@MainActor
struct SavePasswordQuestion {
    // MARK: - Types

    enum Answer {
        case save
        case saveAs(String)
        case notNow
        case never
    }

    // MARK: - Variables

    let title: String
    var message: String?
    let saveTitle: String
    /// Whether the person may ask never to be asked on the site again.
    var offersNever = false
    /// Whether the sheet offers a field for a username when the form named none.
    var allowsEditingUsername = false
    /// Asks from the start, by every rule again, for a question that had to
    /// wait before it could show.
    var askAgain: (@MainActor () async -> Void)?

    // MARK: - Initializers

    /// The question `plan` asks about `candidate`, or nil when it is saved
    /// already.
    init?(_ plan: BrowserCredentialSavePlan, for candidate: BrowserCredentialSaveCandidate) {
        let site = candidate.origin.host
        switch plan.kind {
        case .create:
            title = String(localized: "Do you want to save your password for “\(site)”?")
            let username = candidate.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let account =
                username.isEmpty ? String(localized: "No username") : String(localized: "Username: \(username)")
            let promise = String(
                localized: "Your passwords can be securely stored in Ohm and filled automatically when you sign in.")
            message = "\(account)\n\n\(promise)"
            saveTitle = String(localized: "Save Password")
            offersNever = true
            allowsEditingUsername = username.isEmpty
        case .update:
            title = String(
                localized: "Do you want to update the password saved for “\(candidate.username)” on “\(site)”?")
            saveTitle = String(localized: "Update Password")
        case .alreadyStored: return nil
        }
    }
}

// MARK: - Actions - Saving

extension PageAutofilling {
    /// Asks whether to save the password the page just signed in with, or to
    /// update the one saved. A password that is saved already asks nothing,
    /// and neither does one Ohm made.
    func offerSaving(_ submitted: BrowserCredentialSaveCandidate) async {
        guard let page else { return }
        defer {
            if page.credentialState.saveCandidate?.id == submitted.id { page.credentialState.dismissSaveCandidate() }
        }
        guard let browser = store(saving: submitted) else { return }
        if await keepsStrongPassword(submitted, in: browser) { return }
        var candidate = submitted
        if candidate.needsAccount,
            let account = try? await browser.accountHoldingCurrentPassword(of: candidate, in: page.spaceID)
        {
            candidate = candidate.naming(account)
        }
        if candidate.username.isEmpty {
            let matching = (try? await browser.credentialVault.descriptors(matching: candidate.origin)) ?? []
            if matching.count == 1 {
                candidate = candidate.naming(matching[0])
            } else {
                for descriptor in matching {
                    if (try? await browser.credentialVault.credential(id: descriptor.id))?.password
                        == candidate.password
                    {
                        return
                    }
                }
            }
        }
        guard let plan = try? await browser.credentialSavePlan(for: candidate, in: page.spaceID),
            var question = SavePasswordQuestion(plan, for: candidate), store(saving: candidate) === browser
        else { return }
        let asked = candidate
        // Waiting may take longer than a submission lasts.
        question.askAgain = { [weak self] in await self?.offerSaving(asked.reoffered(at: .now)) }
        askToSave(question) { [weak self] answer in Task { await self?.finish(asked, with: answer, in: browser) } }
    }

    /// The rules are asked again before a password is kept, since the Space
    /// may have locked meanwhile.
    private func finish(
        _ candidate: BrowserCredentialSaveCandidate, with answer: SavePasswordQuestion.Answer, in browser: BrowserStore
    ) async {
        let toSave: BrowserCredentialSaveCandidate
        switch answer {
        case .notNow: return
        case .never:
            guard let page else { return }
            return browser.neverSaveCredentials(for: candidate.origin, in: page.spaceID)
        case .save:
            toSave = candidate
        case .saveAs(let raw):
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            toSave = name.isEmpty ? candidate : candidate.withUsername(name)
        }
        guard let page, store(saving: toSave) === browser else { return }
        do {
            // The person may take longer to answer than a submission lasts.
            try await browser.commitCredentialSave(toSave.reoffered(at: .now), in: page.spaceID)
        } catch {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Couldn’t save the password."), systemImage: "key.fill"))
        }
    }
}
