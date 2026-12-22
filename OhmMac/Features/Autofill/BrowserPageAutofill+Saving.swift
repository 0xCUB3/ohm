import AppKit

// MARK: - Actions - Saving

extension BrowserPageAutofill {
    /// Asks whether to save the password the page just signed in with, or to
    /// update the one saved, as a sheet on the page's window. A password that
    /// is saved already asks nothing, and neither does one Ohm made.
    func offerSaving(_ submitted: BrowserCredentialSaveCandidate) async {
        guard let page else { return }
        defer { if page.credentialSaveCandidate?.id == submitted.id { page.dismissCredentialSaveCandidate() } }
        guard let browser = page.linkDestinationHost.browser ?? page.host?.browser, !page.isSpaceLockedForVault,
            browser.offersToSaveCredentials(for: submitted.origin, in: page.spaceID)
        else { return }
        if await keepsStrongPassword(submitted, in: browser) { return }
        var candidate = submitted
        if candidate.needsAccount {
            guard let account = try? await browser.accountHoldingCurrentPassword(of: candidate, in: page.spaceID)
            else { return }
            candidate = candidate.naming(account)
        }
        guard let plan = try? await browser.credentialSavePlan(for: candidate, in: page.spaceID),
            let window = page.nativeView.window, window.attachedSheet == nil
        else { return }
        let alert = NSAlert()
        let site = candidate.origin.host
        switch plan.promptPhase {
        case .create:
            alert.messageText = String(localized: "Do you want to save your password for “\(site)”?")
            alert.informativeText = String(
                localized: "Your passwords can be securely stored in Ohm and filled automatically when you sign in.")
            alert.addButton(withTitle: String(localized: "Save Password"))
        case .update:
            alert.messageText = String(
                localized: "Do you want to update the password saved for “\(candidate.username)” on “\(site)”?")
            alert.addButton(withTitle: String(localized: "Update Password"))
        default: return
        }
        alert.addButton(withTitle: String(localized: "Not Now")).keyEquivalent = "\u{1b}"
        if plan.promptPhase == .create { alert.addButton(withTitle: String(localized: "Never for This Website")) }
        let answer = await alert.beginSheetModal(for: window)
        if answer == .alertThirdButtonReturn {
            browser.neverSaveCredentials(for: candidate.origin, in: page.spaceID)
        }
        guard answer == .alertFirstButtonReturn, !page.isSpaceLockedForVault else { return }
        do {
            // The person may take longer to answer than a submission lasts.
            _ = try await browser.commitCredentialSave(candidate.reoffered(at: .now), in: page.spaceID)
        } catch {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Couldn’t save the password."), systemImage: "key.fill"))
        }
    }
}
