import Foundation

/// Something an agent offers the person who writes to it, whichever agent it is. An adapter makes one of what its
/// protocol reports, so an agent that starts reporting it needs nothing else.
public enum HarnessOffer: Sendable, Equatable {
    /// What the person may want to say next, or nil when the agent takes that back.
    case suggestion(String?)
    /// Everything a message can start with, in place of what the agent listed before.
    case commands([HarnessCommand])

    /// The suggestion in `text`, which is none without a word in it.
    public static func suggestion(from text: String?) -> HarnessOffer {
        let clean = ApprovalTextSanitizer.sanitize(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .suggestion(clean.contains { $0.isLetter || $0.isNumber } ? clean : nil)
    }

    /// The commands in a list of them, however an agent spells their fields.
    public static func commands(from list: [[String: Any]]) -> HarnessOffer {
        var seen: Set<String> = []
        return .commands(list.compactMap(HarnessCommand.init(reported:)).filter { seen.insert($0.name).inserted })
    }
}

/// A command or skill of an agent's own, which runs when a message starts with `/` and its name.
public struct HarnessCommand: Sendable, Equatable, Identifiable {
    // MARK: - Variables

    public let name: String
    /// Other names it runs under.
    public let aliases: [String]
    public let summary: String
    /// What to write after the name.
    public let hint: String

    public var id: String { name }

    // MARK: - Initializers

    public init(name: String, aliases: [String] = [], summary: String = "", hint: String = "") {
        self.name = name
        self.aliases = aliases
        self.summary = summary
        self.hint = hint
    }

    /// The command `reported` describes, or nil when it has no name to write or is switched off.
    init?(reported: [String: Any]) {
        func text(_ value: Any?) -> String? {
            let line = ApprovalTextSanitizer.sanitize(value as? String ?? "").split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            return line.isEmpty ? nil : line
        }
        guard var name = text(reported["name"]), reported["enabled"] as? Bool != false else { return nil }
        if name.hasPrefix("/") { name.removeFirst() }
        guard !name.isEmpty, !name.contains(" ") else { return nil }
        let interface = reported["interface"] as? [String: Any]
        let input = reported["input"] as? [String: Any]
        self.init(
            name: name, aliases: reported["aliases"] as? [String] ?? [],
            summary: text(reported["menuDescription"]) ?? text(interface?["shortDescription"])
                ?? text(reported["shortDescription"]) ?? text(reported["description"]) ?? "",
            hint: text(reported["argumentHint"]) ?? text(input?["hint"]) ?? "")
    }

    // MARK: - Actions

    /// Whether `message` runs this command.
    public func isRun(by message: String) -> Bool {
        guard message.hasPrefix("/") else { return false }
        let word = message.dropFirst().prefix { !$0.isWhitespace }
        return word == name || aliases.contains { $0 == word }
    }

    /// How well `query` fits, best first, or nil when it doesn't.
    private func rank(for query: String) -> Int? {
        let names = [name] + aliases
        func starts(_ text: Substring) -> Bool { text.range(of: query, options: [.anchored, .caseInsensitive]) != nil }
        if query.isEmpty || starts(name[...]) { return 0 }
        if names.contains(where: { $0.split { !$0.isLetter && !$0.isNumber }.contains(where: starts) }) { return 1 }
        if names.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return 2 }
        return summary.split { !$0.isLetter && !$0.isNumber }.contains(where: starts) ? 3 : nil
    }

    /// Those of `commands` that `query` could mean, best first.
    public static func matching(_ query: String, in commands: [HarnessCommand]) -> [HarnessCommand] {
        commands.enumerated().compactMap { index, command in command.rank(for: query).map { ($0, index, command) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }
}
