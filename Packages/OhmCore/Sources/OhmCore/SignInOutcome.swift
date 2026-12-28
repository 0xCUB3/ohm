import Foundation

// MARK: - Types

/// What only the person can do before a sign-in goes on. Kept for archived chats and linked devices.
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

/// One field a login fill can target directly by snapshot ref.
public enum VaultLoginField: String, Codable, Equatable, Sendable {
    case username, password, code
}

/// Non-secret summary of a saved login or passkey that fits a page or one of its frames.
public struct VaultLoginOption: Codable, Equatable, Sendable {
    public let id: UUID
    public let site: String
    public let account: String
    public let fields: [String]
    public let provider: String?

    public init(id: UUID, site: String, account: String, fields: [String], provider: String? = nil) {
        self.id = id
        self.site = site
        self.account = account
        self.fields = fields
        self.provider = provider
    }
}

/// Result of listing or using a saved login/passkey through `browser_login`. Never carries secrets.
public enum VaultLoginResponse: Equatable, Sendable {
    case listed(options: [VaultLoginOption], hasMatchingPasskey: Bool)
    case asksFirst(id: UUID, site: String, summary: String)
    case filled(filled: [String], missed: [String], sent: Bool, urlChanged: Bool, url: String, note: String)
    case passkeyArmed(note: String)
}
