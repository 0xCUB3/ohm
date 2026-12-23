import Foundation

/// One kind of secret in the library: logins, or passkeys.
struct CredentialLibraryShelf: Sendable {
    // MARK: - Types

    /// What an item says in the open, as far as filing it asks.
    struct Label: Sendable {
        let id: UUID
        let spaceID: UUID
        /// What makes two items one person's sign-in at one place: a login's
        /// sites, account and kind, or a passkey's site and name.
        let subject: Data
        /// Whether `subject` says who signs in, so two items that share it are
        /// one. A login without a user name could be anyone's.
        var namesPerson = true
        /// When its secret was new.
        let changedAt: Date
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
    /// The item under another name, as saved in another Space, and in iCloud or
    /// not.
    let rewritten:
        @Sendable (CredentialKeychainItem, _ id: UUID, _ spaceID: UUID, _ isSynchronizable: Bool) ->
            CredentialKeychainItem?
    /// What it holds beside an item, under the item's new name and iCloud choice.
    let companion: @Sendable (CredentialKeychainItem, _ id: UUID, _ isSynchronizable: Bool) -> CredentialKeychainItem?
}

extension CredentialLibraryShelf.Label {
    /// A login's.
    init?(login account: String, metadata: Data) {
        guard let login = try? JSONDecoder().decode(SavedLoginHeader.self, from: metadata),
            login.id.uuidString.lowercased() == account
        else { return nil }
        self.init(
            id: login.id, spaceID: login.spaceID, subject: login.subject, namesPerson: !login.username.isEmpty,
            changedAt: login.changedAt, updatedAt: login.updatedAt)
    }

    /// Whether this copy stands for one sign-in before `other`: the one further
    /// along, then the one with the newer secret, then the one changed last.
    /// What decides is only what is stored, so every device chooses alike.
    func precedes(_ other: Self) -> Bool {
        if progress != other.progress { return progress > other.progress }
        if changedAt != other.changedAt { return changedAt > other.changedAt }
        if updatedAt != other.updatedAt { return updatedAt > other.updatedAt }
        return id.uuidString < other.id.uuidString
    }
}
