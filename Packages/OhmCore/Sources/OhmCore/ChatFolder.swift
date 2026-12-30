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
    /// Opaque digest used to group matching checkouts independently of the optional web destination.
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

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decode(String.self, forKey: .path)
        repository = try values.decodeIfPresent(String.self, forKey: .repository)
        // An unfamiliar forge or invalid destination disables links without losing the peer's folder list.
        webRepository = try? values.decodeIfPresent(ChatRepository.self, forKey: .webRepository)
        rootCommitSHA = try values.decodeIfPresent(String.self, forKey: .rootCommitSHA)
        icon = try values.decodeIfPresent(Data.self, forKey: .icon)
        rules = try values.decode([String].self, forKey: .rules)
        settings = try values.decode(ChatFolderSettings.self, forKey: .settings)
    }
}
