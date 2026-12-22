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

    /// The store whose passwords `request` may be offered now, or nil when
    /// none may.
    func store(offering request: BrowserCredentialFillRequest) -> BrowserStore?
    /// Hides `secret`, which is about to fill the page, from the agents that
    /// may read it.
    func keepFromAgents(_ secret: String)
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
        guard let page, let made = strongPassword, made.password == submitted.password,
            made.login.origins.contains(submitted.origin)
        else { return false }
        strongPassword = nil
        let login = made.login
        guard !submitted.username.isEmpty, login.username != submitted.username else { return true }
        _ = try? await browser.editCredential(
            id: login.id, in: page.spaceID,
            edit: BrowserCredentialEdit(
                title: login.displayName ?? "", username: submitted.username, sites: login.sites, password: nil,
                extras: nil))
        return true
    }
}
