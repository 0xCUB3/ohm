import Foundation
import OhmCore

/// A saved way in to a site: a login, a passkey, or an account from elsewhere.
enum SavedSignIn: Equatable, Identifiable, Sendable {
    case login(CredentialDescriptor)
    case passkey(VaultPasskeyMetadata)
    case provider(CredentialDescriptor)

    // MARK: - Variables

    var id: UUID {
        switch self {
        case .login(let login), .provider(let login): login.id
        case .passkey(let passkey): passkey.id
        }
    }

    var account: String {
        switch self {
        case .login(let login), .provider(let login): login.username
        case .passkey(let passkey): passkey.userName
        }
    }

    var lastUsedAt: Date? {
        switch self {
        case .login(let login), .provider(let login): login.lastUsedAt
        case .passkey(let passkey): passkey.lastUsedAt
        }
    }

    /// The policy a passkey carries itself.
    var keptPolicy: VaultAgentPolicy? { if case .passkey(let passkey) = self { passkey.agentPolicy } else { nil } }

    /// The way in words an agent may read.
    var way: SignInWay {
        switch self {
        case .login: SignInWay(method: "password", account: account)
        case .passkey: SignInWay(method: "passkey", account: account)
        case .provider(let login): SignInWay(method: login.scope.provider?.title ?? "", account: account)
        }
    }

    // MARK: - Actions - Matching

    /// Whether it signs in to the site of `page`, on whichever of the site's hosts its sign-in is. A password
    /// still fills only where it was saved for, which filling checks.
    func signsIn(toSiteOf page: URL) -> Bool {
        switch self {
        case .login(let login), .provider(let login):
            login.origins.contains { VaultOriginMatcher.originsMatch(page.absoluteString, $0.description) }
        case .passkey(let passkey):
            (try? VaultOriginMatcher.validateRPID(passkey.rpId, forTabOrigin: page.absoluteString)) != nil
        }
    }

    /// Whether it can be used on `page` itself.
    func fits(_ page: URL) -> Bool {
        guard case .login(let login) = self else { return signsIn(toSiteOf: page) }
        return login.origins.contains {
            URL(string: $0.description).map {
                VaultOriginMatcher.matchesForAgentFill(credentialURL: $0, pageURL: page)
            } ?? false
        }
    }
}
