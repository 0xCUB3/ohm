import Foundation
import Observation
import OhmDeviceLink

struct LivePasswordFillGate {
    // gdp: law Private or locked Spaces block reading: (isPrivate || !spaceUnlocked) implies !result
    // gdp: law Fill requires fresh authentication: !authenticated implies !result
    // gdp: law Fill requires exact matched origin: !originMatched implies !result
    // gdp: law Valid authorized fill succeeds: (!isPrivate && spaceUnlocked && authenticated && originMatched) implies result
    func permitsFill(
        isPrivate: Bool, spaceUnlocked: Bool, authenticated: Bool, originMatched: Bool
    ) -> Bool {
        return !isPrivate && spaceUnlocked && authenticated && originMatched
    }
}

/// The saved logins for the site a handed over page or shared browser tab is on, and what fills them there.
///
/// It lists names only. Every password or code fill asks Touch ID, Face ID or passcode freshly, re-checks the site and
/// unlocked Space, sends the secret straight to the host, and never keeps, copies or logs it.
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
        let host: String
        let hasCode: Bool
        let usedAt: Date

        var displayTitle: String { username.nilIfEmpty ?? title }

        func mark(for kind: TakeoverFieldKind?) -> AutofillMark {
            kind == .oneTimeCode ? .code : .password
        }
    }

    // MARK: - Variables

    private(set) var logins: [Login] = []
    @ObservationIgnored private let browser: BrowserStore
    @ObservationIgnored private let spaceAccess: BrowserSpaceAccessController
    @ObservationIgnored private let authenticator: any BrowserDeviceAuthenticating
    /// Counts what the list was asked for, so a slow answer for the last site never shows on the next.
    @ObservationIgnored private var generation = 0

    // MARK: - Initializers

    init(
        browser: BrowserStore, spaceAccess: BrowserSpaceAccessController,
        authenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    ) {
        self.browser = browser
        self.spaceAccess = spaceAccess
        self.authenticator = authenticator
    }

    // MARK: - Actions - Listing

    /// Lists the logins for `origin`, and none until they are read.
    func load(for origin: String?) async {
        generation += 1
        let current = generation
        logins = []
        guard let origin, let site = CredentialOrigin(typed: origin), site.description == origin else { return }
        let matches = await matches(for: origin)
        let extras = matches.isEmpty ? [:] : (try? await browser.credentialVault.inventory().extras) ?? [:]
        guard generation == current, !Task.isCancelled else { return }
        let mapped = matches.map {
            Login(
                id: $0.id, title: $0.displayName?.nilIfEmpty ?? $0.origin.host, username: $0.username,
                host: $0.origin.host, hasCode: extras[$0.id]?.hasCode == true,
                usedAt: $0.lastUsedAt ?? $0.createdAt)
        }
        // Logins saved for this exact host come first, then most recently used.
        logins = mapped.sorted { left, right in
            let leftExact = left.host == site.host
            let rightExact = right.host == site.host
            if leftExact != rightExact { return leftExact }
            if left.usedAt != right.usedAt { return left.usedAt > right.usedAt }
            return left.displayTitle.localizedStandardCompare(right.displayTitle) == .orderedAscending
        }
    }

    /// Logins filtered for `kind`: code fields show only logins with a verification code setup.
    func logins(for kind: TakeoverFieldKind?) -> [Login] {
        guard let kind else { return [] }
        switch kind {
        case .oneTimeCode: return logins.filter(\.hasCode)
        case .username, .currentPassword, .newPassword: return logins
        case .other: return []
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

    /// Reads both username and password of login `id` for a page at `origin`, asking Touch ID, Face ID or passcode
    /// freshly on every tap, and re-checking private browsing, Space lock, and exact origin match after approval.
    func readLogin(of id: UUID, for origin: String) async throws -> (username: String, password: String) {
        let saved = try await revealAuthorized(id, for: origin)
        guard !saved.password.isEmpty else { throw CredentialVaultError.missingCredential }
        return (saved.descriptor.username, saved.password)
    }

    /// Reads `part` of login `id` for a page at `origin`, asking Touch ID, Face ID or passcode freshly on every tap.
    func read(_ part: Part, of id: UUID, for origin: String) async throws -> String {
        let saved = try await revealAuthorized(id, for: origin)
        let value: String
        switch part {
        case .password: value = saved.password
        case .code:
            let extras = try await browser.credentialVault.extras(id: id)
            value = try code(from: extras?.codeLink)
        }
        guard let nonEmpty = value.nilIfEmpty else { throw CredentialVaultError.missingCredential }
        return nonEmpty
    }

    /// Authenticates the person and re-checks every rule before returning a credential for `origin`.
    private func revealAuthorized(_ id: UUID, for origin: String) async throws -> BrowserCredential {
        guard !browser.isPrivateBrowsing else { throw CredentialVaultError.credentialManagerDisabled }
        guard await matches(for: origin).contains(where: { $0.id == id }) else {
            throw CredentialVaultError.missingCredential
        }
        let site = CredentialOrigin(typed: origin)?.host ?? origin
        guard try await authenticator.authenticate(reason: String(localized: "fill your sign-in for \(site)")) else {
            throw BrowserCredentialSensitiveAccessError.authenticationDenied
        }
        guard !browser.isPrivateBrowsing else { throw CredentialVaultError.credentialManagerDisabled }
        guard let saved = try await browser.credentialVault.credential(id: id) else {
            throw CredentialVaultError.missingCredential
        }
        let matched = await matches(for: origin).contains { $0.id == id }
        guard
            LivePasswordFillGate().permitsFill(
                isPrivate: browser.isPrivateBrowsing, spaceUnlocked: !isLocked(saved.descriptor.spaceID),
                authenticated: true, originMatched: matched)
        else { throw CredentialVaultError.missingCredential }
        return saved
    }

    /// Authenticates, re-checks every rule, and fills `login` into `controller` for the focused `kind` at `origin`.
    func fill(_ login: Login, for kind: TakeoverFieldKind, into controller: AskTakeoverController) async {
        guard let origin = controller.siteOrigin else { return }
        do {
            let filled: Bool
            if kind == .oneTimeCode {
                let code = try await read(.code, of: login.id, for: origin)
                guard !Task.isCancelled else { return }
                filled = controller.sendCode(code, for: origin)
            } else {
                let pair = try await readLogin(of: login.id, for: origin)
                guard !Task.isCancelled else { return }
                filled = controller.sendLogin(username: pair.username, password: pair.password, for: origin)
            }
            if filled { await noteUse(of: login.id) }
        } catch BrowserCredentialSensitiveAccessError.authenticationDenied {
        } catch {
            guard !Task.isCancelled, let message = OrbitPasswordsModel.message(for: error) else { return }
            controller.tell(message)
        }
    }

    /// The code the login makes now, as AutoFill has the core make it.
    private func code(from codeLink: String?) throws -> String {
        guard let link = codeLink, let setup = try browser.core.query(ParseCodeSetup(text: link)).setup else {
            throw CredentialVaultError.missingCredential
        }
        return try browser.core.query(OneTimeCode(setup: setup, now: Date.now.timeIntervalSince1970)).code
    }

    /// Remembers that the login was used, as AutoFill does.
    func noteUse(of id: UUID) async { try? await browser.credentialVault.noteUse(of: id, at: .now) }
}
