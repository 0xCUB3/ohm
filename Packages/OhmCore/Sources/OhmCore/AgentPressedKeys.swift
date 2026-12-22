/// The keys an agent's press names, such as `Enter` or `Shift+Tab`, separated by spaces. Nil when it names none, which
/// is no press at all: what checks a press and what performs it read the same keys here.
public struct AgentPressedKeys: Sendable, Equatable {
    private struct Key: Sendable, Equatable {
        let name: String
        let modifiers: Set<String>
    }

    private static let enters: Set<String> = ["enter", "return", "numpadenter"]
    private static let spaces: Set<String> = ["space", "spacebar"]

    private let keys: [Key]

    public init?(_ text: String?) {
        keys = (text ?? "").lowercased().split(whereSeparator: \.isWhitespace).map { token in
            let parts = token.split(separator: "+").map(String.init)
            return Key(name: parts.last ?? "+", modifiers: Set(parts.dropLast()))
        }
        if keys.isEmpty { return nil }
    }

    /// Presses the control the keys go to, as Enter and Space do.
    public var activates: Bool { keys.contains { Self.enters.contains($0.name) || Self.spaces.contains($0.name) } }

    /// Sends what a field holds. Enter with Shift starts a new line instead.
    public var sends: Bool { keys.contains { Self.enters.contains($0.name) && !$0.modifiers.contains("shift") } }

    /// Moves to another control and presses that one, which nothing has looked at.
    public var activatesAnotherControl: Bool {
        guard let tab = keys.firstIndex(where: { $0.name == "tab" }) else { return false }
        return keys[tab...].contains { Self.enters.contains($0.name) || Self.spaces.contains($0.name) }
    }
}
