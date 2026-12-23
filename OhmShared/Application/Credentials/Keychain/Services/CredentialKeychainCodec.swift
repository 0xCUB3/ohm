import Foundation

struct CredentialKeychainCodec {
    /// Keys in a fixed order, so the same login always writes the same bytes
    /// and a replacement rewrites only what changed. Readers don't depend on
    /// the order.
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
    private let decoder = JSONDecoder()

    func item(for credential: BrowserCredential) throws -> CredentialKeychainItem {
        let item = CredentialKeychainItem(
            account: account(for: credential.descriptor.id),
            metadata: try encoder.encode(credential.descriptor),
            secret: Data(credential.password.utf8),
            isSynchronizable: credential.descriptor.isSynchronizable
        )
        // An item that would not read back is refused here instead of being
        // left out of the library.
        _ = try descriptor(from: item)
        return item
    }

    func descriptor(
        from item: CredentialKeychainItem
    ) throws -> CredentialDescriptor {
        try descriptor(account: item.account, metadata: item.metadata, isSynchronizable: item.isSynchronizable)
    }

    func descriptor(
        from item: CredentialKeychainDescriptorItem
    ) throws -> CredentialDescriptor {
        try descriptor(account: item.account, metadata: item.metadata, isSynchronizable: item.isSynchronizable)
    }

    func credential(
        from item: CredentialKeychainItem,
        expectedID: UUID
    ) throws -> BrowserCredential {
        let descriptor = try descriptor(from: item)
        guard descriptor.id == expectedID,
            let password = String(data: item.secret, encoding: .utf8)
        else {
            throw CredentialVaultError.malformedStoredCredential
        }
        return BrowserCredential(descriptor: descriptor, password: password)
    }

    private func descriptor(
        account: String,
        metadata: Data,
        isSynchronizable: Bool
    ) throws -> CredentialDescriptor {
        guard
            let descriptor = try? decoder.decode(
                CredentialDescriptor.self,
                from: metadata
            ),
            self.account(for: descriptor.id) == account,
            descriptor.isSynchronizable == isSynchronizable
        else {
            throw CredentialVaultError.malformedStoredCredential
        }
        return descriptor
    }

    func account(for id: UUID) -> String {
        id.uuidString.lowercased()
    }

    // MARK: - Actions - Extras

    /// The companion item keeping `extras` for the login `descriptor`
    /// describes: what it holds in the open metadata, the secrets themselves
    /// in the item's data, and the login's iCloud choice.
    func extrasItem(for extras: BrowserCredentialExtras, of descriptor: CredentialDescriptor) throws
        -> CredentialKeychainItem
    {
        guard extras.notes.count <= BrowserCredentialExtras.maximumNotesLength else {
            throw CredentialVaultError.malformedStoredCredential
        }
        return CredentialKeychainItem(
            account: account(for: descriptor.id),
            metadata: try encoder.encode(
                StoredExtrasMetadata(
                    version: StoredExtrasMetadata.currentVersion, ownerID: descriptor.id, summary: extras.summary)),
            secret: try encoder.encode(StoredExtrasSecret(notes: extras.notes.nilIfEmpty, codeLink: extras.codeLink)),
            isSynchronizable: descriptor.isSynchronizable)
    }

    /// The extras a companion item keeps, or nil when it isn't one this
    /// build reads.
    func extras(from item: CredentialKeychainItem, expectedID: UUID) -> BrowserCredentialExtras? {
        guard extrasSummary(account: item.account, metadata: item.metadata, expectedID: expectedID) != nil,
            let secret = try? decoder.decode(StoredExtrasSecret.self, from: item.secret)
        else { return nil }
        return BrowserCredentialExtras(notes: secret.notes ?? "", codeLink: secret.codeLink)
    }

    /// What a companion item says it keeps, read without its secrets, with
    /// the login it belongs to; nil when it isn't one this build reads.
    func extrasSummary(from item: CredentialKeychainDescriptorItem) -> (
        ownerID: UUID, summary: BrowserCredentialExtrasSummary
    )? {
        guard let metadata = try? decoder.decode(StoredExtrasMetadata.self, from: item.metadata),
            metadata.version <= StoredExtrasMetadata.currentVersion,
            account(for: metadata.ownerID) == item.account
        else { return nil }
        return (metadata.ownerID, metadata.summary)
    }

    /// The companion item `item` as the login `id` keeps it.
    func extrasItem(from item: CredentialKeychainItem, for id: UUID, isSynchronizable: Bool) -> CredentialKeychainItem?
    {
        guard let stored = try? decoder.decode(StoredExtrasMetadata.self, from: item.metadata),
            stored.version <= StoredExtrasMetadata.currentVersion, account(for: stored.ownerID) == item.account,
            let metadata = stored.ownerID == id
                ? item.metadata
                : try? encoder.encode(
                    StoredExtrasMetadata(version: stored.version, ownerID: id, summary: stored.summary))
        else { return nil }
        return CredentialKeychainItem(
            account: account(for: id), metadata: metadata, secret: item.secret, isSynchronizable: isSynchronizable)
    }

    private func extrasSummary(account: String, metadata: Data, expectedID: UUID) -> BrowserCredentialExtrasSummary? {
        guard let stored = try? decoder.decode(StoredExtrasMetadata.self, from: metadata),
            stored.ownerID == expectedID, self.account(for: expectedID) == account,
            stored.version <= StoredExtrasMetadata.currentVersion
        else { return nil }
        return stored.summary
    }
}

// MARK: - Library

extension CredentialLibraryShelf {
    /// The logins Spaces kept, with the notes and codes beside them.
    static let logins = CredentialLibraryShelf(
        suffix: "", companionSuffix: "-extras",
        label: { account, metadata in
            guard let login = try? JSONDecoder().decode(CredentialDescriptor.self, from: metadata),
                CredentialKeychainCodec().account(for: login.id) == account
            else { return nil }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let sites = login.origins.map(\.description).sorted()
            guard let subject = try? encoder.encode([login.username] + sites),
                let scope = try? encoder.encode(login.scope)
            else { return nil }
            return Label(id: login.id, spaceID: login.spaceID, subject: subject + scope, updatedAt: login.updatedAt)
        },
        renamed: { item, id, spaceID in
            guard let login = try? JSONDecoder().decode(CredentialDescriptor.self, from: item.metadata) else {
                return nil
            }
            guard login.id != id || login.spaceID != spaceID else { return item }
            return try? CredentialKeychainCodec().item(
                for: BrowserCredential(
                    descriptor: login.moved(to: spaceID, as: id),
                    password: String(decoding: item.secret, as: UTF8.self)))
        },
        companion: { item, id, isSynchronizable in
            CredentialKeychainCodec().extrasItem(from: item, for: id, isSynchronizable: isSynchronizable)
        })
}

// MARK: - Types

/// What a companion item says in the open: its format, the login it belongs
/// to, and whether it keeps notes or a code.
private struct StoredExtrasMetadata: Codable {
    static let currentVersion = 1

    let version: Int
    let ownerID: UUID
    let summary: BrowserCredentialExtrasSummary
}

/// What a companion item keeps as its secret.
private struct StoredExtrasSecret: Codable {
    let notes: String?
    let codeLink: String?
}
