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
            syncs: { PasswordSync.isOn },
            changed: SavedSignInWatch.changed,
            fills: { page, saved in try core.fills(page, from: saved) }
        )
    }
}

extension OhmKernel {
    // MARK: - Actions - Locks

    /// The lock of every Space, as it is now.
    @MainActor var spaceLocks: [UUID: CredentialSpaceLock] {
        state.workspaces.values.flatMap(\.spaces.models).reduce(into: [:]) { locks, space in
            locks[space.id] =
                !space.requiresAuthentication
                ? .open : state.spaceAccess[space.id]?.isUnlocked == true ? .unlocked : .locked
        }
    }

    /// The lock of each Space secrets were saved in, across the core's
    /// workspaces, as it is now.
    nonisolated var credentialLocks: CredentialSpaceLocks {
        { [weak self] spaceIDs in
            await MainActor.run {
                guard let self else { return Dictionary(uniqueKeysWithValues: spaceIDs.map { ($0, .locked) }) }
                let locks = self.spaceLocks
                return Dictionary(uniqueKeysWithValues: spaceIDs.map { ($0, locks[$0] ?? .gone) })
            }
        }
    }
}
