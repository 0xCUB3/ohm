import Foundation
import Testing

@testable import OhmAgentRuntime

@Suite("The person's MCP servers")
struct UserMCPServerTests {
    // MARK: - Variables

    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-mcp-\(UUID().uuidString)")
    private var store: OhmMCPServerStore { .init(fileURL: home.appendingPathComponent("Ask/mcp-servers.json")) }

    private static let github = OhmUserMCPServer(
        name: "github", transport: .stdio(command: "npx", args: ["-y", "gh mcp"], env: ["TOKEN": "s3cret\"$x"]))
    private static let linear = OhmUserMCPServer(
        name: "linear",
        transport: .http(url: "https://mcp.linear.app/mcp", headers: ["Authorization": "Bearer s3cret"], kind: .http))
    private static let events = OhmUserMCPServer(
        name: "events", transport: .http(url: "https://example.com/sse", headers: [:], kind: .sse))

    // MARK: - Actions - Fixtures

    private func write(_ text: String, to path: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func found(_ client: ExternalAgentClient) -> [String: DiscoveredExternalMCPServer] {
        Dictionary(
            uniqueKeysWithValues: ExternalAgentMCPDiscovery(homeDirectory: home).servers(of: client).map {
                ($0.name, $0)
            })
    }

    private func request(
        _ servers: [OhmUserMCPServer], isPrivate: Bool = false, dial: TrustDialMode = .ask,
        mode: HarnessPermissionMode = .guardMode, folder: URL? = nil, forbidsTools: Bool = false,
        asks: @escaping @Sendable (AgentApprovalRequest) async -> Bool = { _ in false }
    ) -> HarnessRequest {
        var request = HarnessRequest(
            prompt: "hi", workingDirectory: folder,
            policyContext: AgentPolicyContext(isPrivateSpace: isPrivate, trustDialMode: dial, approvalHandler: asks),
            permissionMode: mode, mcpSocketPath: "/tmp/ohm.sock", mcpNonce: "n", forbidsTools: forbidsTools)
        request.userMCPServers = servers
        return request
    }

    // MARK: - Actions - Discovery

    @Test("Reads the servers of every JSON config, in each agent's own spelling, and leaves the files alone")
    func readsJSONConfigs() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let configs = [
            ".claude.json": #"""
            {"mcpServers":{"ohm":{"command":"ohm","args":["mcp"]},
             "rea":{"type":"stdio","command":"/opt/homebrew/bin/rea","args":["mcp"],"env":{"PORT":8080}},
             "events":{"type":"sse","url":"https://example.com/events","headers":{"X-Key":"k"}}}}
            """#,
            ".cursor/mcp.json": #"{"mcpServers":{"api":{"url":"https://a.dev/mcp","headers":{"K":"${env:API_KEY}"}}}}"#,
            ".config/opencode/opencode.json": #"""
            {"mcp":{"fs":{"type":"local","command":["npx","fs","/tmp"],"environment":{"A":"{env:B}"},"enabled":false},
             "docs":{"type":"remote","url":"https://docs.dev/mcp"}}}
            """#,
            ".config/zed/settings.json": #"""
            // Zed settings
            {"theme":"One", "context_servers":{
              "old":{"command":{"path":"/bin/old","args":["a"],"env":{"E":"1"}}}, /* nested */
              "extension":{"settings":{}},
            }}
            """#,
            ".gemini/config/mcp_config.json":
                #"{"mcpServers":{"maps":{"serverUrl":"https://m.dev/mcp","disabled":true}}}"#,
            ".gemini/antigravity/mcp_config.json": #"{"mcpServers":{"maps":{"command":"x"},"legacy":{"command":"y"}}}"#,
        ]
        for (path, text) in configs { try write(text, to: path) }

        #expect(Set(found(.claude).keys) == ["rea", "events"])
        #expect(
            found(.claude)["rea"]?.transport
                == .stdio(command: "/opt/homebrew/bin/rea", args: ["mcp"], env: ["PORT": "8080"]))
        #expect(
            found(.claude)["events"]?.transport
                == .http(url: "https://example.com/events", headers: ["X-Key": "k"], kind: .sse))
        #expect(
            found(.cursor)["api"]?.transport
                == .http(url: "https://a.dev/mcp", headers: ["K": "${API_KEY}"], kind: .http))
        let fs = found(.opencode)["fs"]
        #expect(fs?.transport == .stdio(command: "npx", args: ["fs", "/tmp"], env: ["A": "${B}"]))
        #expect(fs?.isDisabledInSource == true && found(.opencode)["docs"]?.isDisabledInSource == false)
        #expect(
            found(.zed).mapValues(\.transport) == ["old": .stdio(command: "/bin/old", args: ["a"], env: ["E": "1"])])
        #expect(Set(found(.antigravity).keys) == ["maps", "legacy"])
        #expect(found(.antigravity)["maps"]?.isDisabledInSource == true)

        for server in ExternalAgentMCPDiscovery(homeDirectory: home).servers() { try store.add(server) }
        for (path, text) in configs {
            #expect(try String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) == text)
        }
        try #expect(store.load().count == ExternalAgentMCPDiscovery(homeDirectory: home).servers().count)
    }

    @Test("Reads Codex's TOML: tables, subtables, inline tables, lists over lines, and secrets kept in variables")
    func readsCodexConfig() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let config = #"""
            model = "gpt" # a [mcp_servers.fake] comment
            notes = """
            [mcp_servers.quoted]
            command = "no"
            """
            [mcp_servers.ohm]
            command = "ohm"
            [mcp_servers.node_repl]
            command = "/Applications/Chat GPT.app/node" # why
            args = [
              "--flag", 'C:\raw',
              "a # b", # last
            ]
            env_vars = ["HOME_TOKEN"]
            startup_timeout_sec = 20
            [mcp_servers.node_repl.env]
            KEY = "a\"b\u00e9"
            [mcp_servers."inline.one"]
            command = "x"
            env = { A = "1", "B-C" = "2" }
            enabled = false
            [mcp_servers.remote]
            url = "https://r.dev/mcp"
            bearer_token_env_var = "R_TOKEN"
            http_headers = { "X-Team" = "t" }
            env_http_headers.X-Org = "ORG"
            [[projects]]
            command = "stray"
            """#
        try write(config, to: ".codex/config.toml")
        let servers = found(.codex)
        #expect(Set(servers.keys) == ["node_repl", "inline.one", "remote"])
        #expect(
            servers["node_repl"]?.transport
                == .stdio(
                    command: "/Applications/Chat GPT.app/node", args: ["--flag", #"C:\raw"#, "a # b"],
                    env: ["KEY": "a\"bé", "HOME_TOKEN": "${HOME_TOKEN}"]))
        #expect(servers["inline.one"]?.transport == .stdio(command: "x", args: [], env: ["A": "1", "B-C": "2"]))
        #expect(servers["inline.one"]?.isDisabledInSource == true)
        #expect(
            servers["remote"]?.transport
                == .http(
                    url: "https://r.dev/mcp",
                    headers: ["X-Team": "t", "X-Org": "${ORG}", "Authorization": "Bearer ${R_TOKEN}"], kind: .http))
        #expect(
            try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8) == config)
    }

    @Test("Tells whether a found server has a copy, and names copies of two agents' servers apart")
    func tellsStatus() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        func server(_ client: ExternalAgentClient, _ command: String) -> DiscoveredExternalMCPServer {
            .init(
                sourceClient: client, name: "gh", transport: .stdio(command: command, args: [], env: [:]),
                isDisabledInSource: false)
        }
        let (claude, cursor, codex) = (server(.claude, "a"), server(.cursor, "a"), server(.codex, "b"))
        #expect(claude.status(among: []) == .notAdded)
        var saved = try store.add(claude)
        #expect(claude.status(among: saved) == .addedEnabled(saved[0].id))
        #expect(cursor.status(among: saved) == .addedEnabled(saved[0].id))
        #expect(codex.status(among: saved) == .notAdded)
        saved = try store.add(codex)
        #expect(saved.map(\.name) == ["gh", "codex-gh"] && saved.map(\.sourceClient) == [.claude, .codex])
        saved = try store.setEnabled(false, id: saved[1].id)
        #expect(codex.status(among: saved) == .addedDisabled(saved[1].id))
    }

    // MARK: - Actions - Store

    @Test("Keeps servers in a file only the person can read, and offers agents the ones that are on")
    func storesServers() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(try store.load().isEmpty)
        try store.add(Self.github)
        try store.add(Self.linear)
        let mode = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try store.load() == [Self.github, Self.linear])

        try store.setEnabled(false, id: Self.github.id)
        #expect(store.enabledServers() == [Self.linear])
        let renamed = OhmUserMCPServer(id: Self.github.id, name: "hub", transport: Self.events.transport)
        #expect(try store.update(renamed) == [renamed, Self.linear])
        #expect(try store.remove(id: Self.linear.id) == [renamed])

        try Data("{".utf8).write(to: store.fileURL)
        #expect(throws: (any Error).self) { try store.add(Self.linear) }
        #expect(try String(contentsOf: store.fileURL, encoding: .utf8) == "{")
    }

    @Test("Refuses a name that could pass for Ohm's, a name in use, and what can't run")
    func validates() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try store.add(Self.github)
        let command = OhmUserMCPServer.Transport.stdio(command: "x", args: [], env: [:])
        func refuses(_ name: String, _ transport: OhmUserMCPServer.Transport = command) -> Bool {
            (try? store.add(OhmUserMCPServer(name: name, transport: transport))) == nil
        }
        // Agents take `mcp__ohm__*` and `ohm_*` for Ohm's own tools, which need no approval.
        for name in ["ohm", " OHM ", "ohm__x", "ohm!", "Ohm_browser", "", "  ", "GitHub"] { #expect(refuses(name)) }
        #expect(refuses("a", .stdio(command: " ", args: [], env: [:])))
        #expect(refuses("a", .stdio(command: "x", args: [], env: ["A;rm": "1"])))
        for url in ["", "example.com", "file:///etc/passwd", "https://"] {
            #expect(refuses("a", .http(url: url, headers: [:], kind: .http)))
        }
        #expect(refuses("a", .http(url: "https://a.dev", headers: ["A": "b\r\nC: d"], kind: .http)))
        #expect(try store.add(OhmUserMCPServer(name: "my docs.v2", transport: command)).last?.name == "my_docs_v2")

        // Someone may have edited the file.
        let saved = try String(contentsOf: store.fileURL, encoding: .utf8)
        try Data(saved.replacingOccurrences(of: "\"github\"", with: "\"ohm__x\"").utf8).write(to: store.fileURL)
        #expect(store.enabledServers().map(\.name) == ["my_docs_v2"])
    }

    // MARK: - Actions - Agents

    @Test("A private Space, a turn without tools and a server that is off give an agent none")
    func limitsServers() {
        #expect(request([Self.github]).activeMCPServers == [Self.github])
        #expect(request([Self.github], isPrivate: true).activeMCPServers.isEmpty)
        #expect(request([Self.github], forbidsTools: true).activeMCPServers.isEmpty)
        var off = Self.github
        off.isEnabled = false
        #expect(request([off]).activeMCPServers.isEmpty)
    }

    @Test("A changed server starts a new session in every agent, and one that is off changes nothing")
    func changesWarmKeys() {
        var (edited, off) = (Self.github, Self.linear)
        edited.transport = .stdio(command: "npx", args: ["-y", "gh mcp"], env: ["TOKEN": "other"])
        off.isEnabled = false
        let (none, one) = (request([]), request([Self.github]))
        for other in [none, request([edited]), request([Self.github, Self.linear])] {
            #expect(ClaudeCodeHarness.WarmKey(request: one) != ClaudeCodeHarness.WarmKey(request: other))
            #expect(CodexHarness.WarmKey(request: one) != CodexHarness.WarmKey(request: other))
            #expect(ACPHarness.WarmKey(request: one) != ACPHarness.WarmKey(request: other))
        }
        let same = request([Self.github, off])
        #expect(CodexHarness.WarmKey(request: one).mcpServers == CodexHarness.WarmKey(request: same).mcpServers)
        #expect(!CodexHarness.WarmKey(request: one).mcpServers.contains("s3cret"))
    }

    @Test("Claude gets the servers in its private config, and only Ohm's tools run without asking")
    func tellsClaude() throws {
        let asking = request([Self.github, Self.events])
        let (folder, path) = try ClaudeCodeHarness.makeMCPConfig(ohmPath: "ohm", baseMCPArgs: ["mcp"], request: asking)
        defer { folder.map(SubprocessLifecycle.removePrivateTempDir) }
        let config = try #require(path)
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(filePath: config))) as? [String: Any]
        let servers = try #require(root?["mcpServers"] as? [String: [String: Any]])
        #expect(Set(servers.keys) == ["ohm", "github", "events"])
        #expect(servers["github"]?["env"] as? [String: String] == ["TOKEN": "s3cret\"$x"])
        #expect(servers["events"]?["type"] as? String == "sse")

        func arguments(_ request: HarnessRequest) -> [String] {
            ClaudeCodeHarness.buildArguments(
                executablePath: "claude", request: request, mcpConfigPath: config, inputFormatStreamJSON: true)
        }
        let args = arguments(asking)
        #expect(args.contains("--strict-mcp-config") && args.contains("--permission-prompt-tool"))
        #expect(args[args.firstIndex(of: "--allowedTools")! + 1] == "mcp__ohm__*")
        #expect(args[args.firstIndex(of: "--settings")! + 1].contains(#""ask":["mcp__github__*","mcp__events__*"]"#))
        #expect(!arguments(request([Self.github], dial: .look)).contains("--permission-prompt-tool"))
        #expect(!arguments(request([])).contains("--permission-prompt-tool"))
    }

    @Test("Codex gets the servers without a token on its command line, and never one merged into its own of that name")
    func tellsCodex() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write("[mcp_servers.linear]\ncommand = \"own\"\n", to: "config.toml")
        let args = CodexHarness.appServerArguments(
            executablePath: "/nonexistent/codex", request: request([Self.github, Self.linear, Self.events]),
            codexHome: home)
        #expect(args.contains("mcp_servers.linear.enabled=false"))
        #expect(
            args.contains("mcp_servers.linear-ohm.enabled=true") && args.contains("mcp_servers.github.enabled=true"))
        #expect(args.contains(#"mcp_servers.linear-ohm.env_http_headers={"Authorization"="OHM_MCP_SECRET_1_0"}"#))
        #expect(!args.contains { $0.contains("s3cret") || $0.contains("mcp_servers.events") })

        // The shell hands the server its own variables and arguments, whatever they hold.
        let probe = OhmUserMCPServer(
            name: "probe",
            transport: .stdio(command: "/usr/bin/printenv", args: ["TOKEN"], env: ["TOKEN": "a\"$(id)' b"]))
        let told = OhmUserMCPServer.codexOverrides(for: [probe])
        let list = try #require(told.arguments.first { $0.hasPrefix("mcp_servers.probe.args=") })
        let words = try JSONDecoder().decode([String].self, from: Data(list.drop { $0 != "[" }.utf8))
        let process = Process()
        let output = Pipe()
        (process.executableURL, process.arguments) = (URL(filePath: "/bin/sh"), words)
        (process.environment, process.standardOutput) = (told.environment, output)
        try process.run()
        process.waitUntilExit()
        #expect(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self) == "a\"$(id)' b\n")
    }

    @Test("Codex's question about a server's tool goes to the person, and one of another kind doesn't")
    func asksForCodex() {
        let asking = request([Self.github])
        func approval(_ params: [String: Any]) -> AgentApprovalRequest? {
            CodexHarness.mcpToolApproval(in: params, for: asking)
        }
        let meta: [String: Any] = ["codex_approval_kind": "mcp_tool_call", "tool_params": ["title": "Bug"]]
        let asked = approval(["serverName": "github", "message": "Allow it?", "_meta": meta])
        #expect(asked?.actionSummary == "Allow it?" && asked?.detail == #"{"title":"Bug"}"#)
        #expect(approval(["serverName": "github", "message": "Your name?"]) == nil)
        #expect(approval(["serverName": "ohm", "message": "Allow it?", "_meta": meta]) == nil)
    }

    @Test("An ACP agent gets the kinds of server it takes, and asks before their tools run")
    func tellsACPAgent() async {
        let asking = request([Self.github, Self.linear, Self.events])
        func payload(_ capabilities: [String: Any]) -> [[String: Any]] {
            ACPHarness.buildMCPServersPayload(
                ohmExecutablePath: "ohm", ohmMCPBaseArgs: ["mcp"], socketPath: "/tmp/ohm.sock", nonce: nil,
                userServers: asking.activeMCPServers,
                remoteKinds: ACPHarness.remoteMCPKinds(in: ["agentCapabilities": capabilities]))
        }
        func names(_ payload: [[String: Any]]) -> [String?] { payload.map { $0["name"] as? String } }
        #expect(names(payload([:])) == ["ohm", "github"])
        let all = payload(["mcpCapabilities": ["http": true, "sse": true]])
        #expect(names(all) == ["ohm", "github", "linear", "events"])
        #expect(all[1]["env"] as? [[String: String]] == [["name": "TOKEN", "value": "s3cret\"$x"]])
        #expect(all[2]["type"] as? String == "http" && all[3]["type"] as? String == "sse")

        let call: [String: Any] = ["kind": "fetch", "serverName": "github", "rawInput": ["title": "Bug"]]
        let options = [["optionId": "yes", "kind": "allow_once"], ["optionId": "no", "kind": "reject_once"]]
        let reply = await ACPHarness.reply(
            toAgentRequest: "session/request_permission", id: 1, params: ["toolCall": call, "options": options],
            for: asking)
        #expect(reply.deniedPermission)
    }

    @Test("Arguments read back from a command line as they were")
    func readsArguments() {
        let words = ["-y", "a b", "it's", "say \"hi\"", "C:\\x", "", "$HOME", "é"]
        #expect(OhmUserMCPServer.words(in: OhmUserMCPServer.commandLine(of: words)) == words)
    }

    @Test("A variable that isn't set takes what needs it along, and a default stands in for it")
    func resolvesVariables() {
        let server = OhmUserMCPServer(
            name: "a",
            transport: .stdio(
                command: "x", args: ["${DIR:-/tmp}"], env: ["A": "Bearer ${SET}", "B": "${UNSET}", "C": "$PLAIN"]))
        #expect(
            server.resolved(in: ["SET": "1"]).transport
                == .stdio(command: "x", args: ["/tmp"], env: ["A": "Bearer 1", "C": "$PLAIN"]))
    }
}
