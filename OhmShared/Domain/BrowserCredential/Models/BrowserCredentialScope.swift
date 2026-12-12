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

    var settingsLabel: String? {
        switch self {
        case .webForm:
            nil
        case .httpBasic(let realm):
            Self.httpAuthenticationLabel(method: String(localized: "HTTP Basic"), realm: realm)
        case .httpDigest(let realm):
            Self.httpAuthenticationLabel(method: String(localized: "HTTP Digest"), realm: realm)
        case .httpNTLM:
            Self.httpAuthenticationLabel(method: String(localized: "HTTP NTLM"), realm: nil)
        }
    }

    private static func httpAuthenticationLabel(method: String, realm: String?) -> String {
        guard let realm, !realm.isEmpty else {
            return String(localized: "\(method) authentication")
        }
        return String(localized: "\(method) · Realm “\(realm)”")
    }
}
