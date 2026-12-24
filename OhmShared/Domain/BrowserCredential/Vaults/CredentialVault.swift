import Foundation

// MARK: - Types

/// The saved passwords as settings lists them, and what each login keeps
/// beside its password.
struct CredentialInventory: Sendable {
    let descriptors: [CredentialDescriptor]
    var extras: [UUID: BrowserCredentialExtrasSummary] = [:]
}

/// A login with everything the vault keeps for it, secrets included.
struct CredentialVaultRecord: Sendable {
    let credential: BrowserCredential
    let extras: BrowserCredentialExtras
    /// What it was before, the latest first: the copies other devices brought
    /// of it, with older passwords or the same one.
    var earlier: [BrowserCredential] = []
}

/// The browser's one library of logins, which every Space uses and none owns.
/// It answers nothing saved in a Space that is locked now.
protocol CredentialVault: Sendable {
    /// Has the next read bring in what is yet to be moved into the library or
    /// iCloud.
    func lookAgain() async
    func descriptors() async throws -> [CredentialDescriptor]
    func descriptors(matching origin: CredentialOrigin) async throws -> [CredentialDescriptor]
    /// The accounts from elsewhere that sign in to a page at `origin`.
    func providerSignIns(matching origin: CredentialOrigin) async throws -> [CredentialDescriptor]
    func descriptors(
        matching protectionSpace: BrowserHTTPAuthenticationProtectionSpace
    ) async throws -> [CredentialDescriptor]
    /// The descriptors, as `descriptors()` answers them, with what each login
    /// keeps beside its password.
    func inventory() async throws -> CredentialInventory

    /// The Space each login was saved in, those behind a lock now included.
    func homes() async throws -> [UUID: UUID]
    func credential(id: UUID) async throws -> BrowserCredential?
    /// What the login `id` was before, the latest first: the copies other
    /// devices brought of it, with older passwords or the same one.
    func earlier(than id: UUID) async throws -> [BrowserCredential]
    /// Every readable login with its password, notes and code, read together
    /// for an import to compare or an export to carry.
    func records() async throws -> [CredentialVaultRecord]
    func save(_ credential: BrowserCredential) async throws
    /// Notes that this device used the login `id`, which changes nothing of
    /// what is saved.
    func noteUse(of id: UUID, at date: Date) async throws
    /// Deletes a login for good, which only the person asks for.
    func delete(id: UUID) async throws

    /// The notes and code the login `id` keeps beside its password, or nil
    /// when it keeps none.
    func extras(id: UUID) async throws -> BrowserCredentialExtras?
    /// Keeps `extras` beside the password of the login `descriptor`
    /// describes, which must be saved; empty extras remove what it kept.
    func saveExtras(_ extras: BrowserCredentialExtras, for descriptor: CredentialDescriptor) async throws
}
