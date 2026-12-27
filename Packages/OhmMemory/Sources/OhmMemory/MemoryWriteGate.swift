/// Applies equally to a tool call and a fact extracted after a turn.
public struct MemoryWriteGate: Sendable {
    public init() {}

    // gdp: law Rules require review: isRule implies !result
    // gdp: law Flagged notes require review: flagged implies !result
    // gdp: law Ordinary notes are immediately available: (!isRule && !flagged) implies result
    public func approves(isRule: Bool, flagged: Bool) -> Bool {
        return !isRule && !flagged
    }

    // gdp: law Learning requires consent: result implies enabled
    // gdp: law No learning in private or locked Spaces: (privateSpace || locked) implies !result
    // gdp: law Only local primary chats teach: result implies (local && regular)
    public func learns(enabled: Bool, privateSpace: Bool, locked: Bool, local: Bool, regular: Bool) -> Bool {
        return enabled && !privateSpace && !locked && local && regular
    }
}
