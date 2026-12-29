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
    /// The passwords it had before, the latest first, as other devices still had them.
    var earlier: [Earlier] = []

    struct Earlier: Identifiable, Sendable {
        let id: UUID
        let password: String
        let changedAt: Date
    }

    var code: VaultTOTPConfiguration? { codeLink.flatMap(VaultTOTPConfiguration.init(otpauthURI:)) }
    var description: String { "VaultSecret(\(id), <redacted>)" }
    var debugDescription: String { description }
}

private struct VaultApprovalCheck {
    // gdp: law Lock invalidates earlier requests: generation != current implies !result
    // gdp: law A private window receives no secret: isPrivate implies !result
    func permits(generation: Int, current: Int, isPrivate: Bool) -> Bool {
        return generation == current && !isPrivate
    }
}

/// Shows and changes saved logins for the device owner. The first secret needs their approval, which lasts a
/// few minutes, so copying several asks once. The library gives none saved in a locked Space, and a private
/// window gives none at all. Only Passwords uses this: no agent or automation command reaches it.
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
    private let now: @MainActor () -> Date
    /// When the device owner approved seeing the passwords.
    private var approvedAt: Date?
    private(set) var approvalGeneration = 0

    // MARK: - Initializers

    init(
        passkeyStore: any VaultPasskeyStoring, authenticator: any BrowserDeviceAuthenticating,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.passkeyStore = passkeyStore
        self.authenticator = authenticator
        self.now = now
    }

    // MARK: - Actions - Reading

    /// Asks the device owner to open the passwords, and answers until when their approval stands.
    func unlock(browser: BrowserStore) async throws -> Date {
        let generation = approvalGeneration
        try await approve(browser)
        try checkApproval(generation, browser: browser)
        guard let approvedAt else { throw CancellationError() }
        return approvedAt.addingTimeInterval(Self.approvalLifetime)
    }

    /// The login `id`, once the device owner approves.
    func reveal(
        _ id: UUID, browser: BrowserStore, isSpaceLocked: (@MainActor (UUID) -> Bool)? = nil
    ) async throws -> VaultSecret {
        let generation = approvalGeneration
        try await approve(browser)
        try checkApproval(generation, browser: browser)
        guard let saved = try await browser.credentialVault.credential(id: id) else {
            throw CredentialVaultError.missingCredential
        }
        try checkApproval(generation, spaceID: saved.descriptor.spaceID, browser: browser, isSpaceLocked: isSpaceLocked)
        let extras = try await browser.credentialVault.extras(id: id) ?? .empty
        try checkApproval(generation, spaceID: saved.descriptor.spaceID, browser: browser, isSpaceLocked: isSpaceLocked)
        var seen: Set<String> = [saved.password, ""]
        let earlier = try await browser.credentialVault.earlier(than: id).filter { seen.insert($0.password).inserted }
        // Revalidate that the owning Space stayed unlocked across all asynchronous reads before releasing the password.
        guard try await browser.credentialVault.credential(id: id)?.descriptor.spaceID == saved.descriptor.spaceID
        else { throw CredentialVaultError.missingCredential }
        try checkApproval(generation, spaceID: saved.descriptor.spaceID, browser: browser, isSpaceLocked: isSpaceLocked)
        return VaultSecret(
            id: id, title: saved.descriptor.displayName ?? "", username: saved.descriptor.username,
            password: saved.password, sites: saved.descriptor.origins, notes: extras.notes, codeLink: extras.codeLink,
            earlier: earlier.map {
                VaultSecret.Earlier(
                    id: $0.descriptor.id, password: $0.password,
                    changedAt: $0.descriptor.passwordChangedAt ?? $0.descriptor.updatedAt)
            })
    }

    /// Asks for approval again before the next secret.
    func forgetApprovals() {
        approvalGeneration += 1
        approvedAt = nil
    }

    // MARK: - Actions - Changing

    /// Saves a new login, or what changed about one.
    func save(_ secret: VaultSecret, isNew: Bool, browser: BrowserStore) async throws {
        guard let spaceID = browser.credentialHome else { throw CredentialVaultError.missingSpace }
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
            try await approve(browser)
            try await browser.editCredential(
                id: secret.id,
                edit: BrowserCredentialEdit(
                    title: secret.title, username: secret.username, sites: secret.sites, password: secret.password,
                    extras: extras))
        }
    }

    /// Deletes logins and passkeys for good, once the device owner approves. Nothing else ever does.
    func delete(_ items: [VaultListItem], browser: BrowserStore) async throws {
        try await approve(browser)
        for item in items {
            if item.isPasskey {
                try await passkeyStore.deletePasskey(id: item.id)
            } else {
                try await browser.credentialVault.delete(id: item.id)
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

    private func checkApproval(
        _ generation: Int, spaceID: UUID? = nil, browser: BrowserStore,
        isSpaceLocked: (@MainActor (UUID) -> Bool)? = nil
    ) throws {
        try Task.checkCancellation()
        guard
            VaultApprovalCheck().permits(
                generation: generation, current: approvalGeneration, isPrivate: browser.isPrivateBrowsing)
        else { throw CancellationError() }
        if let spaceID, isSpaceLocked?(spaceID) == true {
            throw OhmVaultError.lockedSpaceBlocked
        }
    }

    private func approve(_ browser: BrowserStore) async throws {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        if let approvedAt, (0...Self.approvalLifetime).contains(now().timeIntervalSince(approvedAt)) { return }
        approvedAt = nil
        let generation = approvalGeneration
        guard try await authenticator.authenticate(reason: String(localized: "show your passwords")) else {
            throw OhmVaultError.userDeclined
        }
        try checkApproval(generation, browser: browser)
        approvedAt = now()
    }
}
