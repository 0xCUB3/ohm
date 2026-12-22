import AppKit
import OhmCore

// MARK: - Actions - Offering

extension BrowserPageAutofill {
    /// What the field that made `request` offers from the page's Space: its
    /// verification codes for a field that takes one, a strong password for a
    /// new one, and otherwise its passkeys and passwords for the site.
    func loadChoices(for request: BrowserCredentialFillRequest, from browser: BrowserStore) async -> [AutofillChoice] {
        if request.codeFields != nil { return await codes(for: request, from: browser) }
        guard request.passwordKind == .current else {
            return [passwordsCommand(isAlone: true), strongPasswordCommand()]
        }
        let accounts = await passkeys(for: request) + passwords(for: request, from: browser)
        return accounts + [passwordsCommand(isAlone: accounts.isEmpty)]
    }

    private func passwords(
        for request: BrowserCredentialFillRequest, from browser: BrowserStore
    ) async -> [AutofillChoice] {
        logins(await suggestions(for: request, from: browser), first: request).map { login in
            AutofillChoice(
                id: login.id.uuidString,
                title: login.username.nilIfEmpty ?? login.displayName ?? login.origin.host,
                detail: describe(
                    String(localized: "Password for this website"), savedFor: login, on: request),
                icon: siteIcon, opensMenu: true
            ) { [weak self] in try await self?.fill(login.id, for: $0) }
        }
    }

    private func codes(
        for request: BrowserCredentialFillRequest, from browser: BrowserStore
    ) async -> [AutofillChoice] {
        let logins = await suggestions(for: request, from: browser)
        guard !logins.isEmpty, let page,
            let extras = try? await browser.savedCredentialInventory(in: page.spaceID).extras
        else { return [] }
        return logins.filter { extras[$0.id]?.hasCode == true }.map { login in
            AutofillChoice(
                id: login.id.uuidString,
                title: login.username.nilIfEmpty ?? login.displayName ?? login.origin.host,
                detail: describe(
                    String(localized: "Verification code for this website"), savedFor: login, on: request),
                icon: siteIcon, opensMenu: true
            ) { [weak self] in try await self?.fillCode(of: login.id, for: $0) }
        }
    }

    private func suggestions(
        for request: BrowserCredentialFillRequest, from browser: BrowserStore
    ) async -> [CredentialDescriptor] {
        guard let page else { return [] }
        return (try? await browser.credentialSuggestions(for: request.origin, in: page.spaceID)) ?? []
    }

    /// `logins` with the one the person chose on the step before this one
    /// first, or the one whose username the page already holds.
    private func logins(
        _ logins: [CredentialDescriptor], first request: BrowserCredentialFillRequest
    ) -> [CredentialDescriptor] {
        let first =
            logins.firstIndex { $0.id == request.chosenCredentialID }
            ?? logins.firstIndex { login in
                request.usernameHint.map { login.username.caseInsensitiveCompare($0) == .orderedSame } ?? false
            }
        guard let first else { return logins }
        return [logins[first]] + logins.enumerated().filter { $0.offset != first }.map(\.element)
    }

    /// `description`, or the site a login came from when it was saved for
    /// another of its sites or the field is in another site's frame.
    private func describe(
        _ description: String, savedFor login: CredentialDescriptor, on request: BrowserCredentialFillRequest
    ) -> String {
        login.origin.host == request.origin.host && !request.isCrossOriginFrame
            ? description : String(localized: "From \(login.origin.host)")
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
    /// Fills the saved login `id`, once the person proved who they are where
    /// Safari asks. The vault is asked again for the site and the Space, so a
    /// login that no longer matches never fills.
    private func fill(_ id: UUID, for request: BrowserCredentialFillRequest) async throws {
        let (live, browser) = try await proven(request)
        guard let page,
            try await browser.credentialSuggestions(for: live.origin, in: page.spaceID).contains(where: { $0.id == id }
            ),
            let credential = try await browser.credential(id: id, in: page.spaceID),
            store(offering: live) === browser
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        if live.fields.password != nil { keepFromAgents(credential.password) }
        try await page.fillCredential(
            credential, for: live.id,
            vaults: try browser.credentialAccess(.fill, in: page.spaceID, origin: live.origin).vaults)
    }

    /// Fills the code the login `id` makes now.
    private func fillCode(of id: UUID, for request: BrowserCredentialFillRequest) async throws {
        let (live, browser) = try await proven(request)
        guard let page, let fields = live.codeFields,
            try await browser.credentialSuggestions(for: live.origin, in: page.spaceID).contains(where: { $0.id == id }
            ),
            let link = try await browser.credentialExtras(id: id, in: page.spaceID)?.codeLink,
            let setup = try browser.core.query(ParseCodeSetup(text: link)).setup,
            store(offering: live) === browser
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        let code = try browser.core.query(OneTimeCode(setup: setup, now: Date.now.timeIntervalSince1970)).code
        keepFromAgents(code)
        try await page.fillCode(
            try browser.core.query(SpreadOneTimeCode(fields: fields, code: code)).entries, for: live.id)
    }

    /// The live request for `request`'s form and the store that fills it,
    /// after the person proved who they are.
    private func proven(
        _ request: BrowserCredentialFillRequest
    ) async throws -> (BrowserCredentialFillRequest, BrowserStore) {
        let live = try await liveRequest(
            after: request, formID: page?.credentialState.fillTarget(for: request.id)?.formID,
            asking: String(localized: "fill your sign-in for \(request.origin.host)"), with: authenticator)
        guard let browser = store(offering: live) else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        return (live, browser)
    }

    /// Makes a password to the site's rules, saves it, then fills it into the
    /// form's new password fields. It is saved first, so no form ever holds a
    /// password the person can't find again. Asking twice for one form
    /// replaces the first.
    private func fillStrongPassword(for request: BrowserCredentialFillRequest) async throws {
        guard let page, let browser = store(offering: request), let url = URL(string: request.origin.description)
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        let recipe = try browser.core.query(StrongPassword(requirements: request.requirements, style: .grouped))
        guard let password = recipe.drawPassword() else { throw BrowserCredentialFillError.formChanged }
        let earlier = strongPassword.flatMap { $0.login.origins.contains(request.origin) ? $0.login : nil }
        let username = await page.credentialFormUsername(for: request.id) ?? ""
        let login = try await browser.saveCredential(
            username: username, password: password, for: url, in: page.spaceID, replacing: earlier)
        strongPassword = AutofillStrongPassword(login: login, password: password)
        keepFromAgents(password)
        try await page.fillGeneratedPassword(password, for: request.id)
    }
}
