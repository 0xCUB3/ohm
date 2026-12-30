import Foundation

/// Finds the MCP servers in the configs of the other agents on this Mac. It only ever reads them.
public struct ExternalAgentMCPDiscovery: Sendable {
    // MARK: - Variables

    private let setup: ExternalAgentSetup

    // MARK: - Initializers

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
    }

    // MARK: - Actions

    /// Every agent's servers but Ohm's own, by agent and then name. A config that can't be read has none.
    public func servers() -> [DiscoveredExternalMCPServer] { ExternalAgentClient.allCases.flatMap(servers(of:)) }

    public func servers(of client: ExternalAgentClient) -> [DiscoveredExternalMCPServer] {
        var seen: Set<String> = []
        return setup.userConfigURLs(for: client).flatMap { url -> [DiscoveredExternalMCPServer] in
            guard let data = try? Data(contentsOf: url) else { return [] }
            return client.mcpServers(in: data).compactMap { name, entry in
                guard name.lowercased() != ExternalAgentSetup.serverName, let transport = entry.transport(for: client),
                    seen.insert(name).inserted
                else { return nil }
                return DiscoveredExternalMCPServer(
                    sourceClient: client, name: name, transport: transport, isDisabledInSource: entry.isDisabled)
            }
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// One server as an agent's config has it, in any of the spellings the agents use.
private struct ExternalMCPEntry {
    // MARK: - Variables

    let fields: [String: TOMLReader.Value]

    var isDisabled: Bool { fields["enabled"]?.bool == false || fields["disabled"]?.bool == true }

    // MARK: - Actions

    func transport(for client: ExternalAgentClient) -> OhmUserMCPServer.Transport? {
        remote(for: client) ?? local()
    }

    private func local() -> OhmUserMCPServer.Transport? {
        // Zed once nested the command, and OpenCode keeps it and its arguments in one list.
        let nested = fields["command"]?.table
        var words = fields["command"]?.array?.compactMap(\.text) ?? []
        if let command = nested?["path"]?.text ?? fields["command"]?.text { words = [command] }
        words += ((nested ?? fields)["args"]?.array ?? []).compactMap(\.text)
        guard let command = words.first, !command.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var env = values("env", in: nested ?? fields).merging(values("environment")) { $1 }
        for variable in fields["env_vars"]?.array ?? [] {
            guard let name = variable.text ?? variable.table?["name"]?.text, env[name] == nil else { continue }
            env[name] = "${\(name)}"
        }
        return .stdio(command: Self.normalized(command), args: words.dropFirst().map(Self.normalized), env: env)
    }

    private func remote(for client: ExternalAgentClient) -> OhmUserMCPServer.Transport? {
        let named = ["httpUrl", "serverUrl", "url"].first { fields[$0]?.text?.isEmpty == false }
        guard let named, let url = fields[named]?.text else { return nil }
        var headers = values("headers").merging(values("http_headers")) { $1 }
        for (header, variable) in values("env_http_headers") { headers[header] = "${\(variable)}" }
        if let variable = fields["bearer_token_env_var"]?.text { headers["Authorization"] = "Bearer ${\(variable)}" }
        // Gemini CLI's `url` is an event stream unless it says otherwise. The others tell by the type or the address.
        let type = (fields["type"] ?? fields["transport"])?.text?.lowercased()
        let isStream =
            type.map { $0 == "sse" }
            ?? (client == .gemini && named == "url" || URL(string: url)?.lastPathComponent.lowercased() == "sse")
        return .http(url: Self.normalized(url), headers: headers, kind: isStream ? .sse : .http)
    }

    private func values(_ key: String, in table: [String: TOMLReader.Value]? = nil) -> [String: String] {
        ((table ?? fields)[key]?.table ?? [:]).compactMapValues { value in
            (value.text ?? value.bool.map(String.init)).map(Self.normalized)
        }
    }

    /// Spells a reference to a variable, `${env:NAME}` in Cursor and `{env:NAME}` in OpenCode, as Ohm does.
    private static func normalized(_ text: String) -> String {
        text.replacing(/\$?\{env:([A-Za-z_][A-Za-z0-9_]*)\}/) { "${\($0.1)}" }
    }
}

extension ExternalAgentClient {
    // MARK: - Actions - Servers

    /// The names of every server `config` defines, Ohm's own and those Ohm can't use included.
    func mcpServerNames(in config: Data) -> Set<String> { Set(mcpServers(in: config).map(\.name)) }

    /// The servers `config` names, in the client's own format.
    fileprivate func mcpServers(in config: Data) -> [(name: String, entry: ExternalMCPEntry)] {
        let section: [String: TOMLReader.Value]?
        if self == .codex {
            section = TOMLReader.read(String(decoding: config, as: UTF8.self))["mcp_servers"]?.table
        } else {
            // Zed and OpenCode allow comments and trailing commas.
            let root = try? JSONSerialization.jsonObject(with: config, options: .json5Allowed) as? [String: Any]
            section = root?[jsonSectionKey].flatMap(TOMLReader.Value.init(json:))?.table
        }
        return (section ?? [:]).compactMap { name, value in value.table.map { (name, ExternalMCPEntry(fields: $0)) } }
    }
}

extension TOMLReader.Value {
    // MARK: - Initializers

    fileprivate init?(json: Any) {
        switch json {
        case let text as String: self = .text(text)
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .text(number.stringValue)
        case let list as [Any]: self = .array(list.compactMap(Self.init(json:)))
        case let table as [String: Any]: self = .table(table.compactMapValues(Self.init(json:)))
        default: return nil
        }
    }
}
