import Foundation

// MARK: - Saving

extension CredentialLibrary {
    enum Failure: Error { case changedMeanwhile, readBackDiffers }

    /// Writes `item`, over whatever its account has where it goes, and reads it
    /// back.
    func put(_ item: CredentialKeychainItem, in service: String) async throws {
        guard try await stored(item, in: service) != item else { return }
        try await store.upsert(item, in: service)
        guard try await stored(item, in: service) == item else { throw Failure.readBackDiffers }
    }

    /// What is stored now where `item` goes.
    func stored(_ item: CredentialKeychainItem, in service: String) async throws -> CredentialKeychainItem? {
        try await store.items(account: item.account, in: service).first {
            $0.isSynchronizable == item.isSynchronizable
        }
    }

    /// Whether what is saved as `id` belongs in iCloud: with syncing on, or
    /// where it is there already, since leaving takes it off every device. What
    /// this device alone had of it goes there first.
    func isInICloud(_ id: UUID, syncs: Bool) async throws -> Bool {
        let account = Self.account(of: id)
        let copies = try await store.items(account: account, in: service)
        let isThere = copies.contains(where: \.isSynchronizable)
        guard syncs || isThere else { return false }
        if let local = copies.first(where: { !$0.isSynchronizable }) { try await raise(local) }
        return true
    }

    /// Deletes the sign-in `id` for good, with every copy of it.
    func delete(_ id: UUID, forgetting migration: CredentialLibraryMigration, uses: CredentialUses) async throws {
        let ids = try await entries().first { $0.ids.contains(id) }?.ids ?? [id]
        for id in ids {
            // What older builds on other devices still read goes first, so
            // nothing brings it back from there.
            try await migration.forget(id)
            let account = Self.account(of: id)
            try await store.delete(account: account, in: service)
            if let companionService { try await store.delete(account: account, in: companionService) }
            try await uses.forget(id)
        }
    }

    // MARK: - Actions - iCloud

    /// Moves everything only this device has into iCloud, each by itself. One
    /// that can't go now stays, keeps none of the others back, and is thrown
    /// for once they are done.
    ///
    /// The copy in iCloud is written and read back before this device's own
    /// goes, so there is never a moment without one. Where iCloud has another
    /// secret under the same name, the older of the two takes a name of its
    /// own first, made from what it is, which every device makes the same.
    func raiseAll() async throws {
        var failure: (any Error)?
        // Looked for by name, so nothing is read when all of it is there.
        for local in try await store.descriptorItems(in: service) where !local.isSynchronizable {
            do {
                for item in try await store.items(account: local.account, in: service) where !item.isSynchronizable {
                    try await raise(item)
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    private func raise(_ local: CredentialKeychainItem) async throws {
        guard let label = shelf.label(local.account, local.metadata),
            let raised = shelf.rewritten(local, label.id, label.spaceID, true)
        else { return }
        let beside = try await companions(of: local.account)
        let raisedBeside = beside.local.flatMap { shelf.companion($0, label.id, true) }
        if let known = try await stored(raised, in: service), known != raised {
            guard let knownLabel = shelf.label(known.account, known.metadata) else { throw Failure.changedMeanwhile }
            let isNewer = label.precedes(knownLabel)
            let isSame =
                known.secret == local.secret && knownLabel.subject == label.subject
                && (beside.local == nil || beside.cloud == nil || beside.local?.secret == beside.cloud?.secret)
            if !isSame {
                try await setAside(
                    isNewer ? known : local, isNewer ? beside.cloud : beside.local, label: isNewer ? knownLabel : label)
            }
            if isSame || isNewer {
                if let raisedBeside, let companionService {
                    try await put(raisedBeside, in: companionService)
                } else if !isSame, let stale = beside.cloud, let companionService {
                    try await store.remove(stale, in: companionService)
                }
            }
            if isNewer { try await put(raised, in: service) }
        } else {
            if let raisedBeside, let companionService { try await put(raisedBeside, in: companionService) }
            try await put(raised, in: service)
        }
        if let own = beside.local, let companionService { try await store.remove(own, in: companionService) }
        // Changed meanwhile, it isn't what went to iCloud.
        guard try await stored(local, in: service) == local else { throw Failure.changedMeanwhile }
        try await store.remove(local, in: service)
    }

    /// Keeps the older of two secrets under one name in iCloud, under a name of
    /// its own.
    private func setAside(
        _ item: CredentialKeychainItem, _ companion: CredentialKeychainItem?, label: CredentialLibraryShelf.Label
    ) async throws {
        var name = label.id.uuid
        withUnsafeBytes(of: label.updatedAt.timeIntervalSince1970.bitPattern) { stamp in
            withUnsafeMutableBytes(of: &name) { name in for index in stamp.indices { name[8 + index] ^= stamp[index] } }
        }
        let id = UUID(uuid: name)
        guard let aside = shelf.rewritten(item, id, label.spaceID, true) else { throw Failure.changedMeanwhile }
        if let there = try await stored(aside, in: service) {
            guard there.secret == aside.secret else { throw Failure.changedMeanwhile }
            return
        }
        if let companion = companion.flatMap({ shelf.companion($0, id, true) }), let companionService {
            try await put(companion, in: companionService)
        }
        try await put(aside, in: service)
    }

    private func companions(
        of account: String
    ) async throws -> (local: CredentialKeychainItem?, cloud: CredentialKeychainItem?) {
        guard let companionService else { return (nil, nil) }
        let found = try await store.items(account: account, in: companionService)
        return (found.first { !$0.isSynchronizable }, found.first(where: \.isSynchronizable))
    }
}
