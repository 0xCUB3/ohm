import Foundation

/// The library's items of one kind, as everything reads them.
///
/// Devices that share iCloud may each bring a copy of one sign-in, with the
/// same password or an earlier one. None is deleted for it: the newest stands
/// for all of them wherever it is read, and the others are what it was before.
/// So whatever arrives, and in whichever order, every device shows the same.
struct CredentialLibrary: Sendable {
    // MARK: - Types

    /// One sign-in: the copy that stands for it, and the ones before it.
    struct Entry: Sendable {
        struct Copy: Sendable {
            let item: CredentialKeychainDescriptorItem
            let label: CredentialLibraryShelf.Label
        }

        let current: Copy
        let earlier: [Copy]

        var ids: [UUID] { ([current] + earlier).map(\.label.id) }
    }

    // MARK: - Variables

    let store: any CredentialKeychainStoring
    let prefix: String
    let shelf: CredentialLibraryShelf

    var service: String { CredentialKeychainNamespace.service(prefix: prefix) + shelf.suffix }
    var companionService: String? {
        shelf.companionSuffix.map { CredentialKeychainNamespace.service(prefix: prefix) + $0 }
    }

    // MARK: - Actions - Reading

    /// Every sign-in, those behind a lock now included.
    func entries() async throws -> [Entry] { settled(try await store.descriptorItems(in: service)) }

    /// The sign-ins as the person may see them now. A copy saved behind a lock
    /// stands for none until its Space opens.
    func shown(under locks: CredentialSpaceLocks) async throws -> [Entry] {
        let items = try await store.descriptorItems(in: service)
        guard !items.isEmpty else { return [] }
        let spaces = Set(items.compactMap { shelf.label($0.account, $0.metadata)?.spaceID })
        guard !spaces.isEmpty else { return [] }
        let locks = await locks(spaces)
        return settled(items, hiding: Set(spaces.filter { locks[$0] == .locked }))
    }

    func settled(_ items: [CredentialKeychainDescriptorItem], hiding locked: Set<UUID> = []) -> [Entry] {
        var copies: [UUID: Entry.Copy] = [:]
        for item in items {
            guard let label = shelf.label(item.account, item.metadata), !locked.contains(label.spaceID) else {
                continue
            }
            let copy = Entry.Copy(item: item, label: label)
            if let other = copies[label.id], !Self.stands(copy, before: other) { continue }
            copies[label.id] = copy
        }
        let groups = Dictionary(grouping: copies.values) { copy in
            copy.label.namesPerson ? copy.label.subject : Data(copy.label.id.uuidString.utf8)
        }
        return groups.values.compactMap { group in
            let ordered = group.sorted(by: Self.stands)
            return ordered.first.map { Entry(current: $0, earlier: Array(ordered.dropFirst())) }
        }
    }

    /// The item named `id`, whichever of its copies stands for it.
    func item(_ id: UUID) async throws -> CredentialKeychainItem? {
        try await store.items(account: Self.account(of: id), in: service).compactMap { item in
            shelf.label(item.account, item.metadata).map { (item, $0) }
        }.sorted { left, right in
            left.1.precedes(right.1) || !right.1.precedes(left.1) && left.0.isSynchronizable
        }.first?.0
    }

    /// What is beside `item`.
    func companion(of item: CredentialKeychainItem) async throws -> CredentialKeychainItem? {
        guard let companionService else { return nil }
        let found = try await store.items(account: item.account, in: companionService)
        return found.first { $0.isSynchronizable == item.isSynchronizable } ?? found.first
    }

    static func account(of id: UUID) -> String { id.uuidString.lowercased() }

    private static func stands(_ copy: Entry.Copy, before other: Entry.Copy) -> Bool {
        if copy.label.precedes(other.label) { return true }
        return !other.label.precedes(copy.label) && copy.item.isSynchronizable && !other.item.isSynchronizable
    }
}
