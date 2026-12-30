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

    // MARK: - Actions - ACP

    /// Whether an ACP agent that takes `remoteKinds` can use the server. One that is sent a kind it doesn't know refuses
    /// the whole session.
    func isUsable(byACPAgentWith remoteKinds: Set<RemoteKind>) -> Bool {
        if case .http(_, _, let kind) = transport { remoteKinds.contains(kind) } else { true }
    }

    // MARK: - Actions - Codex

    /// What Codex is told of `servers`: overrides for its command line and the variables those name.
    ///
    /// Every account on the Mac can read a command line, so the values of variables and headers, which may be tokens,
    /// go through Codex's environment. `takenNames` are the servers of the person's own Codex config: Codex merges an
    /// override into the entry of the same name, and two kinds of server in one entry keep it from starting.
    static func codexOverrides(
        for servers: [OhmUserMCPServer], takenNames: Set<String> = []
    ) -> (arguments: [String], environment: [String: String]) {
        var (arguments, environment, names): ([String], [String: String], Set<String>) = ([], [:], takenNames)
        for (index, server) in servers.enumerated() {
            var name = server.name
            while !names.insert(name).inserted { name += "-ohm" }
            // Codex leaves variables with SECRET in their name out of the commands its agent runs.
            func pass(_ values: [String: String]) -> [(key: String, variable: String)] {
                values.sorted { $0.key < $1.key }.enumerated().map { offset, item in
                    let variable = "OHM_MCP_SECRET_\(index)_\(offset)"
                    environment[variable] = item.value
                    return (item.key, variable)
                }
            }
            var fields: [(String, String)]
            switch server.transport {
            case .stdio(let command, let args, let env) where env.isEmpty:
                fields = [("command", OhmJSON.string(command)), ("args", OhmJSON.string(args))]
            case .stdio(let command, let args, let env):
                // Codex passes a variable on only under its own name, so a shell gives each the one the server reads.
                let passed = pass(env)
                let exports = passed.map { "export \($0.key)=\"$\($0.variable)\"; unset \($0.variable); " }.joined()
                fields = [
                    ("command", OhmJSON.string("/bin/sh")),
                    ("args", OhmJSON.string(["-c", "\(exports)exec \"$@\"", "sh", command] + args)),
                    ("env_vars", OhmJSON.string(passed.map(\.variable))),
                ]
            case .http(_, _, .sse): continue  // Codex speaks only streamable HTTP.
            case .http(let url, let headers, .http):
                let pairs = pass(headers).map { "\(OhmJSON.string($0.key))=\(OhmJSON.string($0.variable))" }
                fields = [("url", OhmJSON.string(url))]
                if !pairs.isEmpty { fields.append(("env_http_headers", "{\(pairs.joined(separator: ","))}")) }
            }
            fields.append(("enabled", "true"))
            arguments += fields.flatMap { ["-c", "mcp_servers.\(name).\($0.0)=\($0.1)"] }
        }
        return (arguments, environment)
    }
}
