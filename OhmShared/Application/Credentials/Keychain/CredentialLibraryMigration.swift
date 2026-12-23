import Foundation

// MARK: - Types

/// One kind of secret that builds before the library filed under each Space.
struct CredentialLibraryShelf: Sendable {
    // MARK: - Types

    /// What an item says in the open, as far as moving it asks.
    struct Label: Sendable {
        let id: UUID
        let spaceID: UUID
        /// What makes two items one secret, with the secret itself: a login's
        /// sites, account and kind, or a passkey's site and name.
        let subject: Data
        let updatedAt: Date
        /// Which of two copies of one secret is further along.
        var progress: UInt32 = 0
    }

    // MARK: - Variables

    /// What its services end in, after a Space's or the library's own.
    let suffix: String
    /// What the services of what it holds beside each item end in, if any.
    let companionSuffix: String?
    /// What an item's open part says, or nil for one this build can't read,
    /// which stays where it is.
    let label: @Sendable (_ account: String, _ metadata: Data) -> Label?
    /// The item under another name, as saved in another Space.
    let renamed: @Sendable (CredentialKeychainItem, _ id: UUID, _ spaceID: UUID) -> CredentialKeychainItem?
    /// What it holds beside an item, under the item's new name and iCloud choice.
    let companion: @Sendable (CredentialKeychainItem, _ id: UUID, _ isSynchronizable: Bool) -> CredentialKeychainItem?
}

/// Moves what builds before the library filed under each Space into it, the
/// Spaces that are gone included.
///
/// Each item is settled by itself, by a rule that reads only what is stored:
///
/// - One the library has under its name with the same secret is there already.
/// - One that an older build on another device changed since it was settled
///   takes the place of its own earlier form.
/// - One whose secret the library has under another name is that one.
/// - Anything else is added: under its own name, or where that holds another
///   secret, under a name made from where it was, which every device makes the
///   same.
///
/// An item only this device has is removed from its Space once the library
/// reads back the same. One in iCloud stays for devices whose builds read only
/// Spaces, with a note that it was settled. So whatever stops the move, or
/// whichever device makes it, starting again ends the same, and no secret is
/// ever only on its way.
struct CredentialLibraryMigration: Sendable {
    // MARK: - Types

    /// An item where a Space kept it, with what was beside it.
    private struct Filed {
        let item: CredentialKeychainItem
        let companion: CredentialKeychainItem?
        let label: CredentialLibraryShelf.Label
        let service: String

        /// What its note goes by.
        var place: String { CredentialLibraryMigration.place(of: item.account, in: service) }

        /// The name its secret takes where its own holds another.
        var otherID: UUID {
            let space = service.split(separator: ".").compactMap { UUID(uuidString: String($0)) }.last ?? label.spaceID
            var name = label.id.uuid
            withUnsafeMutableBytes(of: &name) { name in
                withUnsafeBytes(of: space.uuid) { space in for index in name.indices { name[index] ^= space[index] } }
            }
            return UUID(uuid: name)
        }
    }

    /// What the library holds, as it fills.
    private struct Shelved {
        var item: CredentialKeychainItem
        var companion: CredentialKeychainItem?
        var label: CredentialLibraryShelf.Label
    }

    /// Where an item that stays in iCloud went, and how new it was then.
    struct Note: Codable {
        let id: UUID
        let updatedAt: Date
    }

    enum Failure: Error { case changedMeanwhile, readBackDiffers }

    // MARK: - Variables

    let store: any CredentialKeychainStoring
    let prefix: String
    let shelf: CredentialLibraryShelf
    let locks: CredentialSpaceLocks

    private var library: String { CredentialKeychainNamespace.service(prefix: prefix) + shelf.suffix }
    private var companions: String? {
        shelf.companionSuffix.map { CredentialKeychainNamespace.service(prefix: prefix) + $0 }
    }
    private var settled: String { CredentialKeychainNamespace.settledService(prefix: prefix) + shelf.suffix }

    // MARK: - Actions - Moving

    /// Settles every item Spaces still keep. One that can't be settled now
    /// stays where it is, keeps none of the others back, and is thrown for once
    /// they are done.
    func run() async throws {
        let notes = try await notes()
        let filed = try await filed(after: notes)
        guard !filed.isEmpty else { return }
        let beside = try await companions(in: companions)
        var shelved: [UUID: Shelved] = [:]
        for item in try await store.items(in: library) {
            guard let label = shelf.label(item.account, item.metadata) else { continue }
            shelved[label.id] = Shelved(item: item, companion: beside[item.account], label: label)
        }
        let locks = await locks(Set(filed.map(\.label.spaceID) + shelved.values.map(\.label.spaceID)))
        var failure: (any Error)?
        for item in filed {
            do {
                try await settle(item, wasSettled: notes[item.place] != nil, in: &shelved, locks: locks)
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }

    private func settle(
        _ filed: Filed, wasSettled: Bool, in shelved: inout [UUID: Shelved], locks: [UUID: CredentialSpaceLock]
    ) async throws {
        var id = filed.label.id
        var isEdit = false
        if let own = shelved[id], !holds(own, filed) {
            isEdit = wasSettled && filed.item.isSynchronizable && filed.label.updatedAt > own.label.updatedAt
            if !isEdit { id = filed.otherID }
        }
        if shelved[id] == nil {
            id = shelved.filter { holds($0.value, filed) }.keys.min { $0.uuidString < $1.uuidString } ?? id
        }
        let kept = shelved[id]
        // Never let go of a secret whose place another has taken.
        if let kept, !isEdit, !holds(kept, filed) { throw Failure.changedMeanwhile }
        let home =
            kept.map { CredentialSpaceLock.home(of: $0.label.spaceID, or: filed.label.spaceID, locks: locks) }
            ?? filed.label.spaceID
        let isNew = kept == nil || isEdit
        let source = isNew || filed.label.progress > (kept?.label.progress ?? 0) ? filed.item : kept?.item ?? filed.item
        guard let wanted = shelf.renamed(source, id, home) else { return }
        // What is beside it goes first, so no stop leaves a login without it.
        var companion = kept?.companion
        if let own = filed.companion, let companions, isNew || companion == nil {
            companion = shelf.companion(own, id, wanted.isSynchronizable)
            if let companion { try await put(companion, over: kept?.companion, in: companions) }
        }
        if wanted != kept?.item { try await put(wanted, over: kept?.item, in: library) }
        guard let label = shelf.label(wanted.account, wanted.metadata) else { return }
        shelved[id] = Shelved(item: wanted, companion: companion, label: label)
        try await leave(filed, as: id)
    }

    /// Lets go of where the item was, or notes where one that stays went.
    private func leave(_ filed: Filed, as id: UUID) async throws {
        if filed.item.isSynchronizable {
            let note = try JSONEncoder().encode(Note(id: id, updatedAt: filed.label.updatedAt))
            return try await store.upsert(
                CredentialKeychainItem(account: filed.place, metadata: note, secret: Data(), isSynchronizable: true),
                in: settled)
        }
        if let companion = filed.companion, let suffix = shelf.companionSuffix {
            try await store.remove(companion, in: filed.service + suffix)
        }
        try await store.remove(filed.item, in: filed.service + shelf.suffix)
    }

    /// Writes `item` where the library has `known`, and reads it back.
    private func put(
        _ item: CredentialKeychainItem, over known: CredentialKeychainItem?, in service: String
    ) async throws {
        let current = try await store.item(account: item.account, in: service)
        // A move that stopped may have come this far already.
        guard current != item else { return }
        guard current == known else { throw Failure.changedMeanwhile }
        try await store.upsert(item, in: service)
        guard try await store.item(account: item.account, in: service) == item else { throw Failure.readBackDiffers }
    }

    // MARK: - Actions - Deleting

    /// Deletes what Spaces still keep in iCloud of the secret `id`, which the
    /// person deleted. Its notes stay, so a device that hears of this in
    /// another order doesn't bring it back.
    func forget(_ id: UUID) async throws {
        let notes = try await notes()
        for service in try await services() {
            for item in try await store.descriptorItems(in: service + shelf.suffix) {
                let place = Self.place(of: item.account, in: service)
                guard let label = shelf.label(item.account, item.metadata), (notes[place]?.id ?? label.id) == id
                else { continue }
                if notes[place] == nil {
                    try await store.upsert(
                        CredentialKeychainItem(
                            account: place,
                            metadata: try JSONEncoder().encode(Note(id: id, updatedAt: label.updatedAt)),
                            secret: Data(), isSynchronizable: item.isSynchronizable), in: settled)
                }
                try await store.delete(account: item.account, in: service + shelf.suffix)
                if let suffix = shelf.companionSuffix {
                    try await store.delete(account: item.account, in: service + suffix)
                }
            }
        }
    }

    // MARK: - Actions - Reading

    /// Whether what the library has is all the Space's item holds.
    private func holds(_ shelved: Shelved, _ filed: Filed) -> Bool {
        filed.label.subject == shelved.label.subject && filed.item.secret == shelved.item.secret
            && (filed.companion == nil || shelved.companion == nil
                || filed.companion?.secret == shelved.companion?.secret)
    }

    /// The Spaces' services, without what each shelf adds.
    private func services() async throws -> [String] {
        let end = ".credential" + shelf.suffix
        return try await store.services(withPrefix: CredentialKeychainNamespace.spacesPrefix(prefix))
            .filter { $0.hasSuffix(end) }.map { String($0.dropLast(shelf.suffix.count)) }
    }

    private func notes() async throws -> [String: Note] {
        try await store.descriptorItems(in: settled).reduce(into: [:]) { notes, item in
            notes[item.account] = try? JSONDecoder().decode(Note.self, from: item.metadata)
        }
    }

    private func companions(in service: String?) async throws -> [String: CredentialKeychainItem] {
        guard let service else { return [:] }
        return Dictionary(try await store.items(in: service).map { ($0.account, $0) }) { first, _ in first }
    }

    /// Everything Spaces keep that isn't settled, in an order every device
    /// takes: what is in iCloud first, then what is furthest along and newest.
    /// A Space with nothing left to settle has none of its secrets read.
    private func filed(after notes: [String: Note]) async throws -> [Filed] {
        var filed: [Filed] = []
        func isSettled(_ account: String, _ label: CredentialLibraryShelf.Label, in service: String) -> Bool {
            notes[Self.place(of: account, in: service)].map { $0.updatedAt >= label.updatedAt } ?? false
        }
        for service in try await services() {
            let labels = try await store.descriptorItems(in: service + shelf.suffix).compactMap { item in
                shelf.label(item.account, item.metadata).map { (item, $0) }
            }
            guard labels.contains(where: { !$0.0.isSynchronizable || !isSettled($0.0.account, $0.1, in: service) })
            else { continue }
            let beside = try await companions(in: shelf.companionSuffix.map { service + $0 })
            for item in try await store.items(in: service + shelf.suffix) {
                guard let label = shelf.label(item.account, item.metadata),
                    !item.isSynchronizable || !isSettled(item.account, label, in: service)
                else { continue }
                filed.append(Filed(item: item, companion: beside[item.account], label: label, service: service))
            }
        }
        return filed.sorted { left, right in
            if left.item.isSynchronizable != right.item.isSynchronizable { return left.item.isSynchronizable }
            if left.label.progress != right.label.progress { return left.label.progress > right.label.progress }
            if left.label.updatedAt != right.label.updatedAt { return left.label.updatedAt > right.label.updatedAt }
            return left.place < right.place
        }
    }

    private static func place(of account: String, in service: String) -> String { "\(service)/\(account)" }
}
