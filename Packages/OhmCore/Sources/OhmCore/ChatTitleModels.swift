import Foundation

/// A model that can name a chat, as a Mac offers it over Device Link: only
/// agents Ohm can run with every tool turned off.
public struct ChatTitleModel: Codable, Sendable, Hashable, Identifiable {
    public let providerID: String
    public let modelID: String
    public let title: String
    public let providerTitle: String
    /// Whether the provider's own catalog says the model is small or what it
    /// costs, so Automatic may pick it.
    public let isSmall: Bool

    public var id: String { "\(providerID)/\(modelID)" }

    public init(providerID: String, modelID: String, title: String, providerTitle: String, isSmall: Bool) {
        self.providerID = providerID
        self.modelID = modelID
        self.title = title
        self.providerTitle = providerTitle
        self.isSmall = isSmall
    }
}

/// Asks the Mac that runs a chat to name it, from the chat's first exchange
/// alone. Everything in it is untrusted text, cut short and cleared of
/// secrets before it leaves the device.
public struct ChatTitleRequest: Codable, Sendable, Equatable {
    // MARK: - Static Variables

    public static let maximumPromptLength = 600
    public static let maximumReplyLength = 400

    // MARK: - Variables

    /// The Mac's own session for the chat, which takes the title too.
    public let sessionID: UUID?
    public let prompt: String
    public let reply: String
    /// The provider the chat uses, whose own small model names it.
    public let providerID: String?

    // MARK: - Initializers

    public init(sessionID: UUID? = nil, prompt: String, reply: String, providerID: String? = nil) {
        self.sessionID = sessionID
        self.prompt = Self.excerpt(prompt, limit: Self.maximumPromptLength)
        self.reply = Self.excerpt(reply, limit: Self.maximumReplyLength)
        self.providerID = providerID
    }

    /// Reads a paired device's request under the same limits, whatever it sent.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sessionID: try values.decodeIfPresent(UUID.self, forKey: .sessionID),
            prompt: try values.decode(String.self, forKey: .prompt),
            reply: try values.decodeIfPresent(String.self, forKey: .reply) ?? "",
            providerID: try values.decodeIfPresent(String.self, forKey: .providerID))
    }

    // MARK: - Actions

    /// Redacts before cutting, so a secret the limit splits never slips through.
    private static func excerpt(_ text: String, limit: Int) -> String {
        String(SecretRedactor.redact(String(text.prefix(limit * 4))).prefix(limit))
    }
}

/// Who names new chats: the cheapest model of the Mac that runs them, a
/// model the person picked, or nobody, which keeps the prompt's first words.
public enum ChatTitleChoice: RawRepresentable, Codable, Sendable, Hashable {
    case automatic
    case off
    case model(providerID: String, modelID: String)

    public var rawValue: String {
        switch self {
        case .automatic: "automatic"
        case .off: "off"
        case .model(let providerID, let modelID): "\(providerID)/\(modelID)"
        }
    }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: "/", maxSplits: 1).map(String.init)
        switch (rawValue, parts.count) {
        case ("automatic", _): self = .automatic
        case ("off", _): self = .off
        case (_, 2): self = .model(providerID: parts[0], modelID: parts[1])
        default: return nil
        }
    }

    /// The models of `models`, each provider's best first, to ask for the title of a chat with `providerID`: the
    /// first, then one more should it fail. Automatic keeps to the chat's own provider, which has read the chat
    /// already, and turns to another only when that one has nothing small.
    public func candidates(from models: [ChatTitleModel], for providerID: String?) -> [ChatTitleModel] {
        guard self != .off else { return [] }
        let small = models.filter(\.isSmall)
        let own = small.filter { $0.providerID == providerID }
        let automatic = own.isEmpty ? small : own
        guard let chosen = models.first(where: { $0.id == rawValue }) else { return Array(automatic.prefix(2)) }
        return [chosen] + automatic.filter { $0 != chosen }.prefix(1)
    }
}

/// The short name a chat goes by.
public enum ChatTitle {
    // MARK: - Static Variables

    public static let maximumLength = 60
    /// A model that answers with more words than this wrote a sentence, such
    /// as an apology, rather than a title.
    private static let maximumWords = 12
    private static let wrappers: [(Character, Character)] = [
        ("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’"), ("«", "»"), ("*", "*"), ("_", "_"),
    ]

    // MARK: - Actions

    /// The first line of `prompt`, for a chat no model has named.
    public static func local(for prompt: String) -> String {
        firstLine(of: prompt).map(shortened) ?? shortened(plain(prompt))
    }

    /// `answer` as a title, or nil when it isn't one. A model's output is
    /// untrusted text.
    public static func cleaned(_ answer: String) -> String? {
        guard let line = firstLine(of: answer) else { return nil }
        var title = plain(line.replacing(/^(?:chat\s+)?title\s*:\s*/.ignoresCase(), with: ""))
        if title.hasSuffix("."), !title.hasSuffix("..") { title.removeLast() }
        guard title.contains(where: { $0.isLetter || $0.isNumber }),
            title.split(separator: " ").count <= maximumWords
        else { return nil }
        return shortened(title)
    }

    private static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline).lazy.map { plain($0) }.first { !$0.isEmpty }
    }

    /// `text` on one line without Markdown, wrapping quotes or hidden characters.
    private static func plain(_ text: some StringProtocol) -> String {
        let visible = text.unicodeScalars.map { scalar -> String in
            switch scalar.properties.generalCategory {
            case .control, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: " "
            // Joins the parts of an emoji, and the letters of some scripts.
            case .format: scalar == "\u{200D}" || scalar == "\u{200C}" ? String(scalar) : ""
            default: String(scalar)
            }
        }.joined()
        var line = visible.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
            .replacing(/\*\*|__|`/, with: "")
            .replacing(/^(?:#{1,6}\s+|>\s*|[-*+]\s+)+/, with: "")
            .trimmingCharacters(in: .whitespaces)
        while line.count > 1, wrappers.contains(where: { line.first == $0.0 && line.last == $0.1 }) {
            line = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    /// `line` cut at a word to fit a row.
    private static func shortened(_ line: String) -> String {
        guard line.count > maximumLength else { return line }
        let cut = line.prefix(maximumLength - 1)
        let words = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return (words.count > maximumLength / 2 ? String(words) : String(cut)) + "…"
    }
}
