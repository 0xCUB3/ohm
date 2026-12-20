import Foundation
import OhmCore

/// Keychain-backed storage for Ohm Vault WebAuthn P-256 passkeys.
/// Passkey metadata is stored in Keychain attributes (`kSecAttrGeneric`), while
/// private key bytes live solely in the encrypted Keychain secret payload (`kSecValueData`),
/// never written to plaintext files or logs.
actor KeychainPasskeyStore: VaultPasskeyStoring {
    // MARK: - Variables

    private let store: any CredentialKeychainStoring
    private let servicePrefix: String
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
    private let decoder = JSONDecoder()

    // MARK: - Initializers

    init(
        store: any CredentialKeychainStoring = SecurityCredentialKeychainStore(),
        servicePrefix: String = CredentialKeychainNamespace.productionPrefix
    ) {
        self.store = store
        self.servicePrefix = servicePrefix
    }

    // MARK: - Actions - Reading

    func passkeys(in spaceID: UUID) async throws -> [VaultPasskeyMetadata] {
        let items = try await store.descriptorItems(in: service(for: spaceID))
        return items.compactMap { decodeMetadata(from: $0, expectedSpaceID: spaceID) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func passkeys(matchingRPID rpId: String, in spaceID: UUID) async throws -> [VaultPasskeyMetadata] {
        let normalized = rpId.lowercased()
        return try await passkeys(in: spaceID).filter { $0.rpId == normalized }
    }

    func passkeyRecord(id: UUID, in spaceID: UUID) async throws -> VaultPasskeyRecord? {
        let account = accountKey(for: id)
        guard let item = try await store.item(account: account, in: service(for: spaceID)),
            let metadata = decodeMetadata(
                account: item.account,
                metadataData: item.metadata,
                expectedSpaceID: spaceID
            ),
            metadata.id == id
        else {
            return nil
        }
        return VaultPasskeyRecord(metadata: metadata, privateKeyData: item.secret)
    }

    // MARK: - Actions - Writing

    func savePasskey(_ record: VaultPasskeyRecord, in spaceID: UUID) async throws {
        guard record.metadata.spaceID == spaceID else {
            throw CredentialVaultError.spaceMismatch(expected: spaceID, actual: record.metadata.spaceID)
        }
        let metadataData = try encoder.encode(record.metadata)
        let item = CredentialKeychainItem(
            account: accountKey(for: record.metadata.id),
            metadata: metadataData,
            secret: record.privateKeyData,
            isSynchronizable: false
        )
        try await store.upsert(item, in: service(for: spaceID))
    }

    func deletePasskey(id: UUID, in spaceID: UUID) async throws {
        try await store.delete(account: accountKey(for: id), in: service(for: spaceID))
    }

    func deleteAll(in spaceID: UUID) async throws {
        try await store.deleteAll(in: service(for: spaceID))
    }

    // MARK: - Actions - Helpers

    private func service(for spaceID: UUID) -> String {
        CredentialKeychainNamespace.passkeysService(for: spaceID, prefix: servicePrefix)
    }

    private func accountKey(for id: UUID) -> String {
        id.uuidString.lowercased()
    }

    private func decodeMetadata(
        from item: CredentialKeychainDescriptorItem,
        expectedSpaceID: UUID
    ) -> VaultPasskeyMetadata? {
        decodeMetadata(account: item.account, metadataData: item.metadata, expectedSpaceID: expectedSpaceID)
    }

    private func decodeMetadata(
        account: String,
        metadataData: Data,
        expectedSpaceID: UUID
    ) -> VaultPasskeyMetadata? {
        guard let metadata = try? decoder.decode(VaultPasskeyMetadata.self, from: metadataData),
            metadata.spaceID == expectedSpaceID,
            accountKey(for: metadata.id) == account
        else {
            return nil
        }
        return metadata
    }
}
