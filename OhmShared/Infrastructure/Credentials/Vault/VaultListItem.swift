import Foundation
import OhmCore

/// A saved login or passkey as Passwords lists it, without its secrets.
struct VaultListItem: Identifiable, Sendable {
    // MARK: - Variables

    let id: UUID
    let title: String
    let username: String
    let sites: [CredentialOrigin]
    let isPasskey: Bool
    let hasCode: Bool
    let hasNotes: Bool
    /// When the password last changed, or the passkey was made. It tells two passwords for one
    /// account apart.
    let changedAt: Date
    let createdAt: Date
    /// What a search looks in.
    private let searchText: String

    // MARK: - Initializers

    init(_ descriptor: CredentialDescriptor, extras: BrowserCredentialExtrasSummary?) {
        self.init(
            id: descriptor.id, title: descriptor.displayName ?? descriptor.origin.host, username: descriptor.username,
            sites: descriptor.origins, isPasskey: false, hasCode: extras?.hasCode ?? false,
            hasNotes: extras?.hasNotes ?? false, changedAt: descriptor.passwordChangedAt ?? descriptor.createdAt,
            createdAt: descriptor.createdAt)
    }

    init(_ passkey: VaultPasskeyMetadata) {
        self.init(
            id: passkey.id, title: passkey.rpId, username: passkey.userName,
            sites: [URL(string: "https://\(passkey.rpId)").flatMap(CredentialOrigin.init(url:))].compactMap { $0 },
            isPasskey: true, hasCode: false, hasNotes: false, changedAt: passkey.createdAt,
            createdAt: passkey.createdAt)
    }

    private init(
        id: UUID, title: String, username: String, sites: [CredentialOrigin], isPasskey: Bool, hasCode: Bool,
        hasNotes: Bool, changedAt: Date, createdAt: Date
    ) {
        self.id = id
        self.title = title
        self.username = username
        self.sites = sites
        self.isPasskey = isPasskey
        self.hasCode = hasCode
        self.hasNotes = hasNotes
        self.changedAt = changedAt
        self.createdAt = createdAt
        searchText = ([title, username] + sites.map(\.description)).joined(separator: "\n")
    }

    // MARK: - Actions - Listing

    /// The items a search for `query` finds, all of them for an empty one.
    static func matches(for query: String, in items: [VaultListItem]) -> [VaultListItem] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? items : items.filter { $0.searchText.localizedCaseInsensitiveContains(query) }
    }

    /// By title, then username, then newest first.
    func precedes(_ other: VaultListItem) -> Bool {
        for (mine, theirs) in [(title, other.title), (username, other.username)] {
            let order = mine.localizedCaseInsensitiveCompare(theirs)
            if order != .orderedSame { return order == .orderedAscending }
        }
        return changedAt > other.changedAt
    }
}
