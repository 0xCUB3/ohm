import Foundation

/// How an ACP agent is kept from changing files or running commands on its own outside Full Access. An agent
/// that isn't in `byAgent` can't be, so it doesn't run then: Kiro shows an edit only once it is made, and fx, Grok and
/// Cursor act on "always allow" rules the person saved in them.
struct ACPGuard: Sendable {
    // MARK: - Static Variables

    static let byAgent: [String: ACPGuard] = [
        // Asks before each edit and command. The rules in `AntigravityProfileSupport.settingsJSONData` outrank any
        // that would let one through.
        "antigravity": ACPGuard(mode: "default", wrapsMCPCalls: true),
        "opencode": openCode(),
    ]

    // MARK: - Variables

    /// The session mode that holds the agent, or nil when it needs none.
    var mode: String?
    /// Whether the agent calls every MCP tool through one of its own, `call_mcp_tool`, whose `ServerName` picks the
    /// server. What the server's tool is given is kept apart in `Arguments`.
    var wrapsMCPCalls = false
    /// What the agent starts with in each permission mode, given the person's MCP servers it may ask to use.
    var environment: @Sendable (HarnessPermissionMode, [OhmUserMCPServer]) -> [String: String] = { _, _ in [:] }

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
            environment: { mode, servers in
                guard mode != .fullAccess else { return [:] }
                let reads = mode == .guardMode ? "" : #","read":"allow","glob":"allow","grep":"allow","list":"allow""#
                let asks = mode == .askInFolder ? #","edit":"ask","bash":"ask""# : ""
                let servers = servers.map { #","\#($0.name)_*":"ask""# }.joined()
                let content =
                    #"{"default_agent":"\#(agent)","mcp":{"ohm":{"enabled":false}},"agent":{"\#(agent)":{"mode":"primary","#
                    + #""permission":{"*":"deny"\#(reads)\#(asks)\#(servers)\#(allowed)}}}}"#
                return [
                    "OPENCODE_CONFIG_CONTENT": content, "OPENCODE_PURE": "1", "OPENCODE_DISABLE_PROJECT_CONFIG": "1",
                ]
            })
    }
}
