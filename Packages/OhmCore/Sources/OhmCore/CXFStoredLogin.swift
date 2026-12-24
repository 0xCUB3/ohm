import Foundation

/// A login as the vault keeps it, for an import to compare incoming ones with. It only ever gains what
/// an incoming login adds: a password or verification code it has is never replaced.
public struct CXFStoredLogin: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    // MARK: - Variables

    public let id: UUID
    public let username: String
    public private(set) var origins: [String]
    public private(set) var password: String
    public private(set) var codeLink: String?
    public private(set) var notes: String

    public var description: String {
        "CXFStoredLogin(id: \(id), origins: \(origins.count), hasPassword: \(!password.isEmpty), hasCode: \(codeLink != nil))"
    }

    public var debugDescription: String { description }

    // MARK: - Initializers

    public init(
        id: UUID, origins: [String], username: String, password: String, codeLink: String? = nil, notes: String = ""
    ) {
        self.id = id
        self.origins = origins
        self.username = username
        self.password = password
        self.codeLink = codeLink
        self.notes = notes
    }

    init(id: UUID, _ login: CXFImportedLogin) {
        self.init(
            id: id, origins: login.origins, username: login.username, password: login.password ?? "",
            codeLink: login.totp?.otpauthURI(), notes: login.notes ?? "")
    }

    // MARK: - Actions - Merging

    /// The login with what `incoming` adds to it, which is the login itself when it already keeps
    /// everything. Nil when they aren't one account, when their passwords or codes differ, or when one
    /// login can't hold both, so each has to be kept.
    public func adding(_ incoming: CXFImportedLogin, limits: CXFVaultLimits) -> CXFStoredLogin? {
        guard username == incoming.username, origins.contains(where: incoming.origins.contains) else { return nil }
        let incomingPassword = incoming.password ?? ""
        guard password.isEmpty || incomingPassword.isEmpty || password == incomingPassword else { return nil }
        guard Self.isSameCode(codeLink, incoming.totp) else { return nil }

        var merged = self
        if password.isEmpty { merged.password = incomingPassword }
        if codeLink == nil { merged.codeLink = incoming.totp?.otpauthURI() }
        for origin in incoming.origins where !merged.origins.contains(origin) { merged.origins.append(origin) }
        let incomingNotes = incoming.notes ?? ""
        if !incomingNotes.isEmpty, !notes.contains(incomingNotes) {
            merged.notes = notes.isEmpty ? incomingNotes : notes + "\n\n" + incomingNotes
        }
        let fits =
            merged.origins.count <= max(origins.count, limits.maximumOrigins)
            && merged.notes.count <= max(notes.count, limits.maximumNotesLength)
        return fits ? merged : nil
    }

    /// Whether a stored code link and an incoming code make the same codes, or only one of them exists.
    private static func isSameCode(_ link: String?, _ incoming: VaultTOTPConfiguration?) -> Bool {
        guard let link, let incoming else { return true }
        guard let stored = VaultTOTPConfiguration(otpauthURI: link) else { return false }
        return stored.secret == incoming.secret && stored.algorithm == incoming.algorithm
            && stored.digits == incoming.digits && stored.period == incoming.period
    }
}

// MARK: - Types

/// What one login in the vault can hold, and how the vault spells a website.
public struct CXFVaultLimits: Sendable {
    public let maximumOrigins: Int
    public let maximumNotesLength: Int
    /// The vault's own spelling of an origin, or nil for one it can't keep. Without it, a site spelled
    /// another way would look new on every import.
    public let canonicalOrigin: @Sendable (String) -> String?

    public init(
        maximumOrigins: Int, maximumNotesLength: Int, canonicalOrigin: @escaping @Sendable (String) -> String?
    ) {
        self.maximumOrigins = maximumOrigins
        self.maximumNotesLength = maximumNotesLength
        self.canonicalOrigin = canonicalOrigin
    }
}
