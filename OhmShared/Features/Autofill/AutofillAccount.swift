import Foundation
import OhmCore

/// A saved login or passkey a sign-in field may offer, with what decides its
/// place among the others.
struct AutofillAccount: Equatable {
    // MARK: - Variables

    let id: UUID
    let mark: AutofillMark
    let username: String
    /// The host the account was saved for.
    let host: String
    /// The name a login without a username goes by.
    let name: String?
    let usedAt: Date
    /// Who the account signs in with, for one the person has elsewhere.
    var provider: CredentialProvider?

    var title: String {
        provider.map { String(localized: "Continue with \($0.title)") } ?? username.nilIfEmpty ?? name ?? host
    }

    /// What the account signs in with, or which one it is of a provider's.
    var detail: String { provider == nil ? mark.name : username.nilIfEmpty ?? host }

    // MARK: - Initializers

    init(_ login: CredentialDescriptor, as mark: AutofillMark = .password) {
        id = login.id
        provider = login.scope.provider
        self.mark = provider == nil ? mark : .provider
        username = login.username
        host = login.origin.host
        name = login.displayName
        usedAt = login.lastUsedAt ?? login.createdAt
    }

    init(_ passkey: VaultPasskeyMetadata) {
        id = passkey.id
        mark = .passkey
        username = passkey.userName
        host = passkey.rpId
        name = passkey.userDisplayName.nilIfEmpty
        usedAt = passkey.lastUsedAt ?? passkey.createdAt
    }

    init(id: UUID, mark: AutofillMark, username: String, host: String, name: String?, usedAt: Date) {
        self.id = id
        self.mark = mark
        self.username = username
        self.host = host
        self.name = name
        self.usedAt = usedAt
    }

    // MARK: - Actions - Order

    /// `accounts`, best match first: the one the person chose on the step
    /// before this one, then the ones whose username the page already holds.
    /// Passkeys come before passwords, logins saved for this very site before
    /// ones saved for another of theirs, and then the last used comes first.
    static func ranked(_ accounts: [AutofillAccount], for request: BrowserCredentialFillRequest) -> [AutofillAccount] {
        accounts.sorted { left, right in
            for test in [
                { $0.id == request.chosenCredentialID },
                { account in
                    request.usernameHint.map { account.username.caseInsensitiveCompare($0) == .orderedSame } ?? false
                },
                { $0.mark == .passkey },
                { $0.host == request.origin.host },
            ] as [(AutofillAccount) -> Bool] where test(left) != test(right) {
                return test(left)
            }
            guard left.usedAt == right.usedAt else { return left.usedAt > right.usedAt }
            return left.title.localizedStandardCompare(right.title) == .orderedAscending
        }
    }
}
