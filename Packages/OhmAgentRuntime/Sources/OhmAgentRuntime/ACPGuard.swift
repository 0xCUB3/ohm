import Foundation

/// How an ACP agent is kept from changing files or running commands on its own while it may only browse. An agent
/// that isn't in `byAgent` can't be, so it doesn't run then: Kiro shows an edit only once it is made, and fx, Grok and
/// Cursor act on "always allow" rules the person saved in them.
struct ACPGuard: Sendable {
    // MARK: - Static Variables

    static let byAgent: [String: ACPGuard] = [
        // Asks before each edit and command. The rules in `AntigravityProfileSupport.settingsJSONData` outrank any
        // that would let one through.
        "antigravity": ACPGuard(mode: "default"),
        "opencode": openCode(),
    ]

    // MARK: - Variables

    /// The session mode that holds the agent, or nil when it needs none.
    var mode: String?
    var environment: [String: String] = [:]

    // MARK: - Helpers

    /// OpenCode with an agent of Ohm's that has Ohm's tools and no others. An agent's own rules come after all of the
    /// person's, the last match wins, and nobody can write rules for a name made up at launch. Plugins could, so they
    /// stay off. An `ohm` server in the person's config makes way for this chat's.
    private static func openCode() -> ACPGuard {
        let agent = "ohm-\(UUID().uuidString.lowercased())"
        // Written by hand since order counts: the broad rule has to stand first.
        let allowed = AgentToolCatalog.askMCPTools.map { #","ohm_\#($0.name)":"allow""# }.joined()
        let content =
            #"{"default_agent":"\#(agent)","mcp":{"ohm":{"enabled":false}},"agent":{"\#(agent)":{"mode":"primary","#
            + #""permission":{"*":"deny"\#(allowed)}}}}"#
        return ACPGuard(
            mode: agent,
            environment: [
                "OPENCODE_CONFIG_CONTENT": content, "OPENCODE_PURE": "1", "OPENCODE_DISABLE_PROJECT_CONFIG": "1",
            ])
    }
}
