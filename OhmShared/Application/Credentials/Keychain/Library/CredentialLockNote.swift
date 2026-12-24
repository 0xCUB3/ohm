import Foundation

/// The Spaces that are locked now, as the app last knew, kept where the AutoFill
/// extension reads it: the locks themselves live with the core, which the
/// extension has no room for.
struct CredentialLockNote: Sendable {
    // MARK: - Static Variables

    private static let account = "locked-spaces"

    // MARK: - Variables

    let store: any CredentialKeychainStoring
    let service: String

    // MARK: - Initializers

    init(store: any CredentialKeychainStoring, prefix: String) {
        self.store = store
        service = CredentialKeychainNamespace.locksService(prefix: prefix)
    }

    // MARK: - Actions

    /// What a Space is, for a reader that knows only this.
    func locks(of spaceIDs: Set<UUID>) async -> [UUID: CredentialSpaceLock] {
        let locked = await locked()
        return spaceIDs.reduce(into: [:]) { $0[$1] = locked.contains($1) ? .locked : .open }
    }

    func write(_ locked: Set<UUID>) async throws {
        guard await self.locked() != locked else { return }
        try await store.upsert(
            CredentialKeychainItem(
                account: Self.account, metadata: try JSONEncoder().encode(locked), secret: Data(),
                isSynchronizable: false), in: service)
    }

    private func locked() async -> Set<UUID> {
        guard let item = try? await store.items(account: Self.account, in: service).first else { return [] }
        return (try? JSONDecoder().decode(Set<UUID>.self, from: item.metadata)) ?? []
    }
}
