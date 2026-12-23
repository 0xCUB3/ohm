import Foundation

extension KeychainCredentialVault {
    /// The vault over the Keychain, which asks `core` which saved passwords
    /// fill a page and which Spaces are locked.
    init(
        core: OhmKernel,
        servicePrefix: String = CredentialKeychainNamespace.productionPrefix
    ) {
        self.init(
            store: SecurityCredentialKeychainStore(),
            servicePrefix: servicePrefix,
            locks: core.credentialLocks,
            fills: { page, saved in try core.fills(page, from: saved) }
        )
    }
}

extension OhmKernel {
    // MARK: - Actions - Locks

    /// The lock of each Space secrets were saved in, across the core's
    /// workspaces, as it is now.
    nonisolated var credentialLocks: CredentialSpaceLocks {
        { [weak self] spaceIDs in
            await MainActor.run {
                guard let self else { return Dictionary(uniqueKeysWithValues: spaceIDs.map { ($0, .locked) }) }
                let spaces = self.state.workspaces.values.flatMap(\.spaces.models)
                return Dictionary(
                    uniqueKeysWithValues: spaceIDs.map { id -> (UUID, CredentialSpaceLock) in
                        guard let space = spaces.first(where: { $0.id == id }) else { return (id, .gone) }
                        guard space.requiresAuthentication else { return (id, .open) }
                        return (id, self.state.spaceAccess[id]?.isUnlocked == true ? .unlocked : .locked)
                    })
            }
        }
    }
}
