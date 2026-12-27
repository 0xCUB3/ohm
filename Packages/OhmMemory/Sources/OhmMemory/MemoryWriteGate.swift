/// Applies equally to a tool call and a fact extracted after a turn.
public struct MemoryWriteGate: Sendable {
    public init() {}

    // gdp: law Flagged notes require review: flagged implies !result
    // gdp: law Unflagged rules are approved: (isRule && !flagged) implies result
    // gdp: law Ordinary notes are immediately available: (!isRule && !flagged) implies result
    public func approves(isRule: Bool, flagged: Bool) -> Bool {
        return !flagged
    }

    // gdp: law Learning requires consent: result implies enabled
    // gdp: law No learning in private or locked Spaces: (privateSpace || locked) implies !result
    // gdp: law Only local primary chats teach: result implies (local && regular)
    public func learns(enabled: Bool, privateSpace: Bool, locked: Bool, local: Bool, regular: Bool) -> Bool {
        return enabled && !privateSpace && !locked && local && regular
    }

    // gdp: law Locked facts cannot be automatically modified or superseded: locked implies !result
    // gdp: law Only current approved unmuted facts may change: result implies (current && approved && !muted)
    public func canModifyAutomatically(locked: Bool, current: Bool, approved: Bool, muted: Bool) -> Bool {
        return !locked && current && approved && !muted
    }

    // gdp: law Distillation requires consent: result implies enabled
    // gdp: law No distillation in private or locked Spaces: (privateSpace || locked) implies !result
    // gdp: law Remote distillation requires authorization: (result && remote) implies (remoteAuthorized && !onDevice)
    public func allowsDistillation(
        enabled: Bool, privateSpace: Bool, locked: Bool, remote: Bool, onDevice: Bool, remoteAuthorized: Bool
    ) -> Bool {
        return enabled && !privateSpace && !locked && (!remote || (!onDevice && remoteAuthorized))
    }
}
