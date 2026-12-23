import Foundation

enum BrowserCredentialScope: Codable, Equatable, Hashable, Sendable {
    case webForm
    case httpBasic(realm: String?)
    case httpDigest(realm: String?)
    /// NTLM, which has no realm: one sign-in answers the whole server.
    case httpNTLM
    /// An account the person has elsewhere, which keeps no password. Builds
    /// that don't know it leave the login alone and out of every list.
    case provider(CredentialProvider)

    var isHTTPAuthentication: Bool {
        switch self {
        case .webForm, .provider:
            false
        case .httpBasic, .httpDigest, .httpNTLM:
            true
        }
    }

    var provider: CredentialProvider? {
        if case .provider(let provider) = self { provider } else { nil }
    }
}

/// The company or organization whose account signs in to a site, and the way
/// there: the page of the site that led to it and what the person pressed.
struct CredentialProvider: Codable, Equatable, Hashable, Sendable {
    // MARK: - Variables

    /// A `SignInProvider`'s name, or the host that signs the person in.
    let name: String
    var page: String?
    var control: String?

    /// The company as people name it, or the host.
    var title: String { known?.title ?? name }
    var known: SignInProvider? { SignInProvider.named(name) }

    /// Where it signs people in: a host, and the start of a path where the
    /// host does more than that.
    var addresses: [String] { known?.addresses ?? [name] }

    /// The words a site's button for it may carry. A host is known by its
    /// organization's name too.
    var names: [String] {
        if let known { return [known.title] }
        let labels = name.split(separator: ".").map(String.init)
        return [name] + (labels.count > 1 ? [labels[labels.count - 2]] : [])
    }

    // MARK: - Actions - Matching

    /// Whether `host` is where it signs people in.
    func signsIn(at host: String) -> Bool {
        addresses.contains { address in
            let place = address.split(separator: "/", maxSplits: 1).first.map(String.init) ?? address
            return host == place || host.hasSuffix(".\(place)")
        }
    }
}
