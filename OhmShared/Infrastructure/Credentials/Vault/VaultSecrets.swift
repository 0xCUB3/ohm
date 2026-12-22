import Foundation
import OhmCore

/// Everything one saved login holds, read for the device owner to see, copy or change.
struct VaultSecret: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let id: UUID
    var title: String
    var username: String
    var password: String
    /// The site it was saved for, which stays, then the ones added since.
    var sites: [CredentialOrigin]
    var notes: String
    var codeLink: String?

    var code: VaultTOTPConfiguration? { codeLink.flatMap(VaultTOTPConfiguration.init(otpauthURI:)) }
    var description: String { "VaultSecret(\(id), <redacted>)" }
    var debugDescription: String { description }
}

/// Shows and changes a Space's saved logins for the device owner. The first secret needs their approval,
/// which lasts a few minutes, so copying several asks once. A locked or private Space gives none. Only
/// Passwords uses this: no agent or automation command reaches it.
@MainActor
final class VaultSecrets {
    // MARK: - Types

    enum Failure: LocalizedError {
        case invalidWebsite
        case invalidCode

        var errorDescription: String? {
            switch self {
            case .invalidWebsite: String(localized: "Enter a website such as example.com.")
            case .invalidCode: String(localized: "That isn’t a verification code setup key.")
            }
        }
    }

    // MARK: - Static Variables

    static let approvalLifetime: TimeInterval = 300

    // MARK: - Variables

    private let passkeyStore: any VaultPasskeyStoring
    private let authenticator: any BrowserDeviceAuthenticating
    /// Whether a Space is locked. Unknown Spaces count as locked.
    private let isLocked: @MainActor (UUID) -> Bool
    private let now: @MainActor () -> Date
    /// When the device owner approved seeing each Space's passwords.
    private var approvals: [UUID: Date] = [:]

    // MARK: - Initializers

    init(
        passkeyStore: any VaultPasskeyStoring, authenticator: any BrowserDeviceAuthenticating,
        isLocked: @escaping @MainActor (UUID) -> Bool, now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.passkeyStore = passkeyStore
        self.authenticator = authenticator
        self.isLocked = isLocked
        self.now = now
    }

    // MARK: - Actions - Reading

    /// Asks the device owner to open a Space's passwords, and answers until when their approval stands.
    func unlock(_ spaceID: UUID, browser: BrowserStore) async throws -> Date {
        try await approve(spaceID, browser: browser)
        return (approvals[spaceID] ?? now()).addingTimeInterval(Self.approvalLifetime)
    }

    /// The login `id`, once the device owner approves.
    func reveal(_ id: UUID, in spaceID: UUID, browser: BrowserStore) async throws -> VaultSecret {
        try await approve(spaceID, browser: browser)
        guard let saved = try await browser.credential(id: id, in: spaceID) else {
            throw CredentialVaultError.missingCredential
        }
        let extras = try await browser.credentialExtras(id: id, in: spaceID) ?? .empty
        // Reading took a moment, in which the Space may have been locked.
        try requireAccess(to: spaceID, browser: browser)
        return VaultSecret(
            id: id, title: saved.descriptor.displayName ?? "", username: saved.descriptor.username,
            password: saved.password, sites: saved.descriptor.origins, notes: extras.notes, codeLink: extras.codeLink)
    }

    /// Asks for approval again before the next secret.
    func forgetApprovals() { approvals = [:] }

    // MARK: - Actions - Changing

    /// Saves a new login, or what changed about one.
    func save(_ secret: VaultSecret, isNew: Bool, in spaceID: UUID, browser: BrowserStore) async throws {
        try requireAccess(to: spaceID, browser: browser)
        guard let origin = secret.sites.first else { throw Failure.invalidWebsite }
        let extras = BrowserCredentialExtras(notes: secret.notes, codeLink: secret.codeLink)
        if isNew {
            let descriptor = CredentialDescriptor(
                id: secret.id, spaceID: spaceID, origin: origin, username: secret.username,
                displayName: secret.title.nilIfEmpty, createdAt: now(), sites: Array(secret.sites.dropFirst()),
                passwordChangedAt: now())
            try await browser.importCredential(
                BrowserCredential(descriptor: descriptor, password: secret.password), extras: extras, in: spaceID)
        } else {
            try await approve(spaceID, browser: browser)
            try await browser.editCredential(
                id: secret.id, in: spaceID,
                edit: BrowserCredentialEdit(
                    title: secret.title, username: secret.username, sites: secret.sites, password: secret.password,
                    extras: extras))
        }
    }

    /// Deletes logins and passkeys for good, once the device owner approves.
    func delete(_ items: [VaultListItem], in spaceID: UUID, browser: BrowserStore) async throws {
        try await approve(spaceID, browser: browser)
        for item in items {
            try requireAccess(to: spaceID, browser: browser)
            if item.isPasskey {
                try await passkeyStore.deletePasskey(id: item.id, in: spaceID)
            } else {
                try await browser.deleteCredential(id: item.id, in: spaceID)
            }
        }
    }

    // MARK: - Actions - Spelling

    /// The site a person typed, with or without its `https://`.
    static func site(_ text: String) throws -> CredentialOrigin {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let url = URL(string: text.contains("://") ? text : "https://\(text)"),
            url.host()?.contains(".") == true || url.host() == "localhost", let origin = CredentialOrigin(url: url)
        else { throw Failure.invalidWebsite }
        return origin
    }

    /// The code link for a setup key or an `otpauth` link a site showed, or nil for none.
    static func codeLink(_ text: String) throws -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let code = VaultTOTPConfiguration(otpauthURI: text) { return code.otpauthURI() }
        let key = text.filter { !$0.isWhitespace && $0 != "-" }
        guard let secret = VaultTOTPConfiguration.decodeBase32(key),
            let code = try? VaultTOTPConfiguration(secret: secret)
        else { throw Failure.invalidCode }
        return code.otpauthURI()
    }

    // MARK: - Actions - Access

    private func requireAccess(to spaceID: UUID, browser: BrowserStore) throws {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        guard browser.spaceModel(spaceID) != nil else { throw CredentialVaultError.missingSpace }
        guard !isLocked(spaceID) else {
            approvals[spaceID] = nil
            throw OhmVaultError.lockedSpaceBlocked
        }
    }

    private func approve(_ spaceID: UUID, browser: BrowserStore) async throws {
        try requireAccess(to: spaceID, browser: browser)
        if let approved = approvals[spaceID], (0...Self.approvalLifetime).contains(now().timeIntervalSince(approved)) {
            return
        }
        approvals[spaceID] = nil
        guard try await authenticator.authenticate(reason: String(localized: "show your passwords")) else {
            throw OhmVaultError.userDeclined
        }
        try requireAccess(to: spaceID, browser: browser)
        approvals[spaceID] = now()
    }
}
