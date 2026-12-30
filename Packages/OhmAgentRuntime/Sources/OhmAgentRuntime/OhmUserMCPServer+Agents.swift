import Foundation

/// How each agent is told of a server.
extension OhmUserMCPServer {
    // MARK: - Variables

    /// The server's entry in Claude Code's `mcpServers`.
    var claudeEntry: [String: Any] {
        switch transport {
        case .stdio(let command, let args, let env): ["type": "stdio", "command": command, "args": args, "env": env]
        case .http(let url, let headers, let kind): ["type": kind.rawValue, "url": url, "headers": headers]
        }
    }

    /// The server's entry in an ACP session's `mcpServers`.
    var acpEntry: [String: Any] {
        func pairs(_ values: [String: String]) -> [[String: String]] {
            values.sorted { $0.key < $1.key }.map { ["name": $0.key, "value": $0.value] }
        }
        return switch transport {
        case .stdio(let command, let args, let env):
            ["name": name, "command": command, "args": args, "env": pairs(env)]
        case .http(let url, let headers, let kind):
            ["type": kind.rawValue, "name": name, "url": url, "headers": pairs(headers)]
        }
    }

    /// The server's table in Codex's `mcp_servers`, or nil for the event streams Codex doesn't speak.
    private var codexEntry: [String: Any]? {
        switch transport {
        case .stdio(let command, let args, let env): ["command": command, "args": args, "env": env]
        case .http(_, _, .sse): nil
        case .http(let url, let headers, .http): ["url": url, "http_headers": headers]
        }
    }

    // MARK: - Actions - ACP

    /// Whether an ACP agent that takes `remoteKinds` can use the server. One that is sent a kind it doesn't know refuses
    /// the whole session.
    func isUsable(byACPAgentWith remoteKinds: Set<RemoteKind>) -> Bool {
        if case .http(_, _, let kind) = transport { remoteKinds.contains(kind) } else { true }
    }

    // MARK: - Actions - Codex

    /// The `mcp_servers` tables for `servers`, by the name Codex knows each by. They go to Codex in a message, never on
    /// its command line, which every account on the Mac can read.
    ///
    /// `takenNames` are the servers of the person's own Codex config: Codex merges a table into the one of the same
    /// name, and two kinds of server in one keep it from starting. Unless told to ask, Codex runs a tool that calls
    /// itself read-only without a question.
    static func codexTables(
        for servers: [OhmUserMCPServer], takenNames: Set<String>, asks: Bool
    ) -> [String: [String: Any]] {
        var (tables, names): ([String: [String: Any]], Set<String>) = ([:], takenNames)
        for server in servers {
            guard var table = server.codexEntry else { continue }
            table["enabled"] = true
            if asks { table["default_tools_approval_mode"] = "prompt" }
            let name = uniqueName(server.name, suffix: "-ohm") { !names.contains($0) }
            names.insert(name)
            tables[name] = table
        }
        return tables
    }
}
