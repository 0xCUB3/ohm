import Foundation

enum BrowserCredentialScope: Codable, Equatable, Hashable, Sendable {
    case webForm
    case httpBasic(realm: String?)
    case httpDigest(realm: String?)
    /// NTLM, which has no realm: one sign-in answers the whole server.
    case httpNTLM

    var isHTTPAuthentication: Bool {
        switch self {
        case .webForm:
            false
        case .httpBasic, .httpDigest, .httpNTLM:
            true
        }
    }
}
