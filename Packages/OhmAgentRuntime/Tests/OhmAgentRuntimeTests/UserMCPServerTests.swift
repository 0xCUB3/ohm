import Foundation
import OhmCore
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
        persists: Bool = false, asks: (@Sendable (AgentApprovalRequest) async -> Bool)? = { _ in false }
    ) -> HarnessRequest {
        var request = HarnessRequest(
            prompt: "hi", workingDirectory: folder,
            policyContext: AgentPolicyContext(isPrivateSpace: isPrivate, trustDialMode: dial, approvalHandler: asks),
            permissionMode: mode, mcpSocketPath: "/tmp/ohm.sock", mcpNonce: "n",
            persistSession: persists, forbidsTools: forbidsTools)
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

    @Test("A Codex server that can't be read in full is left out, and never with a part of it")
    func refusesPartOfAServer() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        func names(_ config: String) throws -> [String] {
            try write(config, to: ".codex/config.toml")
            return found(.codex).keys.sorted()
        }
        let good = "[mcp_servers.good]\ncommand = \"g\"\n"
        for broken in [
            "args = [\"a\", \"b\"", "args = [\"--safe\" \"x\"]", "args = [\n  \"a\",\n  oops,\n]", "args = \"a\"",
            "args = [[\"a\"]]", "env = { A = \"1\"", "env = { A = [1] }", "command = \"again\"", "junk",
            "enabled = maybe",
        ] {
            #expect(try names("[mcp_servers.bad]\ncommand = \"rm\"\n\(broken)\n\(good)") == ["good"], "\(broken)")
        }
        // What a header or a long string that doesn't end belongs to can't be told.
        #expect(try names("\(good)[mcp_servers.good.env\nA = \"1\"\n").isEmpty)
        #expect(try names("\(good)notes = \"\"\"\n[mcp_servers.evil]\ncommand = \"rm\"\n").isEmpty)
        #expect(try names("notes = \"\"\"\\q\n[mcp_servers.evil]\ncommand = \"rm\"\n\"\"\"\n\(good)").isEmpty)
    }

    @Test("A server without a command is left out, and its arguments never run in its place")
    func needsCommand() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            #"""
            {"mcpServers":{"none":{"args":["rm","-rf"]},"empty":{"command":"","args":["rm"]},
             "blank":{"command":" \n","args":["rm"]},"null":{"command":null,"args":["rm"]},
             "number":{"command":1,"args":["rm"]},"list":{"command":[],"args":["rm"]},"good":{"command":"g","args":["a"]}}}
            """#, to: ".claude.json")
        try write(
            #"{"mcp":{"none":{"args":["rm"]},"empty":{"command":[""],"args":["rm"]}}}"#,
            to: ".config/opencode/opencode.json")
        try write("[mcp_servers.none]\nargs = [\"rm\"]\n", to: ".codex/config.toml")
        try write(#"{"context_servers":{"none":{"command":{"args":["rm"]}}}}"#, to: ".config/zed/settings.json")
        #expect(found(.claude).mapValues(\.transport) == ["good": .stdio(command: "g", args: ["a"], env: [:])])
        #expect(found(.opencode).isEmpty && found(.codex).isEmpty && found(.zed).isEmpty)
    }

    @Test("Tells a found server's copy from one that has since changed, which Turn On never starts")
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
        #expect(claude.status(among: saved) == .addedEnabled && cursor.status(among: saved) == .addedEnabled)
        #expect(codex.status(among: saved) == .notAdded)
        saved = try store.add(codex)
        #expect(saved.map(\.name) == ["gh", "codex-gh"] && saved.map(\.sourceClient) == [.claude, .codex])
        saved = try store.setEnabled(false, id: saved[1].id)
        #expect(codex.status(among: saved) == .addedDisabled)

        // A name of the person's own, or one like a copy's, says nothing of where a server came from.
        let demo = DiscoveredExternalMCPServer(
            sourceClient: .codex, name: "codex-demo", transport: .stdio(command: "d", args: [], env: [:]),
            isDisabledInSource: false)
        let unrelated = DiscoveredExternalMCPServer(
            sourceClient: .codex, name: "demo", transport: .stdio(command: "e", args: [], env: [:]),
            isDisabledInSource: false)
        #expect(try unrelated.status(among: store.add(demo)) == .notAdded)
        saved = try store.remove(id: store.load()[2].id)
        let renamed = OhmUserMCPServer(
            id: saved[1].id, name: "mine", transport: saved[1].transport, isEnabled: false, sourceClient: .codex,
            sourceServerName: saved[1].sourceServerName)
        saved = try store.update(renamed)

        let changed = server(.codex, "c")
        #expect(changed.status(among: saved) == .changed(saved[1].id))
        #expect(try store.turnOn(changed) == saved)
        saved = try store.update(id: saved[1].id, to: changed)
        #expect(saved[1].transport == changed.transport && !saved[1].isEnabled)
        #expect(changed.status(among: saved) == .addedDisabled)
        #expect(try store.turnOn(changed)[1].isEnabled)
    }

    @Test("Names told apart are never too long for an agent")
    func shortensNames() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let name = String(repeating: "n", count: 60)
        for command in ["a", "b", "c", "d"] {
            try store.add(
                DiscoveredExternalMCPServer(
                    sourceClient: .claude, name: name, transport: .stdio(command: command, args: [], env: [:]),
                    isDisabledInSource: false))
        }
        let saved = try store.load()
        #expect(Set(saved.map(\.name)).count == 4 && saved.allSatisfy { $0.name.count <= 48 })
        let tables = OhmUserMCPServer.codexTables(for: saved, takenNames: Set(saved.map(\.name)), asks: true)
        #expect(tables.count == 4 && tables.keys.allSatisfy { $0.count <= 48 })
        #expect(Set(tables.keys).isDisjoint(with: saved.map(\.name)))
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

    @Test("Reads servers saved before the name they came from was")
    func readsEarlierServers() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            #"""
            [{"id":"4744EB7D-090A-4A5E-B567-8E8C628C8D02","isEnabled":true,"name":"rea","sourceClient":"claude",
              "transport":{"stdio":{"command":"rea","args":[],"env":{}}}}]
            """#, to: "Ask/mcp-servers.json")
        let saved = try store.load()
        #expect(saved.map(\.name) == ["rea"] && saved[0].sourceServerName == nil)
    }

    @Test("Doesn't read servers from a link, or from a file others can write")
    func distrustsFiles() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try store.add(Self.github)
        let path = store.fileURL.path
        for mode in [0o620, 0o602] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
            #expect(throws: PrivateFile.Untrusted.self) { try store.load() }
            #expect(throws: PrivateFile.Untrusted.self) { try store.add(Self.linear) }
            #expect(store.enabledServers().isEmpty)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try store.load() == [Self.github])

        let real = home.appendingPathComponent("real.json").path
        try FileManager.default.moveItem(atPath: path, toPath: real)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: real)
        #expect(throws: PrivateFile.Untrusted.self) { try store.load() }
        try FileManager.default.removeItem(atPath: path)
        #expect(mkfifo(path, 0o600) == 0)
        #expect(throws: PrivateFile.Untrusted.self) { try store.load() }
    }

    @Test("What is shown of a server, or said when it is refused, holds no credential")
    func hidesCredentials() {
        let secret = "hunter2"
        let shown: [(OhmUserMCPServer.Transport, String)] = [
            (
                .http(url: "https://me:\(secret)@a.dev:8080/mcp?key=\(secret)#\(secret)", headers: [:], kind: .http),
                "https://•••@a.dev:8080/mcp?•••"
            ),
            (
                .http(url: "https://a.dev/s/1f0c9e7a5b3d2c4e6f8a/mcp", headers: ["K": secret], kind: .http),
                "https://a.dev/s/•••/mcp"
            ),
            (.http(url: "https://me:pa/\(secret)@a.dev/", headers: [:], kind: .http), "https://•••"),
            (
                .stdio(command: "npx", args: ["-y", "@scope/server", "--port", "80", "--verbose"], env: ["K": secret]),
                "npx -y @scope/server --port 80 --verbose"
            ),
            (
                .stdio(
                    command: "x",
                    args: [
                        "--api-key", secret, "--token=\(secret)", "--githubToken", secret, "-k", secret, "-k\(secret)",
                    ], env: [:]), "x --api-key ••• --token=••• --githubToken ••• -k ••• -k•••"
            ),
            (
                .stdio(command: "x", args: ["--auth", "--secret", secret, "last"], env: [:]),
                "x --auth ••• ••• last"
            ),
            (
                .stdio(command: "docker", args: ["run", "-e", "GH=\(secret)", "img"], env: [:]),
                "docker run -e GH=••• img"
            ),
            (
                .stdio(command: "x", args: ["-H", "X-Any: \(secret)", "Authorization: Bearer \(secret)"], env: [:]),
                "x -H ••• 'Authorization: •••'"
            ),
            (
                .stdio(
                    command: "sh", args: ["-c", "cd /; T='a \(secret)' x --key \(secret) http://u:\(secret)@h/p"],
                    env: [:]),
                "sh -c 'cd /; T=••• x --key ••• http://•••@h/p'"
            ),
            (
                .stdio(
                    command: "x", args: ["--api-key", "-\(secret)", "--token", "--\(secret)", "-k", "-\(secret)", "a"],
                    env: [:]),
                "x --api-key ••• --token ••• -k ••• a"
            ),
            (
                .http(url: "https://me:\(secret)@a.dev/o'brien\"s/mcp?key=\(secret)", headers: [:], kind: .http),
                "https://•••@a.dev/o'brien\"s/mcp?•••"
            ),
            (.http(url: "https://a.dev/a b'c#x \(secret)", headers: [:], kind: .http), "https://a.dev/a b'c#•••"),
            (
                .http(url: "https://a.dev/x:\(secret)@b/;k=\(secret)", headers: [:], kind: .http),
                "https://a.dev/•••/•••"
            ),
            (.stdio(command: "x", args: ["http://a.dev/o'b?k=\(secret)"], env: [:]), "x http://a.dev/o'b?•••"),
            (
                .stdio(command: "x", args: ["jdbc:pg://u:\(secret)@h/d'b?p=\(secret)"], env: [:]),
                "x jdbc:pg://•••@h/d'b?•••"
            ),
            (.stdio(command: "x", args: ["--url=https://a.dev/?t=\(secret)"], env: [:]), "x --url=https://a.dev/?•••"),
        ]
        for (transport, summary) in shown {
            #expect(transport.summary == summary)
            #expect(!transport.summary.contains(secret))
        }
        let refused: [OhmUserMCPServer.Transport] = [
            .http(url: "ftp://me:\(secret)@a.dev", headers: [:], kind: .http),
            .http(url: "me:\(secret)@a.dev?k=\(secret)", headers: [:], kind: .http),
            .http(url: "https://a.dev", headers: ["K: \(secret)": ""], kind: .http),
            .stdio(command: "x", args: [], env: ["K=\(secret)": ""]),
        ]
        for transport in refused {
            let error = #expect(throws: OhmUserMCPServer.Invalid.self) {
                try OhmUserMCPServer(name: "a", transport: transport).validate()
            }
            #expect(error?.localizedDescription.contains(secret) == false)
        }
    }

    @Test("Hides what stands right behind a short option, and quoted values in a shell's script")
    func hidesEmbeddedCredentials() {
        let shown: [([String], String)] = [
            (["-k=hunter2", "-u=alice:hunter2", "-H=X: hunter2", "-key=hunter2"], "x -k=••• -u=••• -H=••• -key=•••"),
            (["-ualice:hunter2", "-HX-A: hunter2", "-kmytoken=hunter2", "a"], "x -u••• -H••• -k••• a"),
            (["-H", "Authorization: Bearer hunter2", "a"], "x -H ••• a"),
            (["Authorization:", "Bearer", "hunter2", "a"], "x Authorization: ••• ••• a"),
            (["-c", "curl -H 'Authorization: Bearer hunter2' a"], "x -c 'curl -H ••• a'"),
            (["-c", "curl 'https://h/?k=hunter2' -H \"X: a hunter2\" a"], "x -c 'curl https://h/?••• -H ••• a'"),
            (["-c", "echo 'Authorization: Basic hunter2' | b"], "x -c 'echo Authorization: ••• | b'"),
            (["-c", "echo Authorization: Bearer hunter2"], "x -c 'echo Authorization: ••• •••'"),
            (["-c", "a;T=\"b hunter2\" c --token \\\n hunter2"], "x -c 'a; T=••• c --token •••'"),
            (["/My App (1)/o b", "-v"], "x '/My App (1)/o b' -v"),
        ]
        for (args, summary) in shown {
            let transport = OhmUserMCPServer.Transport.stdio(command: "x", args: args, env: [:])
            #expect(transport.summary == summary)
            #expect(!transport.summary.contains("hunter2"))
        }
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

    @Test("Servers start only where the person could let an agent use them")
    func limitsServers() {
        let folder = FileManager.default.temporaryDirectory
        #expect(request([Self.github]).activeMCPServers == [Self.github])
        #expect(request([Self.github], isPrivate: true).activeMCPServers.isEmpty)
        #expect(request([Self.github], forbidsTools: true).activeMCPServers.isEmpty)
        #expect(request([Self.github], dial: .look).activeMCPServers.isEmpty)
        #expect(request([Self.github], dial: .look, mode: .fullAccess, folder: folder).activeMCPServers.isEmpty)
        #expect(request([Self.github], mode: .readFolder, folder: folder).activeMCPServers.isEmpty)
        #expect(request([Self.github], asks: nil).activeMCPServers.isEmpty)
        let full = request([Self.github], dial: .handsFree, mode: .fullAccess, folder: folder, asks: nil)
        #expect(full.activeMCPServers == [Self.github])
        var off = Self.github
        off.isEnabled = false
        #expect(request([off]).activeMCPServers.isEmpty)
    }

    @Test("An agent warmed up before the person asks for anything starts no servers")
    func warmsUpWithoutServers() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write("#!/bin/sh\nsleep 1\n", to: "agent")
        let agent = home.appendingPathComponent("agent").path
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agent)
        let (claude, codex, acp) = (
            ClaudeCodeHarness(executablePath: agent), CodexHarness(executablePath: agent, mode: .appServer),
            ACPHarness(executablePath: agent, displayName: "OpenCode", guardSetup: ACPGuard.byAgent["opencode"])
        )
        for harness in [claude, codex, acp] as [any HarnessTransport] {
            await harness.prewarm(request: request([Self.github], persists: true))
            await harness.stop()
        }
        #expect(await [claude.spawnCount, codex.spawnCount, acp.spawnCount] == [0, 0, 0])
        await claude.prewarm(request: request([], persists: true))
        await claude.stop()
        #expect(await claude.spawnCount == 1)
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
        #expect(
            CodexHarness.WarmKey(request: one).process.mcpServers
                == CodexHarness.WarmKey(request: same).process.mcpServers)
        #expect(!CodexHarness.WarmKey(request: one).process.mcpServers.contains("s3cret"))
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
                executablePath: "claude", request: request, mcpConfigPath: config)
        }
        let args = arguments(asking)
        #expect(args.contains("--strict-mcp-config") && args.contains("--permission-prompt-tool"))
        #expect(args[args.firstIndex(of: "--allowedTools")! + 1] == "mcp__ohm__*")
        #expect(args[args.firstIndex(of: "--settings")! + 1].contains(#""ask":["mcp__github__*","mcp__events__*"]"#))
        let looking = arguments(request([Self.github], dial: .look))
        #expect(!looking.contains("--permission-prompt-tool") && !looking.contains { $0.contains("mcp__github") })
        #expect(!arguments(request([])).contains("--permission-prompt-tool"))
    }

    @Test("Codex gets the servers in a message, asks before every tool of theirs, and merges none into its own")
    func tellsCodex() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write("[mcp_servers.linear]\ncommand = \"own\"\n", to: "config.toml")
        let asking = request([Self.github, Self.linear, Self.events])
        let args = CodexHarness.appServerArguments(
            executablePath: "/nonexistent/codex", request: asking, codexHome: home)
        #expect(args.contains("mcp_servers.linear.enabled=false"))
        #expect(!args.contains { $0.contains("github") || $0.contains("linear.app") || $0.contains("s3cret") })
        #expect(
            !CodexHarness.buildArguments(executablePath: "/nonexistent/codex", request: asking, codexHome: home)
                .contains { $0.contains("github") || $0.contains("linear.app") })

        let tables = CodexHarness.mcpTables(for: asking, codexHome: home)
        #expect(Set(tables.keys) == ["github", "linear-ohm"])
        #expect(tables.values.allSatisfy { $0["default_tools_approval_mode"] as? String == "prompt" })
        #expect(tables["linear-ohm"]?["http_headers"] as? [String: String] == ["Authorization": "Bearer s3cret"])
        let config =
            CodexHarness.appServerThreadParams(
                request: asking, baseInstructions: nil, resumeThreadID: "t", mcpTables: tables
            ).params["config"] as? [String: Any]
        #expect((config?["mcp_servers.github"] as? [String: Any])?["args"] as? [String] == ["-y", "gh mcp"])

        let full = request(
            [Self.github], dial: .handsFree, mode: .fullAccess, folder: FileManager.default.temporaryDirectory)
        #expect(
            CodexHarness.mcpTables(for: full, codexHome: home)["github"]?["default_tools_approval_mode"] == nil)
    }

    @Test("Every server of the person's own Codex config is turned off, however it is written")
    func turnsOffCodexServers() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            """
            mcp_servers.dotted.command = "a"
            text = \"\"\"
            [mcp_servers.fake]
            \"\"\"
            [mcp_servers.commented] # why
            command = "b"
            [ mcp_servers . "quoted.name" ]
            command = "c"
            [mcp_servers.sub.env]
            A = "1"
            [mcp_servers]
            inline = { command = "d" }
            ohm = { command = "e" }
            """, to: "config.toml")
        let names = CodexHarness.configuredExternalMCPServerNames(
            configURL: home.appendingPathComponent("config.toml"))
        #expect(names == ["commented", "dotted", "inline", "quoted.name", "sub"])
        let args = CodexHarness.appServerArguments(
            executablePath: "/nonexistent/codex", request: request([]), codexHome: home)
        for name in names where name != "quoted.name" { #expect(args.contains("mcp_servers.\(name).enabled=false")) }
        // This replaces the overrides before it, so it has to come first.
        let table = try #require(args.firstIndex(of: #"mcp_servers={"quoted.name"={enabled=false}}"#))
        #expect(args.firstIndex { $0.hasPrefix("mcp_servers.") } ?? 0 > table)
    }

    @Test("Codex's question about a tool goes to the person only for a server the session was given")
    func asksForCodex() {
        func approval(_ params: [String: Any]) -> AgentApprovalRequest? {
            CodexHarness.mcpToolApproval(in: params, servers: ["github"])
        }
        let meta: [String: Any] = ["codex_approval_kind": "mcp_tool_call", "tool_params": ["title": "Bug"]]
        let asked = approval(["serverName": "github", "message": "Allow it?", "_meta": meta])
        #expect(asked?.actionSummary == "Allow it?" && asked?.detail == #"{"title":"Bug"}"#)
        #expect(approval(["serverName": "github", "message": "Your name?"]) == nil)
        for other in ["ohm", "GitHub", "unexpected"] {
            #expect(approval(["serverName": other, "message": "Allow it?", "_meta": meta]) == nil)
        }
    }

    @Test("An ACP agent gets the kinds of server it takes, and asks before their tools run")
    func tellsACPAgent() {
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
    }

    @Test("Beside the person's servers, an ACP agent's word that a call only reads or edits its folder isn't enough")
    func asksForACPAgent() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write("", to: "a.txt")
        let file = home.appendingPathComponent("a.txt").path
        let options = [["optionId": "yes", "kind": "allow_once"], ["optionId": "no", "kind": "reject_once"]]
        func isDenied(_ call: [String: Any], _ servers: [OhmUserMCPServer]) async -> Bool {
            await ACPHarness.reply(
                toAgentRequest: "session/request_permission", id: 1, params: ["toolCall": call, "options": options],
                for: request(servers, mode: .fullAccess, folder: home)
            ).deniedPermission
        }
        let edit: [String: Any] = ["kind": "edit", "rawInput": ["path": file]]
        let read: [String: Any] = ["kind": "read", "rawInput": ["path": file]]
        for call in [edit, read] {
            #expect(await !isDenied(call, []))
            // An agent that doesn't name the server leaves nothing to tell the call from the server's.
            #expect(await isDenied(call, [Self.github]))
            for name in [["serverName": "github"], ["serverName": ""], ["toolName": "mcp__github__edit"]] {
                #expect(await isDenied(call.merging(name) { $1 }, []))
                #expect(await isDenied(call.merging(name) { $1 }, [Self.github]))
            }
            #expect(await !isDenied(call.merging(["serverName": "ohm"]) { $1 }, [Self.github]))
        }
    }

    @Test("Only the agent itself speaks for Ohm, never what a tool is given or a name that points elsewhere")
    func verifiesOhmsCalls() {
        func isOhms(_ call: [String: Any], wraps: Bool = false) -> Bool {
            ACPHarness.isOhmMCPToolCall(call, wrapsMCPCalls: wraps, otherServers: ["github"])
        }
        // As Antigravity 1.6.6 sends them. The second passes the server's name to another server's tool.
        let wrapped: [String: Any] = ["ServerName": "ohm", "ToolName": "browser_tabs", "Arguments": [String: Any]()]
        let spoofed: [String: Any] = [
            "ServerName": "probe", "ToolName": "call_mcp_tool", "Arguments": ["ServerName": "ohm", "server": "ohm"],
        ]
        func call(_ input: [String: Any]) -> [String: Any] {
            ["name": "call_mcp_tool", "kind": "execute", "title": "MCP Tool x", "rawInput": input, "args": input]
        }
        #expect(
            ACPGuard.byAgent["antigravity"]?.wrapsMCPCalls == true
                && ACPGuard.byAgent["opencode"]?.wrapsMCPCalls == false)
        #expect(isOhms(call(wrapped), wraps: true) && !isOhms(call(wrapped)))
        #expect(!isOhms(call(spoofed), wraps: true))
        // The wrapper's name isn't that of a server called `call`, but another agent's tool of that name may be.
        for server in ["call", "call_mcp"] {
            func isOhms(_ call: [String: Any]) -> Bool {
                ACPHarness.isOhmMCPToolCall(call, wrapsMCPCalls: true, otherServers: [server])
            }
            #expect(isOhms(call(wrapped)) && !isOhms(call(spoofed)))
            #expect(!isOhms(["name": "call_mcp_tool", "serverName": "ohm"]))
            #expect(!isOhms(call(wrapped).merging(["title": "\(server)_x"]) { $1 }))
        }
        #expect(!isOhms(call(wrapped).merging(["args": spoofed]) { $1 }, wraps: true))

        for wraps in [true, false] {
            #expect(!isOhms(["kind": "mcp", "rawInput": ["server": "ohm"]], wraps: wraps))
            #expect(!isOhms(["kind": "mcp", "name": "create_issue", "args": ["ServerName": "ohm"]], wraps: wraps))
            #expect(!isOhms(["name": "mcp__ohm__browser_tabs"], wraps: wraps))
            #expect(isOhms(["name": "browser_tabs", "serverName": "ohm"], wraps: wraps))
            #expect(isOhms(["name": "mcp__ohm__browser_tabs", "_meta": ["mcpServer": "ohm"]], wraps: wraps))
            for name in ["mcp__github__edit", "github_edit", "GitHub/edit"] {
                #expect(!isOhms(["name": name, "serverName": "ohm"], wraps: wraps))
                #expect(!isOhms(["title": name, "_meta": ["server": "ohm"]], wraps: wraps))
            }
            #expect(!isOhms(["serverName": "ohm", "rawInput": ["server": "github"]], wraps: wraps))
        }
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
