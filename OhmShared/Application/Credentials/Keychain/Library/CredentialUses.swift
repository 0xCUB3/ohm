import Foundation

/// When this device last used each login and passkey, and how far it counted a
/// passkey's uses. It is kept apart from the secrets and never leaves the
/// device: a use that rewrote a login would send whatever password this device
/// still has over a newer one another device saved.
struct CredentialUses: Sendable {
    // MARK: - Types

    struct Use: Codable, Equatable, Sendable {
        var at: Date
        var count: UInt32?
    }

    // MARK: - Variables

    let store: any CredentialKeychainStoring
    let service: String

    // MARK: - Initializers

    init(store: any CredentialKeychainStoring, prefix: String) {
        self.store = store
        service = CredentialKeychainNamespace.usesService(prefix: prefix)
    }

    // MARK: - Actions

    func all() async -> [UUID: Use] {
        ((try? await store.descriptorItems(in: service)) ?? []).reduce(into: [:]) { uses, item in
            guard let id = UUID(uuidString: item.account) else { return }
            uses[id] = try? JSONDecoder().decode(Use.self, from: item.metadata)
        }
    }

    func of(_ id: UUID) async -> Use? {
        guard let item = try? await store.items(account: CredentialLibrary.account(of: id), in: service).first
        else { return nil }
        return try? JSONDecoder().decode(Use.self, from: item.metadata)
    }

    func note(_ use: Use, of id: UUID) async throws {
        try await store.upsert(
            CredentialKeychainItem(
                account: CredentialLibrary.account(of: id), metadata: try JSONEncoder().encode(use), secret: Data(),
                isSynchronizable: false), in: service)
    }

    func forget(_ id: UUID) async throws { try await store.delete(account: CredentialLibrary.account(of: id), in: service) }
}
