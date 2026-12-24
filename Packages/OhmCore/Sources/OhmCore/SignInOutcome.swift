import Foundation

// MARK: - Types

/// How a page was signed in to, in words an agent may read: no secret is part of it.
public struct SignInWay: Codable, Equatable, Sendable {
    /// `password`, `passkey`, or who else's account it is, such as `Google`.
    public let method: String
    public let account: String

    public init(method: String, account: String) {
        self.method = method
        self.account = account
    }

    /// What the person is asked before it is used.
    public func request(to site: String) -> String {
        let account = account.isEmpty ? "" : " as \(account)"
        return switch method {
        case "password": "Sign in to \(site)\(account)"
        case "passkey": "Sign in to \(site)\(account) with a passkey"
        default: "Sign in to \(site) with \(method)\(account)"
        }
    }

    /// The way as one short phrase that doesn't spell out whose account it is.
    public var hint: String {
        let parts = account.split(separator: "@", maxSplits: 1).map(String.init)
        guard let name = parts.first, let first = name.first else { return method }
        return "\(method), \(first)…\(parts.count > 1 ? "@\(parts[1])" : "")"
    }
}

/// What only the person can do before a sign-in goes on.
public enum SignInNeed: String, Codable, Sendable {
    /// Nothing Ohm keeps signs in here.
    case account
    /// A code the site sent them, or makes for them somewhere else.
    case code
    /// A check that they are a person.
    case check
    /// Letting the site into their account elsewhere for the first time, or for more than before.
    case consent
    /// Anything else the page asks for that Ohm can't tell.
    case page

    /// What the person is asked to do, in one sentence.
    public var request: String {
        switch self {
        case .account: "Sign in on the page to go on."
        case .code: "Enter the code the site asks for."
        case .check: "Pass the site’s check that you’re a person."
        case .consent: "Look at what the site asks for, and allow it if you want to."
        case .page: "Finish signing in on the page."
        }
    }
}

/// Where a sign-in an agent asked for stands.
public enum SignInOutcome: Equatable, Sendable {
    /// The page asks for no sign-in any more. The way is nil when it never did, or when the person signed in.
    case signedIn(SignInWay?)
    /// The person hasn't said that agents may use the saved sign-in `id` on `site`.
    case asksFirst(id: UUID, way: SignInWay, site: String)
    case needsPerson(SignInNeed)
}

/// What moves a sign-in on.
public enum SignInTurn: Equatable, Sendable {
    case begin(account: String?)
    /// The person let it use the saved sign-in it asked for.
    case allowed(UUID)
    /// The person did what it needed them for.
    case personDone
}
