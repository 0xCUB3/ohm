import Foundation
import Observation

/// The saved logins for the site a handed over page is on, and what types them there.
///
/// It lists names only. A password or code is read once the person chose it and proved who they are, goes straight to
/// the page, and is never kept, copied or logged.
@Observable
@MainActor
final class OrbitLivePasswords {
    // MARK: - Types

    /// A part of a login the person can send to the page.
    enum Part {
        case password
        case code
    }

    struct Login: Identifiable, Equatable {
        let id: UUID
        let title: String
        let username: String
        let hasCode: Bool
    }

    // MARK: - Variables

    private(set) var logins: [Login] = []
    @ObservationIgnored private let browser: BrowserStore
    @ObservationIgnored private let spaceAccess: BrowserSpaceAccessController
    @ObservationIgnored private let secrets: VaultSecrets
    /// Counts what the list was asked for, so a slow answer for the last site never shows on the next.
    @ObservationIgnored private var generation = 0

    // MARK: - Initializers

    init(browser: BrowserStore, spaceAccess: BrowserSpaceAccessController, secrets: VaultSecrets) {
        (self.browser, self.spaceAccess, self.secrets) = (browser, spaceAccess, secrets)
    }

    // MARK: - Actions - Listing

    /// Lists the logins for `origin`, and none until they are read.
    func load(for origin: String?) async {
        generation += 1
        let current = generation
        logins = []
        guard let origin else { return }
        let matches = await matches(for: origin)
        let extras = matches.isEmpty ? [:] : (try? await browser.credentialVault.inventory().extras) ?? [:]
        guard generation == current, !Task.isCancelled else { return }
        logins = matches.map {
            Login(
                id: $0.id, title: $0.displayName?.nilIfEmpty ?? $0.origin.host, username: $0.username,
                hasCode: extras[$0.id]?.hasCode == true)
        }
    }

    /// The logins AutoFill would offer on this device for a page at `origin`, from open Spaces alone.
    private func matches(for origin: String) async -> [CredentialDescriptor] {
        let spaces = [browser.shownSpace].compactMap { $0 } + browser.spaceModels
        guard !browser.isPrivateBrowsing, let site = CredentialOrigin(typed: origin), site.description == origin,
            let space = spaces.first(where: { !spaceAccess.isLocked($0) })
        else { return [] }
        let found = (try? await browser.credentialSuggestions(for: site, in: space.id)) ?? []
        return found.filter { !isLocked($0.spaceID) }
    }

    private func isLocked(_ spaceID: UUID) -> Bool {
        spaceAccess.lockedSpaceIDs.contains(spaceID)
    }

    // MARK: - Actions - Reading

    /// Reads `part` of login `id` for a page at `origin`, once the device owner approves. The login is matched to the
    /// site again after they did.
    func read(_ part: Part, of id: UUID, for origin: String) async throws -> String {
        let secret = try await secrets.reveal(id, browser: browser) { [weak self] in self?.isLocked($0) ?? true }
        guard await matches(for: origin).contains(where: { $0.id == id }) else {
            throw CredentialVaultError.missingCredential
        }
        let value =
            switch part {
            case .password: secret.password
            case .code: try code(of: secret)
            }
        guard let value = value.nilIfEmpty else { throw CredentialVaultError.missingCredential }
        return value
    }

    /// The code the login makes now, as AutoFill has the core make it.
    private func code(of secret: VaultSecret) throws -> String {
        guard let link = secret.codeLink, let setup = try browser.core.query(ParseCodeSetup(text: link)).setup else {
            throw CredentialVaultError.missingCredential
        }
        return try browser.core.query(OneTimeCode(setup: setup, now: Date.now.timeIntervalSince1970)).code
    }

    /// Remembers that the login was used, as AutoFill does.
    func noteUse(of id: UUID) async { try? await browser.credentialVault.noteUse(of: id, at: .now) }
}
