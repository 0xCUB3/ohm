import Foundation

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
