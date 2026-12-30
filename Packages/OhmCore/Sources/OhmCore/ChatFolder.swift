import Foundation

/// What the person chose for the chats of one folder. Each value is nil while it is what other chats have.
public struct ChatFolderSettings: Codable, Sendable, Hashable {
    // MARK: - Variables

    public var name: String?
    public var symbol: String?
    public var providerID: String?
    public var modelID: String?
    public var effortID: String?
    /// How far agents go without asking in the folder's chats.
    public var dial: TrustDialMode?
    /// Whether the person took the folder off the list. Its chats stay, in no folder there.
    public var isRemoved: Bool?

    // MARK: - Initializers

    public init() {}
}

/// A folder chats work in, as the Mac that has it tells a linked device.
public struct ChatFolder: Codable, Sendable, Hashable {
    // MARK: - Variables

    public let path: String
    /// The same for two checkouts of one repository, and nothing to read it by: a digest of where it is hosted.
    public var repository: String?
    /// The sanitized origin for issue and pull request links, when known to the host.
    public var webRepository: ChatRepository?
    /// Deterministic root commit SHA fallback for originless or mirrored repositories.
    public var rootCommitSHA: String?
    /// The folder's own icon as a small PNG.
    public var icon: Data?
    /// The files in it that tell agents its rules.
    public var rules: [String]
    public var settings: ChatFolderSettings

    // MARK: - Initializers

    public init(
        path: String, repository: String? = nil, webRepository: ChatRepository? = nil, icon: Data? = nil,
        rules: [String] = [], settings: ChatFolderSettings = ChatFolderSettings(), rootCommitSHA: String? = nil
    ) {
        self.path = path
        self.repository = repository
        self.webRepository = webRepository
        self.rootCommitSHA = rootCommitSHA
        self.icon = icon
        self.rules = rules
        self.settings = settings
    }
}
