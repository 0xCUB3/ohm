import Foundation

/// A saved sign-in an agent could use on a page, without its secrets.
public struct VaultAccountCandidate: Equatable, Sendable {
    public let id: UUID
    public let account: String
    public let lastUsedAt: Date?

    public init(id: UUID, account: String, lastUsedAt: Date?) {
        self.id = id
        self.account = account
        self.lastUsedAt = lastUsedAt
    }

    /// The one to use: the account the person named, the only one, or the one used last. Nothing else
    /// decides between several, so the person is asked.
    public static func choice(
        from candidates: [VaultAccountCandidate], named account: String?
    ) throws -> VaultAccountCandidate {
        let account = account?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matching =
            account.isEmpty
            ? candidates : candidates.filter { $0.account.caseInsensitiveCompare(account) == .orderedSame }
        guard !matching.isEmpty else {
            throw OhmVaultError.noSavedAccount(others: Array(Set(candidates.map(\.account))).sorted())
        }
        // Several ways in to one account are no choice between accounts.
        let isOneAccount = Set(matching.map { $0.account.lowercased() }).count == 1
        let used = matching.filter { $0.lastUsedAt != nil }.sorted {
            ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast)
        }
        guard let last = used.first else {
            if isOneAccount { return matching[0] }
            throw OhmVaultError.severalAccounts(Array(Set(matching.map(\.account))).sorted())
        }
        guard isOneAccount || used.count == 1 || used[0].lastUsedAt != used[1].lastUsedAt else {
            throw OhmVaultError.severalAccounts(matching.map(\.account).sorted())
        }
        return last
    }
}

/// One use of a saved sign-in, in words for the chat. It names the site and the account, never a secret.
public struct VaultUse: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case signIn(method: String)
        case newPassword
    }

    public let kind: Kind
    public let site: String
    public let account: String

    public init(kind: Kind, site: String, account: String) {
        self.kind = kind
        self.site = site
        self.account = account
    }
}
