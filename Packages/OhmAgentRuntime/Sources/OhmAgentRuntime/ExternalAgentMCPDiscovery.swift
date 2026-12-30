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

    /// Every agent's servers but Ohm's own, by agent and then name. A server that can't be read in full is left out.
    public func servers() -> [DiscoveredExternalMCPServer] { ExternalAgentClient.allCases.flatMap(servers(of:)) }

    public func servers(of client: ExternalAgentClient) -> [DiscoveredExternalMCPServer] {
        var seen: Set<String> = []
        return setup.userConfigURLs(for: client).flatMap { url -> [DiscoveredExternalMCPServer] in
            guard let data = try? Data(contentsOf: url) else { return [] }
            return client.mcpServers(in: data).compactMap { name, entry in
                guard name.lowercased() != ExternalAgentSetup.serverName,
                    let transport = try? entry.transport(for: client), seen.insert(name).inserted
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
    // MARK: - Types

    /// A part of the server has a shape no agent takes, so the rest isn't the server.
    private struct Unreadable: Error {}

    // MARK: - Variables

    let fields: [String: TOMLReader.Value]

    var isDisabled: Bool { fields["enabled"]?.bool == false || fields["disabled"]?.bool == true }

    // MARK: - Initializers

    init(fields: [String: TOMLReader.Value]) { self.fields = fields.filter { $0.value != .null } }

    // MARK: - Actions

    func transport(for client: ExternalAgentClient) throws -> OhmUserMCPServer.Transport {
        try remote(for: client) ?? local()
    }

    private func local() throws -> OhmUserMCPServer.Transport {
        // Zed once nested the command, and OpenCode keeps it and its arguments in one list.
        if let nested = fields["command"]?.table {
            var flat = nested
            flat["command"] = nested["path"]
            return try ExternalMCPEntry(fields: flat).local()
        }
        var words = try list("args")
        if let command = fields["command"]?.text {
            words.insert(command, at: 0)
        } else {
            words = try list("command") + words
        }
        guard let command = words.first, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw Unreadable()
        }
        var env = try values("env").merging(values("environment")) { $1 }
        for variable in fields["env_vars"]?.array ?? [] {
            guard let name = variable.text ?? variable.table?["name"]?.text else { throw Unreadable() }
            if env[name] == nil { env[name] = "${\(name)}" }
        }
        return .stdio(command: Self.normalized(command), args: words.dropFirst().map(Self.normalized), env: env)
    }

    private func remote(for client: ExternalAgentClient) throws -> OhmUserMCPServer.Transport? {
        guard let named = ["httpUrl", "serverUrl", "url"].first(where: { fields[$0] != nil }) else { return nil }
        guard let url = fields[named]?.text else { throw Unreadable() }
        // Codex takes one or the other, and so what runs can't be told.
        guard fields["command"] == nil else { throw Unreadable() }
        var headers = try values("headers").merging(values("http_headers")) { $1 }
        for (header, variable) in try values("env_http_headers") { headers[header] = "${\(variable)}" }
        if let variable = fields["bearer_token_env_var"] {
            guard let name = variable.text else { throw Unreadable() }
            headers["Authorization"] = "Bearer ${\(name)}"
        }
        // Gemini CLI's `url` is an event stream unless it says otherwise. The others tell by the type or the address.
        let type = (fields["type"] ?? fields["transport"])?.text?.lowercased()
        let isStream =
            type.map { $0 == "sse" }
            ?? (client == .gemini && named == "url" || URL(string: url)?.lastPathComponent.lowercased() == "sse")
        return .http(url: Self.normalized(url), headers: headers, kind: isStream ? .sse : .http)
    }

    private func list(_ key: String) throws -> [String] {
        guard let field = fields[key] else { return [] }
        guard let items = field.array else { throw Unreadable() }
        return try items.map {
            guard let item = $0.scalar else { throw Unreadable() }
            return item
        }
    }

    private func values(_ key: String) throws -> [String: String] {
        guard let field = fields[key] else { return [:] }
        guard let table = field.table else { throw Unreadable() }
        return try table.mapValues {
            guard let value = $0.scalar else { throw Unreadable() }
            return Self.normalized(value)
        }
    }

    /// Spells a reference to a variable, `${env:NAME}` in Cursor and `{env:NAME}` in OpenCode, as Ohm does.
    private static func normalized(_ text: String) -> String {
        text.replacing(/\$?\{env:([A-Za-z_][A-Za-z0-9_]*)\}/) { "${\($0.1)}" }
    }
}

extension ExternalAgentClient {
    // MARK: - Static Variables

    private static let codexSection = "mcp_servers"

    // MARK: - Actions - Servers

    /// The names of every server Codex's `config` defines, those that can't be read in full included.
    static func codexMCPServerNames(in config: String) -> Set<String> {
        Set((TOMLReader.read(config).root.table?[codexSection]?.table ?? [:]).keys)
    }

    /// The servers `config` defines in full, in the client's own format.
    fileprivate func mcpServers(in config: Data) -> [(name: String, entry: ExternalMCPEntry)] {
        var section: [String: TOMLReader.Value]
        if self == .codex {
            let document = TOMLReader.read(String(decoding: config, as: UTF8.self))
            section = document.root.table?[Self.codexSection]?.table ?? [:]
            section = section.filter { !document.isMalformed(at: [Self.codexSection, $0.key]) }
        } else {
            // Zed and OpenCode allow comments and trailing commas.
            let root = try? JSONSerialization.jsonObject(with: config, options: .json5Allowed) as? [String: Any]
            section = root?[jsonSectionKey].map(TOMLReader.Value.init(json:))?.table ?? [:]
        }
        return section.compactMap { name, value in value.table.map { (name, ExternalMCPEntry(fields: $0)) } }
    }
}

extension TOMLReader.Value {
    // MARK: - Initializers

    fileprivate init(json: Any) {
        switch json {
        case let text as String: self = .text(text)
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .literal(number.stringValue)
        case let list as [Any]: self = .array(list.map(Self.init(json:)))
        case let table as [String: Any]: self = .table(table.mapValues(Self.init(json:)))
        default: self = .null
        }
    }
}
