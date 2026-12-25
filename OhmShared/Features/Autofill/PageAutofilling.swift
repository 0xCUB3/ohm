import Foundation

// MARK: - Types

/// A password Ohm made for a form the person has not sent yet, with the login
/// it is already saved as.
struct AutofillStrongPassword {
    let login: CredentialDescriptor
    let password: String
}

/// A page's suggestions, which look different on a Mac than on iPhone and
/// iPad but fill what the person took in the same way.
@MainActor
protocol PageAutofilling: AnyObject {
    var page: BrowserPlatformPage? { get }
    /// The strong password the page's form holds until it is sent.
    var strongPassword: AutofillStrongPassword? { get set }
    /// The page's sign-in that waits for a passkey from the suggestions.
    var passkeyRequest: PasskeyChoiceRequest? { get set }
    /// Asks who the person is before a saved password or code fills, where Safari does.
    var authenticator: any BrowserDeviceAuthenticating { get }
    /// Verifies the person before a passkey signs, as every passkey asks.
    var passkeyAuthenticator: any BrowserDeviceAuthenticating { get }

    /// The store whose passwords `request` may be offered now, or nil when
    /// none may.
    func store(offering request: BrowserCredentialFillRequest) -> BrowserStore?
    /// Follows the page's sign-ins with accounts from elsewhere.
    var signIn: PageSignIn { get }
    /// The store that may keep a login for `site` now, or nil when none may.
    func store(savingFor site: CredentialOrigin) -> BrowserStore?
    /// The store that may keep `candidate` now, or nil when none may.
    func store(saving candidate: BrowserCredentialSaveCandidate) -> BrowserStore?
    /// Asks the person whether to save, over the page. A page no window shows
    /// asks nothing.
    func askToSave(
        _ question: SavePasswordQuestion, answer: @escaping @MainActor (SavePasswordQuestion.Answer) -> Void)
    /// Hides `secret`, which is about to fill the page, from the agents that
    /// may read it.
    func keepFromAgents(_ secret: String)
}

// MARK: - Actions - Logins & Codes

extension PageAutofilling {
    /// The logins the page's Space keeps for the site that asks.
    func logins(
        for request: BrowserCredentialFillRequest, from browser: BrowserStore
    ) async -> [CredentialDescriptor] {
        guard let page else { return [] }
        return (try? await browser.credentialSuggestions(for: request.origin, in: page.spaceID)) ?? []
    }

    /// The accounts from elsewhere that sign in to the site that asks.
    func providerSignIns(
        for request: BrowserCredentialFillRequest, from browser: BrowserStore
    ) async -> [CredentialDescriptor] {
        guard let page else { return [] }
        return (try? await browser.providerSignIns(for: request.origin, in: page.spaceID)) ?? []
    }

    /// Signs in to the site with the account from elsewhere `id` names.
    func signIn(with id: UUID, for request: BrowserCredentialFillRequest) async throws {
        guard let page, let browser = store(offering: request),
            let login = await providerSignIns(for: request, from: browser).first(where: { $0.id == id })
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        guard await signIn.go(on: login) else { throw BrowserCredentialFillError.formChanged }
        page.credentialState.dismissFillRequest()
    }

    /// The logins for the site that make verification codes, best first.
    func codeAccounts(
        for request: BrowserCredentialFillRequest, from browser: BrowserStore
    ) async -> [AutofillAccount] {
        let logins = await logins(for: request, from: browser)
        guard !logins.isEmpty,
            let extras = try? await browser.credentialVault.inventory().extras
        else { return [] }
        let accounts = logins.filter { extras[$0.id]?.hasCode == true }.map { AutofillAccount($0, as: .code) }
        return AutofillAccount.ranked(accounts, for: request)
    }

    /// Fills the saved login `id` into `live`, the request the person proved
    /// who they are for. The vault is asked again for the site and the Space,
    /// so a login that no longer matches never fills.
    func fillLogin(_ id: UUID, for live: BrowserCredentialFillRequest) async throws {
        guard let page, let browser = store(offering: live),
            await logins(for: live, from: browser).contains(where: { $0.id == id }),
            let credential = try await browser.credentialVault.credential(id: id),
            store(offering: live) === browser
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        if live.fields.password != nil { keepFromAgents(credential.password) }
        try await page.fillCredential(credential, for: live.id)
        try? await browser.noteUse(of: credential)
    }

    /// Fills the code the login `id` makes now, by the same rules.
    func fillCode(of id: UUID, for live: BrowserCredentialFillRequest) async throws {
        guard let page, let fields = live.codeFields, let browser = store(offering: live),
            await logins(for: live, from: browser).contains(where: { $0.id == id }),
            let link = try await browser.credentialVault.extras(id: id)?.codeLink,
            let setup = try browser.core.query(ParseCodeSetup(text: link)).setup,
            store(offering: live) === browser
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        let code = try browser.core.query(OneTimeCode(setup: setup, now: Date.now.timeIntervalSince1970)).code
        keepFromAgents(code)
        try await page.fillCode(
            try browser.core.query(SpreadOneTimeCode(fields: fields, code: code)).entries, for: live.id)
    }
}

// MARK: - Actions - Proving

extension PageAutofilling {
    /// The live request for `request`'s form, once the person proved who they
    /// are where Safari asks.
    func proven(_ request: BrowserCredentialFillRequest) async throws -> BrowserCredentialFillRequest {
        try await liveRequest(
            after: request, formID: page?.credentialState.fillTarget(for: request.id)?.formID,
            asking: String(localized: "fill your sign-in for \(request.origin.host)"), with: authenticator)
    }

    /// The live request for the form `request` came from, once `reason` was
    /// authenticated. The page asks again when its window takes the focus
    /// back, so the request may be a newer one of the same form and origin.
    func liveRequest(
        after request: BrowserCredentialFillRequest, formID: String?, asking reason: String,
        with authenticator: any BrowserDeviceAuthenticating
    ) async throws -> BrowserCredentialFillRequest {
        do {
            guard try await authenticator.authenticate(reason: reason) else {
                throw BrowserCredentialSensitiveAccessError.authenticationDenied
            }
        } catch {
            throw BrowserCredentialSensitiveAccessError.authenticationDenied
        }
        guard let page, let live = page.credentialState.fillRequest, live.origin == request.origin,
            live.topLevelOrigin == request.topLevelOrigin, live.passwordKind == request.passwordKind,
            let formID, page.credentialState.fillTarget(for: live.id)?.formID == formID,
            store(offering: live) != nil
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        return live
    }
}

// MARK: - Actions - Strong Passwords

extension PageAutofilling {
    /// Makes a password to the site's rules, saves it, then fills it into the
    /// form's new password fields. It is saved first, so no form ever holds a
    /// password the person can't find again. Asking twice for one form
    /// replaces the first.
    ///
    /// The rules are asked again after every wait: a Space that locks while
    /// the password is saved keeps it, and the page gets nothing.
    func fillStrongPassword(for request: BrowserCredentialFillRequest) async throws {
        let stale = BrowserCredentialFillError.staleOrMismatchedRequest
        guard let page, let browser = store(offering: request), let url = URL(string: request.origin.description)
        else { throw stale }
        let recipe = try browser.core.query(StrongPassword(requirements: request.requirements, style: .grouped))
        guard let password = recipe.drawPassword() else { throw BrowserCredentialFillError.formChanged }
        let username = await page.credentialFormUsername(for: request.id) ?? ""
        guard store(offering: request) === browser else { throw stale }
        let earlier = strongPassword.flatMap { $0.login.origins.contains(request.origin) ? $0.login : nil }
        let login = try await browser.saveCredential(
            username: username, password: password, for: url, in: page.spaceID, replacing: earlier)
        strongPassword = AutofillStrongPassword(login: login, password: password)
        guard store(offering: request) === browser else { throw stale }
        keepFromAgents(password)
        try await page.fillGeneratedPassword(password, for: request.id)
    }

    /// Whether the page was sent the password Ohm made, which is saved
    /// already. It then takes the username its form was sent with, which the
    /// form may not have held when the password was made.
    func keepsStrongPassword(_ submitted: BrowserCredentialSaveCandidate, in browser: BrowserStore) async -> Bool {
        guard page != nil, let made = strongPassword, made.password == submitted.password,
            made.login.origins.contains(submitted.origin)
        else { return false }
        strongPassword = nil
        let login = made.login
        guard !submitted.username.isEmpty, login.username != submitted.username else { return true }
        _ = try? await browser.editCredential(
            id: login.id,
            edit: BrowserCredentialEdit(
                title: login.displayName ?? "", username: submitted.username, sites: login.sites, password: nil,
                extras: nil))
        return true
    }
}
