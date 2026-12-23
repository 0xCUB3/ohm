import Foundation
import OhmCore

/// Keychain-backed storage for Ohm Vault WebAuthn P-256 passkeys, in the one
/// library every Space uses. Passkey metadata is stored in Keychain attributes
/// (`kSecAttrGeneric`), while private key bytes live solely in the encrypted
/// Keychain secret payload (`kSecValueData`), never written to plaintext files
/// or logs. It answers nothing saved in a Space that is locked now.
actor KeychainPasskeyStore: VaultPasskeyStoring {
    // MARK: - Variables

    private let store: any CredentialKeychainStoring
    private let service: String
    private let locks: CredentialSpaceLocks
    /// Brings in what earlier builds filed under Spaces.
    private let move: CredentialLibraryMove

    // MARK: - Initializers

    init(
        store: any CredentialKeychainStoring = SecurityCredentialKeychainStore(),
        servicePrefix: String = CredentialKeychainNamespace.productionPrefix,
        locks: @escaping CredentialSpaceLocks
    ) {
        self.store = store
        self.locks = locks
        service = CredentialKeychainNamespace.passkeysService(prefix: servicePrefix)
        move = CredentialLibraryMove(
            CredentialLibraryMigration(store: store, prefix: servicePrefix, shelf: .passkeys, locks: locks))
    }

    // MARK: - Actions - Reading

    func passkeys() async throws -> [VaultPasskeyMetadata] {
        await move.finish()
        return await shown(
            try await store.descriptorItems(in: service).compactMap {
                VaultPasskeyMetadata(account: $0.account, stored: $0.metadata)
            }
        )
        .sorted { $0.createdAt < $1.createdAt }
    }

    func homes() async throws -> [UUID: UUID] {
        await move.finish()
        return try await store.descriptorItems(in: service).reduce(into: [:]) { homes, item in
            if let passkey = VaultPasskeyMetadata(account: item.account, stored: item.metadata) {
                homes[passkey.id] = passkey.spaceID
            }
        }
    }

    func passkeyRecord(id: UUID) async throws -> VaultPasskeyRecord? {
        await move.finish()
        guard let item = try await store.item(account: id.passkeyAccount, in: service),
            let metadata = VaultPasskeyMetadata(account: item.account, stored: item.metadata),
            await !shown([metadata]).isEmpty
        else { return nil }
        return VaultPasskeyRecord(metadata: metadata, privateKeyData: item.secret)
    }

    private func shown(_ passkeys: [VaultPasskeyMetadata]) async -> [VaultPasskeyMetadata] {
        let locks = await locks(Set(passkeys.map(\.spaceID)))
        return passkeys.filter { locks[$0.spaceID] != .locked }
    }

    // MARK: - Actions - Writing

    func savePasskey(_ record: VaultPasskeyRecord) async throws {
        await move.finish()
        try await store.upsert(try CredentialKeychainItem(record), in: service)
    }

    func deletePasskey(id: UUID) async throws {
        await move.finish()
        try await move.migration.forget(id)
        try await store.delete(account: id.passkeyAccount, in: service)
    }
}

// MARK: - Library

extension CredentialLibraryShelf {
    /// The passkeys Spaces kept. Of two copies of one, the one that signed more
    /// is kept, since sites turn down a count that goes back.
    static let passkeys = CredentialLibraryShelf(
        suffix: "-passkeys", companionSuffix: nil,
        label: { account, metadata in
            VaultPasskeyMetadata(account: account, stored: metadata).map {
                Label(
                    id: $0.id, spaceID: $0.spaceID, subject: Data("\($0.rpId)/\($0.credentialIDBase64URL)".utf8),
                    updatedAt: $0.lastUsedAt ?? $0.createdAt, progress: $0.signCount)
            }
        },
        renamed: { item, id, spaceID in
            guard let passkey = VaultPasskeyMetadata(account: item.account, stored: item.metadata) else { return nil }
            guard passkey.id != id || passkey.spaceID != spaceID else { return item }
            return try? CredentialKeychainItem(
                VaultPasskeyRecord(metadata: passkey.moved(to: spaceID, as: id), privateKeyData: item.secret))
        },
        companion: { _, _, _ in nil })
}

extension UUID {
    fileprivate var passkeyAccount: String { uuidString.lowercased() }
}

extension VaultPasskeyMetadata {
    /// What a stored item says of its passkey, or nil when it isn't one.
    fileprivate init?(account: String, stored: Data) {
        guard let metadata = try? JSONDecoder().decode(Self.self, from: stored), metadata.id.passkeyAccount == account
        else { return nil }
        self = metadata
    }
}

extension CredentialKeychainItem {
    fileprivate init(_ passkey: VaultPasskeyRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        self.init(
            account: passkey.metadata.id.passkeyAccount, metadata: try encoder.encode(passkey.metadata),
            secret: passkey.privateKeyData, isSynchronizable: false)
    }
}
