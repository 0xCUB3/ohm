import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// Answers each turn with the next of `answers`, recording what it was asked.
private final class ScriptedTransport: HarnessTransport {
    let kind = HarnessKind.claudeCode
    private let answers: Mutex<[HarnessEvent]>
    private let asked = Mutex<[HarnessRequest]>([])

    var requests: [HarnessRequest] { asked.withLock { $0 } }

    init(_ answers: [HarnessEvent]) { self.answers = Mutex(answers) }

    func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        asked.withLock { $0.append(request) }
        let next = answers.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        return AsyncStream { continuation in
            if let next { continuation.yield(next) }
            continuation.finish()
        }
    }

    func stop() async {}
}

@Suite("Chat titles and last-known agents")
struct ChatTitleTests {
    /// Settings of a Mac whose `agents` list the given models, each as (ID, what its catalog says).
    private func settings(
        _ agents: [(id: String, models: [(String, String)])], signedIn: HarnessAuthStatus = .authenticated
    ) -> LocalProviderSettingsService {
        let report = HarnessDiscoveryReport(
            loginShell: "/bin/zsh", discoveryPATH: [],
            harnesses: agents.map { agent in
                DiscoveredHarness(
                    name: agent.id, executablePath: "/x/\(agent.id)", authStatus: signedIn, providerID: agent.id,
                    listedModels: agent.models.map { HarnessListedModel(id: $0.0, name: $0.0, summary: $0.1) })
            })
        return LocalProviderSettingsService(
            storageURL: FileManager.default.temporaryDirectory
                .appending(path: "ohm-\(UUID().uuidString)/providers.json"),
            scanOverride: { _, _ in report })
    }

    private func picks(_ service: LocalProviderSettingsService, for providerID: String) -> [String] {
        ChatTitleChoice.automatic.candidates(from: service.snapshot().titleModels ?? [], for: providerID).map(\.id)
    }

    private let request = ChatTitleRequest(prompt: "How do I repot a fig?", reply: "In spring.", providerID: "claude")

    @Test("Automatic follows what each catalog says, whatever the models are called")
    func automaticFollowsCatalogs() {
        // Names no one has heard of, and no prices: a current small model, then the next newest.
        let unnamed = settings([
            (
                "codex",
                [
                    ("zephyr-9", "Our most capable model."), ("wisp-8", "Legacy fast model for simpler tasks."),
                    ("wisp-9.1", "Fast and affordable model for easier tasks."),
                    ("wisp-9", "Fast and affordable model for easier tasks."),
                ]
            )
        ])
        #expect(picks(unnamed, for: "codex") == ["codex/wisp-9.1", "codex/wisp-9"])

        // Prices win over words, for one small request rather than by the output price alone.
        let priced = settings([
            ("claude", [("a", "Fastest · $3/$4 per Mtok"), ("b", "Deep thinker · $0.2/$9 per Mtok")])
        ])
        #expect(picks(priced, for: "claude") == ["claude/b", "claude/a"])

        // A chat stays with its own provider, and leaves it only when that lists nothing small.
        let several = settings([
            ("codex", [("wisp", "Affordable")]), ("claude", [("tiny", "Fastest"), ("huge", "For hard problems")]),
            ("antigravity", []),
        ])
        #expect(picks(several, for: "claude") == ["claude/tiny"])
        #expect(picks(several, for: "codex") == ["codex/wisp"])
        #expect(picks(several, for: "antigravity") == ["codex/wisp", "claude/tiny"])

        // Nothing says what is small, or no one is signed in: nothing is picked, though a listed model can be chosen.
        let silent = settings([("claude", [("x", "A model"), ("y", "")])])
        #expect(picks(silent, for: "claude").isEmpty)
        let models = silent.snapshot().titleModels ?? []
        #expect(
            ChatTitleChoice.model(providerID: "claude", modelID: "y").candidates(from: models, for: "claude")
                .map(\.modelID) == ["y"])
        #expect(settings([("claude", [("tiny", "Fastest")])], signedIn: .unknown).snapshot().titleModels == [])
    }

    @Test("Catalog names keep embedded versions and distinguish them from context sizes")
    func modelReleaseNames() {
        for (id, name) in [
            ("gpt-4o", "GPT-4o"), ("deepseek-v3.2", "DeepSeek V3.2"), ("kimi-k3", "Kimi K3"),
            ("gpt-oss-120b", "gpt-oss-120b"),
        ] {
            let model = HarnessListedModel(id: "lab/\(id)", name: name, summary: "", fullName: id)
            #expect(model.releaseName == name)
        }
        let opus = HarnessListedModel(
            id: "opus[1m]", name: "Opus (1M context)", summary: "", fullName: "claude-opus-5-6[1m]")
        #expect(opus.releaseName.contains("5.6") && opus.releaseName.contains("1M context"))
    }

    @Test("Each agent's own catalog is read as it is written")
    func catalogsAreRead() throws {
        let claude = ClaudeCodeHarness.listedModels(
            from: "noise\n" + #"{"type":"control_response","response":{"response":{"models":["#
                + #"{"value":"default","resolvedModel":"claude-big-7","description":"Big 7 · All"},"#
                + #"{"value":"small","resolvedModel":"claude-small-7-1-20270401","description":"Small 7.1 · Fastest"},"#
                + #"{"value":"opus[1m]","resolvedModel":"claude-opus-5-6[1m]","displayName":"Opus (1M context)","#
                + #""description":"Opus 5.6 with 1M context · Long tasks"},"#
                + #"{"value":"big","resolvedModel":"claude-big-7","displayName":"Big 7 Plus"}]}}}"#
        )
        #expect(claude.map(\.id) == ["small", "opus[1m]", "big"])
        let catalog = HarnessModelCatalog()
        #expect(catalog.models(for: .claudeCode, listed: claude).filter(\.isDefault).map(\.id) == ["big"])
        #expect(catalog.displayName(for: "claude-big-7", listed: claude) == "Big 7 Plus")
        #expect(catalog.displayName(for: "opus[1m]", listed: claude) == "Opus 5.6 with 1M context")
        #expect(claude.first?.name == "Small 7.1" && claude.first?.version == [7, 1])

        // What an agent lists is what there is to choose, a model Ohm has never heard of included and one it no
        // longer has left out. An alias takes the name of the release it stands for now.
        let offered = HarnessModelCatalog().models(
            for: .claudeCode,
            listed: [
                HarnessListedModel(
                    id: "new", name: "New 9", summary: "", efforts: ["low", "max", "ultra", " ", " max "],
                    defaultEffort: "medium"),
                HarnessListedModel(id: "sonnet", name: "Sonnet", summary: "", fullName: "claude-sonnet-9-1"),
                HarnessListedModel(
                    id: "fable", name: "Fable", summary: "", efforts: ["ultra", "high"], defaultEffort: "ultra"),
            ])
        #expect(offered.map(\.name) == ["New 9", "Sonnet 9.1", "Fable"])
        #expect(offered.first?.efforts.map(\.rawValue) == ["low", "max", "ultra"])
        #expect(offered.last?.efforts.map(\.rawValue) == ["ultra", "high"])
        #expect(offered.map(\.defaultEffort.rawValue) == ["low", "high", "ultra"])
        #expect(offered.filter(\.isDefault).map(\.id) == ["new"])
        #expect(
            HarnessModelCatalog().models(
                for: .codex,
                listed: [offered[0]].map {
                    HarnessListedModel(id: $0.id, name: $0.name, summary: "")
                }
            ).first?.isDefault == true)

        let home = FileManager.default.temporaryDirectory.appending(path: "ohm-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let cache =
            #"{"models":[{"slug":"m-2.5","display_name":"M-2.5-Sol","description":"Affordable","#
            + #""default_reasoning_level":"persistent","supported_reasoning_levels":["#
            + #"{"effort":"high"},{"effort":"ultra"},{"effort":"persistent"}],"#
            + #""additional_speed_tiers":["fast"]},{"slug":"h","visibility":"hide"}]}"#
        try Data(cache.utf8).write(to: home.appending(path: "models_cache.json"))
        let codex = CodexHarness.listedModels(codexHome: home)
        #expect(codex.map(\.id) == ["m-2.5"] && codex.first?.version == [2, 5])
        #expect(codex.first?.name == "M-2.5 Sol" && codex.first?.supportsFast == true)
        let model = try #require(catalog.models(for: .codex, listed: codex).first)
        #expect(model.efforts.map(\.codexValue) == ["high", "ultra", "persistent"])
        #expect(model.defaultEffort.codexValue == "persistent")
    }

    @Test("A title takes one text-only request with nothing but the exchange")
    func onlyTheExchange() async throws {
        let transport = ScriptedTransport([.completed(finalText: "**\"Repotting a Fig\"**\nSure!")])
        let service = settings([("claude", [("tiny", "Fastest"), ("mid", "Simple tasks")])])
        #expect(await ChatTitleWriter(settings: service) { _ in transport }.title(for: request) == "Repotting a Fig")
        let asked = try #require(transport.requests.first)
        #expect(transport.requests.count == 1)
        #expect(asked.model == "tiny" && asked.forbidsTools && !asked.persistSession)
        #expect(asked.mcpSocketPath == nil && asked.workingDirectory == nil)
    }

    @Test("A failed pick, or one that reaches for a tool, gives way to the next once, and Off asks no one")
    func failuresAreBounded() async {
        let tool = HarnessEvent.toolCallStarted(name: "Bash", callID: "1")
        let transport = ScriptedTransport([tool, .failed(message: "gone"), .completed(finalText: "Too Late")])
        let service = settings([
            ("claude", [("tiny", "Fastest"), ("mid", "Quick"), ("other", "Simple tasks")])
        ])
        #expect(await ChatTitleWriter(settings: service) { _ in transport }.title(for: request) == nil)
        #expect(transport.requests.map(\.model) == ["tiny", "mid"])

        _ = service.apply(RemoteProviderSettingsPatch(titleChoice: .off))
        let idle = ScriptedTransport([.completed(finalText: "Never")])
        #expect(await ChatTitleWriter(settings: service) { _ in idle }.title(for: request) == nil)
        #expect(idle.requests.isEmpty)
    }

    @Test("A text-only turn starts Claude Code and Codex with their tools and other MCP servers off")
    func textOnlyArguments() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "ohm-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("[mcp_servers.mail]\ncommand = \"mail\"\n".utf8).write(to: home.appending(path: "config.toml"))
        let turn = HarnessRequest(prompt: "Hi", systemPrompt: "Name it.", forbidsTools: true)

        let claude = ClaudeCodeHarness.buildArguments(executablePath: "claude", request: turn, mcpConfigPath: nil)
        #expect(claude.contains("--strict-mcp-config") && claude.contains("--no-session-persistence"))
        #expect(claude.firstIndex(of: "--tools").map { claude[$0 + 1] } == "")
        #expect(claude.firstIndex(of: "--system-prompt").map { claude[$0 + 1] } == "Name it.")
        #expect(ClaudeCodeHarness.environment(for: turn, base: [:])["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == "1")

        for codex in [
            CodexHarness.appServerArguments(executablePath: "/missing/codex", request: turn, codexHome: home),
            CodexHarness.buildArguments(executablePath: "/missing/codex", request: turn, codexHome: home),
        ] {
            #expect(codex.contains("shell_tool") && codex.contains("web_search=\"disabled\""))
            #expect(codex.contains("mcp_servers.mail.enabled=false"))
        }
    }

    @Test("A paired device gets the last-known agents at once while a busy agent doesn't answer")
    func latestSnapshotNeverWaits() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "ohm-busy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appending(path: "claude")
        func install(_ script: String) throws {
            try "#!/bin/sh\n\(script)\n".write(to: claude, atomically: false, encoding: .utf8)
            chmod(claude.path, 0o755)
        }
        try install("exit 0")
        let service = LocalProviderSettingsService(
            storageURL: home.appending(path: "providers.json"), secretStore: InMemoryProviderSecretStore())
        _ = service.apply(RemoteProviderSettingsPatch(providerID: "claude", customBinaryPath: claude.path))
        func status(_ snapshot: RemoteProviderSettingsSnapshot) -> String? {
            snapshot.providers.first { $0.id == "claude" }?.authStatus
        }
        #expect(status(service.snapshot()) == "authenticated")

        try install("exec sleep 20")
        let start = ContinuousClock.now
        let answers = (0..<3).map { _ in service.latestSnapshot(forceRefresh: true) }
        #expect(start.duration(to: .now) < .seconds(1.5))
        #expect(answers.allSatisfy { status($0) == "authenticated" && $0.isRefreshing == true })
        #expect(answers.allSatisfy { $0.providers.first { $0.id == "claude" }?.models.isEmpty == false })
    }
}
