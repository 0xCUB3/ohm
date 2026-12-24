import AuthenticationServices
import Foundation
import OhmCore

/// What Ohm keeps, as the AutoFill extension reads it: the same library, by the
/// same rules, without the core.
struct AutofillVault: Sendable {
    // MARK: - Types

    /// One sign-in to choose, without its secret.
    struct Choice: Identifiable, Hashable, Sendable {
        enum Kind: Hashable, Sendable { case password, code, passkey }

        let id: UUID
        let kind: Kind
        let user: String
        let sites: [String]
        let lastUsedAt: Date?
    }

    enum Failure: Error { case notFound }

    // MARK: - Variables

    private let logins: CredentialLibrary
    private let passkeys: CredentialLibrary
    private let uses: CredentialUses
    private let locks: CredentialLockNote

    // MARK: - Initializers

    init(
        store: any CredentialKeychainStoring = SecurityCredentialKeychainStore(),
        prefix: String = CredentialKeychainNamespace.productionPrefix
    ) {
        func library(
            _ suffix: String, beside: String?,
            _ label: @escaping @Sendable (String, Data) -> CredentialLibraryShelf.Label?
        ) -> CredentialLibrary {
            CredentialLibrary(
                store: store, prefix: prefix,
                shelf: CredentialLibraryShelf(
                    suffix: suffix, companionSuffix: beside, label: label, rewritten: { _, _, _, _ in nil },
                    companion: { _, _, _ in nil }))
        }
        logins = library("", beside: "-extras") { CredentialLibraryShelf.Label(login: $0, metadata: $1) }
        passkeys = library("-passkeys", beside: nil) { CredentialLibraryShelf.Label(passkey: $0, metadata: $1) }
        uses = CredentialUses(store: store, prefix: prefix)
        locks = CredentialLockNote(store: store, prefix: prefix)
    }

    // MARK: - Actions - Choosing

    /// The passwords, or the logins that make codes, the last used first.
    func loginChoices(_ kind: Choice.Kind) async throws -> [Choice] {
        let withCodes = kind == .code ? try await accountsWithCodes() : nil
        let uses = await uses.all()
        let decoder = JSONDecoder()
        return try await logins.shown(under: locks.locks).compactMap { entry -> Choice? in
            guard let login = try? decoder.decode(SavedLoginHeader.self, from: entry.current.item.metadata),
                login.scope == .webForm, withCodes?.contains(entry.current.item.account) ?? true
            else { return nil }
            return Choice(
                id: login.id, kind: kind, user: login.username, sites: ([login.origin] + login.sites).map(\.host),
                lastUsedAt: [login.lastUsedAt, uses[login.id]?.at].compactMap(\.self).max())
        }
        .sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
    }

    func passkeyChoices(for parameters: ASPasskeyCredentialRequestParameters) async throws -> [Choice] {
        let decoder = JSONDecoder()
        let rpID = parameters.relyingPartyIdentifier.lowercased()
        return try await passkeys.shown(under: locks.locks).compactMap { entry -> Choice? in
            guard
                let passkey = VaultPasskeyMetadata(
                    account: entry.current.item.account, stored: entry.current.item.metadata, using: decoder),
                passkey.rpId == rpID,
                parameters.allowedCredentials.isEmpty || parameters.allowedCredentials.contains(passkey.credentialID)
            else { return nil }
            return Choice(
                id: passkey.id, kind: .passkey, user: passkey.userName, sites: [passkey.rpId],
                lastUsedAt: passkey.lastUsedAt)
        }
    }

    private func accountsWithCodes() async throws -> Set<String> {
        guard let service = logins.companionService else { return [] }
        let decoder = JSONDecoder()
        return Set(
            try await logins.store.items(in: service).filter {
                (try? decoder.decode(SavedLoginExtrasSecret.self, from: $0.secret))?.codeLink != nil
            }.map(\.account))
    }

    // MARK: - Actions - Secrets

    func password(of id: UUID) async throws -> ASPasswordCredential {
        let item = try await item(id, in: logins)
        let login = try JSONDecoder().decode(SavedLoginHeader.self, from: item.metadata)
        try? await uses.note(CredentialUses.Use(at: Date()), of: login.id)
        return ASPasswordCredential(user: login.username, password: String(decoding: item.secret, as: UTF8.self))
    }

    func code(of id: UUID) async throws -> ASOneTimeCodeCredential {
        guard let companion = try await logins.companion(of: item(id, in: logins)),
            let link = try JSONDecoder().decode(SavedLoginExtrasSecret.self, from: companion.secret).codeLink,
            let codes = VaultTOTPConfiguration(otpauthURI: link)
        else { throw Failure.notFound }
        return ASOneTimeCodeCredential(code: codes.generateCode(at: Date()))
    }

    func assertion(of id: UUID, clientDataHash: Data) async throws -> ASPasskeyAssertionCredential {
        let item = try await item(id, in: passkeys)
        guard var passkey = VaultPasskeyMetadata(account: item.account, stored: item.metadata) else {
            throw Failure.notFound
        }
        passkey.signCount = max(passkey.signCount, await uses.of(passkey.id)?.count ?? 0)
        let signed = try VaultPasskeyRecord(metadata: passkey, privateKeyData: item.secret).assertion(
            clientDataHash: clientDataHash, userVerified: true, isBackedUp: item.isSynchronizable)
        try await uses.note(CredentialUses.Use(at: Date(), count: signed.signCount), of: passkey.id)
        return ASPasskeyAssertionCredential(
            userHandle: passkey.userHandle, relyingParty: passkey.rpId, signature: signed.signature,
            clientDataHash: clientDataHash, authenticatorData: signed.authenticatorData,
            credentialID: passkey.credentialID)
    }

    /// The copy that stands for the sign-in `id` now, which a newer one from
    /// another device may have become since the system was told of it.
    private func item(_ id: UUID, in library: CredentialLibrary) async throws -> CredentialKeychainItem {
        guard let entry = try await library.shown(under: locks.locks).first(where: { $0.ids.contains(id) }),
            let item = try await library.item(entry.current.label.id)
        else { throw Failure.notFound }
        return item
    }

    // MARK: - Actions - New passkeys

    func holds(anyOf credentialIDs: [Data], for rpId: String) async -> Bool {
        let kept = (try? await passkeys.store.descriptorItems(in: passkeys.service)) ?? []
        let decoder = JSONDecoder()
        let lowercasedRPID = rpId.lowercased()
        return kept.contains { item in
            VaultPasskeyMetadata(account: item.account, stored: item.metadata, using: decoder).map {
                $0.rpId == lowercasedRPID && credentialIDs.contains($0.credentialID)
            } ?? false
        }
    }

    /// Makes a passkey and keeps it on this device, from where the app takes it
    /// to iCloud where the person has that on.
    func register(
        _ identity: ASPasskeyCredentialIdentity, clientDataHash: Data
    ) async throws -> ASPasskeyRegistrationCredential {
        let record = try VaultPasskeyRecord.make(
            rpId: identity.relyingPartyIdentifier, userHandle: identity.userHandle, userName: identity.userName,
            userDisplayName: identity.userName, spaceID: UUID(uuid: UUID_NULL))
        let item = CredentialKeychainItem(
            account: CredentialLibrary.account(of: record.metadata.id),
            metadata: try JSONEncoder().encode(record.metadata), secret: record.privateKeyData, isSynchronizable: false)
        try await passkeys.store.upsert(item, in: passkeys.service)
        guard try await passkeys.store.items(account: item.account, in: passkeys.service).contains(item) else {
            throw Failure.notFound
        }
        return ASPasskeyRegistrationCredential(
            relyingParty: record.metadata.rpId, clientDataHash: clientDataHash,
            credentialID: record.metadata.credentialID,
            attestationObject: try record.attestation(userVerified: true, isBackedUp: false).object)
    }
}
