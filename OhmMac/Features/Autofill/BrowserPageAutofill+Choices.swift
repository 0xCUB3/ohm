import AppKit
import OhmCore

// MARK: - Actions - Offering

extension BrowserPageAutofill {
    /// What the field that made `request` offers from the page's Space: its
    /// verification codes for a field that takes one, a strong password for a
    /// new one, and otherwise its passkeys and passwords for the site.
    func loadChoices(for request: BrowserCredentialFillRequest, from browser: BrowserStore) async -> [AutofillChoice] {
        if request.codeFields != nil {
            return await codeAccounts(for: request, from: browser).map { choice(of: $0, on: request) }
        }
        guard request.passwordKind == .current else {
            return [passwordsCommand(isAlone: true), strongPasswordCommand()]
        }
        let accounts = await accounts(for: request, from: browser).map { choice(of: $0, on: request) }
        return accounts + [passwordsCommand(isAlone: accounts.isEmpty)]
    }

    /// Every login the page's Space keeps for the site, and every passkey the
    /// page asked for, best match first.
    private func accounts(
        for request: BrowserCredentialFillRequest, from browser: BrowserStore
    ) async -> [AutofillAccount] {
        let logins =
            await logins(for: request, from: browser) + providerSignIns(for: request, from: browser)
        return AutofillAccount.ranked(
            await passkeys(for: request).map(AutofillAccount.init) + logins.map { AutofillAccount($0) }, for: request)
    }

    /// The row for `account`. It names the site a login came from when it was
    /// saved for another of its sites, or the field is in another site's
    /// frame.
    private func choice(of account: AutofillAccount, on request: BrowserCredentialFillRequest) -> AutofillChoice {
        let isFromHere =
            account.mark == .passkey || account.mark == .provider
            || (account.host == request.origin.host && !request.isCrossOriginFrame)
        return AutofillChoice(
            id: account.id.uuidString, title: account.title, mark: account.mark,
            kind: account.detail, site: isFromHere ? nil : account.host, icon: siteIcon, opensMenu: true
        ) { [weak self] request in
            guard let self else { return }
            try await account.mark.use(self, account.id, request)
        }
    }

    private func passwordsCommand(isAlone: Bool) -> AutofillChoice {
        AutofillChoice(
            id: "passwords", title: isAlone ? String(localized: "Passwords…") : String(localized: "Other Passwords…")
        ) { [weak self] _ in
            guard let page = self?.page else { return }
            Self.openPasswords?(page)
        }
    }

    private func strongPasswordCommand() -> AutofillChoice {
        AutofillChoice(id: "strong", title: String(localized: "Suggest New Password"), opensMenu: true) {
            [weak self] in try await self?.fillStrongPassword(for: $0)
        }
    }

    /// The page's own icon, already loaded for its tab.
    var siteIcon: NSImage? { page?.faviconData.flatMap(NSImage.init(data:)) }
}

// MARK: - Actions - Filling

extension BrowserPageAutofill {
    /// The live request for `request`'s form, once the person proved who they
    /// are where Safari asks.
    func proven(_ request: BrowserCredentialFillRequest) async throws -> BrowserCredentialFillRequest {
        try await liveRequest(
            after: request, formID: page?.credentialState.fillTarget(for: request.id)?.formID,
            asking: String(localized: "fill your sign-in for \(request.origin.host)"), with: authenticator)
    }
}
