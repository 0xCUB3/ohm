import Foundation

/// How an ACP agent is kept from changing files or running commands on its own outside Full Access. An agent
/// that isn't in `byAgent` can't be, so it doesn't run then: Kiro shows an edit only once it is made, and fx, Grok and
/// Cursor act on "always allow" rules the person saved in them.
struct ACPGuard: Sendable {
    // MARK: - Types

    /// How an agent keeps the commands it runs in the folder, with the network off.
    struct Sandbox: Sendable {
        // MARK: - Variables

        /// What turns it on for the whole process.
        let arguments: [String]
        let commandTool: String
        /// The field by which a command asks to run outside it.
        let bypassField: String
        /// The other fields a command may come with. One nobody knows may mean anything, so the person is asked.
        let plainFields: Set<String>

        // MARK: - Actions

        /// Whether `toolCall` is a command that runs in the sandbox.
        func confines(_ toolCall: [String: Any]?) -> Bool {
            let inputs = ["rawInput", "args", "arguments"].compactMap { toolCall?[$0] }
            return toolCall?["name"] as? String == commandTool && !inputs.isEmpty
                && inputs.allSatisfy { input in
                    guard var fields = input as? [String: Any] else { return false }
                    let bypass = fields.removeValue(forKey: bypassField)
                    return (bypass == nil || bypass as? Bool == false) && plainFields.isSuperset(of: fields.keys)
                }
        }
    }

    // MARK: - Static Variables

    static let byAgent: [String: ACPGuard] = [
        // Asks before each edit and command. The rules in `AntigravityProfileSupport.settingsJSONData` outrank any
        // that would let one through.
        "antigravity": ACPGuard(
            mode: "default", wrapsMCPCalls: true,
            sandbox: Sandbox(
                arguments: ["--sandbox"], commandTool: "run_command", bypassField: "BypassSandbox",
                plainFields: [
                    "CommandLine", "Cwd", "IsDaemon", "WaitMsBeforeAsync", "NotificationTimeoutSeconds", "toolSummary",
                    "toolAction",
                ])),
        "opencode": openCode(),
    ]

    // MARK: - Variables

    /// The session mode that holds the agent, or nil when it needs none.
    var mode: String?
    /// Whether the agent calls every MCP tool through one of its own, `call_mcp_tool`, whose `ServerName` picks the
    /// server. What the server's tool is given is kept apart in `Arguments`.
    var wrapsMCPCalls = false
    /// The sandbox it has for its commands, or nil when it has none, so every command of it waits for the person.
    var sandbox: Sandbox?
    /// What the agent starts with for a turn.
    var environment: @Sendable (HarnessRequest) -> [String: String] = { _ in [:] }

    // MARK: - Helpers

    /// OpenCode with an agent of Ohm's that has Ohm's tools, reads its folder when it has one, asks before it changes
    /// or runs anything there, and has no others. An agent's own rules come after all of the person's, the last match wins, and nobody can write rules for a name made up at launch. Plugins could, so they
    /// stay off. An `ohm` server in the person's config makes way for this chat's.
    private static func openCode() -> ACPGuard {
        let agent = "ohm-\(UUID().uuidString.lowercased())"
        // Written by hand since order counts: the broad rule has to stand first.
        let allowed = AgentToolCatalog.askMCPTools.map { #","ohm_\#($0.name)":"allow""# }.joined()
        return ACPGuard(
            mode: agent,
            environment: { request in
                let mode = request.askingMode
                guard mode != .fullAccess else { return [:] }
                let reads = mode == .guardMode ? "" : #","read":"allow","glob":"allow","grep":"allow","list":"allow""#
                let asks = mode == .askInFolder ? #","edit":"ask","bash":"ask""# : ""
                let skills =
                    mode == .guardMode
                    ? [] : request.skillFolders.map { OhmJSON.string("\($0.path)/**") + #":"allow""# }
                let outside = skills.isEmpty ? "" : #","external_directory":{\#(skills.joined(separator: ","))}"#
                let asked = request.asksForMCPTools ? request.activeMCPServers : []
                let servers = asked.map { #","\#($0.name)_*":"ask""# }.joined()
                let content =
                    #"{"default_agent":"\#(agent)","mcp":{"ohm":{"enabled":false}},"agent":{"\#(agent)":{"mode":"primary","#
                    + #""permission":{"*":"deny"\#(reads)\#(outside)\#(asks)\#(servers)\#(allowed)}}}}"#
                return [
                    "OPENCODE_CONFIG_CONTENT": content, "OPENCODE_PURE": "1", "OPENCODE_DISABLE_PROJECT_CONFIG": "1",
                ]
            })
    }
}
