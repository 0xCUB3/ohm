import Foundation
import OhmCore

/// Keychain-backed storage for Ohm Vault WebAuthn P-256 passkeys, in the one
/// library every Space uses. Passkey metadata is stored in Keychain attributes
/// (`kSecAttrGeneric`), while private key bytes live solely in the encrypted
/// Keychain secret payload (`kSecValueData`), never written to plaintext files
/// or logs. It answers nothing saved in a Space that is locked now.
actor KeychainPasskeyStore: VaultPasskeyStoring {
    // MARK: - Variables

    nonisolated let store: any CredentialKeychainStoring
    private let library: CredentialLibrary
    private let uses: CredentialUses
    private let locks: CredentialSpaceLocks
    /// Whether what is saved goes to iCloud.
    private let syncs: @Sendable () -> Bool
    /// Brings in what earlier builds filed under Spaces, and takes what only
    /// this device has into iCloud.
    private let move: CredentialLibraryMove
    /// Told as anything saved here changed.
    private let changed: @Sendable () -> Void

    // MARK: - Initializers

    init(
        store: any CredentialKeychainStoring = SecurityCredentialKeychainStore(),
        servicePrefix: String = CredentialKeychainNamespace.productionPrefix,
        locks: @escaping CredentialSpaceLocks,
        syncs: @escaping @Sendable () -> Bool = { false },
        changed: @escaping @Sendable () -> Void = {}
    ) {
        self.store = store
        self.locks = locks
        self.syncs = syncs
        self.changed = changed
        library = CredentialLibrary(store: store, prefix: servicePrefix, shelf: .passkeys)
        uses = CredentialUses(store: store, prefix: servicePrefix)
        move = CredentialLibraryMove(library, locks: locks, syncs: syncs)
    }

    // MARK: - Actions - Reading

    func lookAgain() async { await move.lookAgain() }

    func passkeys() async throws -> [VaultPasskeyMetadata] {
        await move.finish()
        return await shown(
            try await library.shown(under: locks).compactMap {
                VaultPasskeyMetadata(account: $0.current.item.account, stored: $0.current.item.metadata)
            }
        )
        .sorted { $0.createdAt < $1.createdAt }
    }

    func homes() async throws -> [UUID: UUID] {
        await move.finish()
        return try await library.entries().reduce(into: [:]) { $0[$1.current.label.id] = $1.current.label.spaceID }
    }

    func passkeyRecord(id: UUID) async throws -> VaultPasskeyRecord? {
        await move.finish()
        guard let item = try await library.item(id),
            let metadata = VaultPasskeyMetadata(account: item.account, stored: item.metadata),
            let shown = await shown([metadata]).first
        else { return nil }
        return VaultPasskeyRecord(metadata: shown, privateKeyData: item.secret)
    }

    /// Those not behind a lock now, as far along as this device counted them.
    private func shown(_ passkeys: [VaultPasskeyMetadata]) async -> [VaultPasskeyMetadata] {
        let locks = await locks(Set(passkeys.map(\.spaceID)))
        let uses = await uses.all()
        return passkeys.filter { locks[$0.spaceID] != .locked }.map { passkey in
            guard let use = uses[passkey.id] else { return passkey }
            var passkey = passkey
            passkey.lastUsedAt = [passkey.lastUsedAt, use.at].compactMap(\.self).max()
            passkey.signCount = max(passkey.signCount, use.count ?? 0)
            return passkey
        }
    }

    // MARK: - Actions - Writing

    func savePasskey(_ record: VaultPasskeyRecord) async throws {
        await move.finish()
        let isInICloud = try await library.isInICloud(record.metadata.id, syncs: syncs())
        try await library.put(try CredentialKeychainItem(record, isSynchronizable: isInICloud), in: library.service)
        changed()
    }

    func isBackedUp(_ id: UUID?) async -> Bool {
        guard let id else { return syncs() }
        return (try? await library.item(id))?.isSynchronizable == true
    }

    func noteUse(of id: UUID, at date: Date, signCount: UInt32) async throws {
        try await uses.note(CredentialUses.Use(at: date, count: signCount), of: id)
        changed()
    }

    func deletePasskey(id: UUID) async throws {
        await move.finish()
        try await library.delete(id, forgetting: move.migration, uses: uses)
        changed()
    }
}

// MARK: - Library

extension CredentialLibraryShelf {
    /// The passkeys. Of two copies of one, the one that signed more stands for
    /// it, since sites turn down a count that goes back.
    static let passkeys = CredentialLibraryShelf(
        suffix: "-passkeys", companionSuffix: nil,
        label: { Label(passkey: $0, metadata: $1) },
        rewritten: { item, id, spaceID, isSynchronizable in
            guard let passkey = VaultPasskeyMetadata(account: item.account, stored: item.metadata) else { return nil }
            guard passkey.id != id || passkey.spaceID != spaceID || item.isSynchronizable != isSynchronizable else {
                return item
            }
            return try? CredentialKeychainItem(
                VaultPasskeyRecord(metadata: passkey.moved(to: spaceID, as: id), privateKeyData: item.secret),
                isSynchronizable: isSynchronizable)
        },
        companion: { _, _, _ in nil })
}

extension CredentialKeychainItem {
    fileprivate init(_ passkey: VaultPasskeyRecord, isSynchronizable: Bool) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        self.init(
            account: CredentialLibrary.account(of: passkey.metadata.id), metadata: try encoder.encode(passkey.metadata),
            secret: passkey.privateKeyData, isSynchronizable: isSynchronizable)
    }
}
