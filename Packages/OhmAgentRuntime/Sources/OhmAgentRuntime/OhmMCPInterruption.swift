/// Why Ohm ended a call before its tool had an answer, in words its agent acts on.
public struct OhmMCPInterruption: Sendable {
    // MARK: - Static Variables

    public static let stoppedByUser = Self(
        kind: "stopped_by_user", message: OhmMCPProtocol.stoppedByUserMessage)
    /// The person sent a message that the agent is to read first.
    public static let steeredByUser = Self(
        kind: "steered_by_user",
        message: "Interrupted because the user sent a follow-up message. This action may already have taken effect; "
            + "check current state before retrying, and address the user's new message first.")
    /// The turn is over, though the person stopped nothing.
    public static let turnEnded = Self(
        kind: "turn_ended",
        message: "Ohm ended this call because the turn it was made in is over. The user didn't stop it. This action "
            + "may already have taken effect; check current state before retrying it in a later turn.")

    // MARK: - Variables

    let kind: String
    let message: String

    // MARK: - Actions

    func reply(id: Any, method: String) -> [String: Any] {
        let payload = ["kind": kind, "message": message]
        return method == "tools/call"
            ? OhmMCPProtocol.result(id: id, OhmMCPProtocol.toolTextResult(OhmJSON.string(payload), isError: true))
            : OhmMCPProtocol.error(id: id, code: -32004, message: message, data: payload)
    }
}
