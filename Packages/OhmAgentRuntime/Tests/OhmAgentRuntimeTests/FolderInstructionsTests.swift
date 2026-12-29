import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// A chat's folder reaches its agent whichever agent it is and however it runs. A slip here has one ignore the person's
/// instructions without a sign.
@Suite("A folder and its instructions reach every agent")
final class FolderInstructionsTests {
    // MARK: - Types

    enum Agent: CaseIterable { case claude, claudeOnce, codexServer, codexExec, pi, acp }

    enum Mode: CaseIterable {
        case guarded, readOnly, look, ask, fullAccess, privateSpace

        /// How the agent runs, which telling it of the folder never changes.
        var runs: HarnessPermissionMode {
            switch self {
            case .guarded, .privateSpace: .guardMode
            case .readOnly, .look: .readFolder
            case .ask: .askInFolder
            case .fullAccess: .fullAccess
            }
        }
        var permission: HarnessPermissionMode {
            switch self {
            case .guarded: .guardMode
            case .readOnly: .readFolder
            case .ask: .askInFolder
            case .look, .fullAccess, .privateSpace: .fullAccess
            }
        }
    }

    // MARK: - Variables

    private let root = URL(
        filePath: "/private/tmp/ohm-rules-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    private var folder: URL { root.appending(path: "project", directoryHint: .isDirectory) }

    deinit { try? FileManager.default.removeItem(at: root) }

    // MARK: - Actions - Every Agent and Mode

    @Test(
        "Each agent starts with the folder and all it says, once, in each mode", arguments: Agent.allCases,
        Mode.allCases)
    func everyAgentAndMode(_ agent: Agent, _ mode: Mode) throws {
        try write("Say KUMQUAT. @docs/more.md", to: "project/CLAUDE.md")
        try write("Say ZEPPELIN.", to: "project/docs/more.md")
        try write("Say PERSIMMON.", to: "project/AGENTS.md")
        for socket in ["/tmp/ohm.sock", nil] {
            let request = request(mode, socket: socket)
            let heard = heard(by: agent, request)
            for word in ["This chat's folder is \(folder.path).", "KUMQUAT", "ZEPPELIN", "PERSIMMON"] {
                #expect(heard.components(separatedBy: word).count == 2, "\(word) for \(agent) in \(mode)")
            }
            #expect(request.effectivePermissionMode == mode.runs)
            #expect((request.spawnDirectory == folder) == (mode.runs != .guardMode))
        }
    }

    @Test(
        "Each agent's own reading of the folder is off, so none hears it twice or in part",
        arguments: [Mode.ask, .fullAccess, .readOnly])
    func ownReadingIsOff(_ mode: Mode) throws {
        try write("Say KUMQUAT.", to: "project/CLAUDE.md")
        try write("Say PERSIMMON.", to: "project/AGENTS.md")
        let request = request(mode, socket: nil)
        let settings = value(
            after: "--settings",
            in: ClaudeCodeHarness.buildArguments(executablePath: "claude", request: request, mcpConfigPath: nil))
        #expect(
            settings.flatMap(OhmJSON.parseObject)?["claudeMdExcludes"] as? [String]
                == ["CLAUDE.md", "AGENTS.md"].map { "\(folder.path)/\($0)" })
        for arguments in [
            CodexHarness.appServerArguments(executablePath: "codex", request: request),
            CodexHarness.buildArguments(executablePath: "codex", request: request),
        ] { #expect(arguments.contains("project_doc_max_bytes=0")) }
        // The person's own instructions for Pi go with them, and stay.
        try write("Say USERLEVEL.", to: "pi/AGENTS.md")
        let pi = PiHarness.buildArguments(
            executablePath: "pi", request: request, extensionPath: "/x.ts", resumeID: nil,
            environment: ["PI_CODING_AGENT_DIR": root.appending(path: "pi").path])
        #expect(pi.contains("--no-context-files") && pi.joined().contains("USERLEVEL"))
    }

    // MARK: - Actions - Reading

    @Test("Follows imports as Claude Code does, wherever they lead, and never into a secret")
    func imports() throws {
        try write(
            """
            ROOT <!-- @docs/comment.md HIDDEN -->
            @docs/one.md and @docs/dot.md. Then @docs/with\\ space.md, @docs/part.md#here and @~/shared.md
            @../outside.md @\(root.path)/absolute.md @missing.md @someone @.ssh/config
            Code: `@docs/span.md`
            ```
            @docs/fence.md

            @docs/fence.md
            ```
            """, to: "project/CLAUDE.md")
        for (name, text) in [
            ("one", "ONE @two.md"), ("two", "TWO @three.md"), ("three", "THREE @four.md @one.md"),
            ("four", "FOUR @five.md"), ("five", "FIVE"), ("dot", "DOT"), ("with space", "SPACE"), ("part", "PART"),
            ("comment", "COMMENT"), ("span", "SPAN"), ("fence", "FENCE"),
        ] { try write(text, to: "project/docs/\(name).md") }
        try write("SHARED", to: "home/shared.md")
        try write("OUTSIDE", to: "outside.md")
        try write("ABSOLUTE", to: "absolute.md")
        try write("SECRET", to: "project/.ssh/config")
        try write("LOCAL", to: "project/CLAUDE.local.md")
        try write("RULE", to: "project/.claude/rules/web/style.md")
        try write("ABOVE", to: "AGENTS.md")
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "AGENTS.md"), withDestinationURL: folder.appending(path: "CLAUDE.md"))

        let read = FolderInstructions(of: folder, home: root.appending(path: "home"))
        let words = Set((read.text ?? "").matches(of: /\b[A-Z]{3,}\b/).map { String($0.0) })
        // `~` is the person's own home, not the one this test gives.
        #expect(
            words.subtracting(["CLAUDE", "AGENTS"]) == [
                "ABOVE", "ROOT", "ONE", "TWO", "THREE", "FOUR", "DOT", "SPACE", "PART", "OUTSIDE", "ABSOLUTE", "LOCAL",
                "RULE",
            ])
        #expect(read.leftOut == [folder.appending(path: ".ssh/config").path])
        #expect(read.text?.components(separatedBy: "ROOT").count == 2)
        // A mark that stayed would have Claude Code attach the file, a secret one too, to a message with this in it.
        #expect(read.text?.contains("@.ssh") == false && read.text?.contains("@docs/one.md") == false)
        #expect(read.text?.contains("@someone") == true)
    }

    @Test("Says which file is too long instead of cutting it, and leaves it to the agent's own reading")
    func tooLong() throws {
        try write(String(repeating: "x", count: 300_000), to: "project/CLAUDE.md")
        try write("Say PERSIMMON.", to: "project/AGENTS.md")
        let request = request(.ask, socket: nil)
        #expect(request.folderInstructions?.ruleFiles == ["\(folder.path)/AGENTS.md"])
        #expect(request.folderBrief?.contains("too long: \(folder.path)/CLAUDE.md") == true)
    }

    @Test("Loads user-global rules before folder rules and deduplicates symlinks")
    func userGlobalRules() throws {
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let project = home.appending(path: "projects/app", directoryHint: .isDirectory)
        try write("GLOBAL_AGENTS", to: "home/.agents/AGENTS.md")
        try write("GLOBAL_CLAUDE", to: "home/.claude/CLAUDE.md")
        try write("GLOBAL_CODEX", to: "home/.codex/AGENTS.md")
        try FileManager.default.createDirectory(
            at: home.appending(path: ".gemini", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appending(path: ".gemini/GEMINI.md"),
            withDestinationURL: home.appending(path: ".agents/AGENTS.md"))
        try write("LOCAL_AGENTS", to: "home/projects/app/AGENTS.md")

        let read = FolderInstructions(of: project, home: home)
        let text = try #require(read.text)
        #expect(text.components(separatedBy: "GLOBAL_AGENTS").count == 2)
        #expect(text.contains("GLOBAL_CLAUDE"))
        #expect(text.contains("GLOBAL_CODEX"))
        #expect(!text.contains(".gemini/GEMINI.md"))
        let globalRange = try #require(text.range(of: "GLOBAL_AGENTS"))
        let claudeRange = try #require(text.range(of: "GLOBAL_CLAUDE"))
        let codexRange = try #require(text.range(of: "GLOBAL_CODEX"))
        let localRange = try #require(text.range(of: "LOCAL_AGENTS"))
        #expect(globalRange.lowerBound < claudeRange.lowerBound)
        #expect(claudeRange.lowerBound < codexRange.lowerBound)
        #expect(codexRange.lowerBound < localRange.lowerBound)
    }

    @Test("A session keeps the instructions it began with, and hears of each change once, as the lines that changed")
    func changes() throws {
        let plan = (1...40).map { "- step \($0)" }
        try write("Teach me. @PLAN.md", to: "project/AGENTS.md")
        try write(plan.joined(separator: "\n"), to: "project/PLAN.md")
        let first = request(.fullAccess, socket: nil)
        let told = try #require(first.folderInstructions)
        #expect(told.changes(since: told) == nil)

        try write((plan + ["- PERSIMMON"]).joined(separator: "\n"), to: "project/PLAN.md")
        let second = request(.fullAccess, socket: nil)
        let now = try #require(second.folderInstructions)
        let kept = second.keeping(told, known: told)
        #expect(kept.staticResolvedSystemInstructions == first.staticResolvedSystemInstructions)
        #expect(kept.dynamicContextPrompt?.contains("+ - PERSIMMON") == true)
        #expect(kept.dynamicContextPrompt?.contains("step 7") == false)
        #expect(second.keeping(told, known: now).dynamicContextPrompt == second.dynamicContextPrompt)

        try write("Teach me less.", to: "project/AGENTS.md")
        let last = try #require(request(.fullAccess, socket: nil).folderInstructions?.changes(since: now))
        #expect(last.contains("Teach me less.") && last.contains("PLAN.md no longer applies."))
    }

    // MARK: - Actions - Going On

    @Test(
        "An agent that goes on in a saved session hears what its folder says now, and once",
        arguments: [Agent.claude, .codexExec, .acp])
    func savedSession(_ agent: Agent) async throws {
        try write("Say KUMQUAT.", to: "project/CLAUDE.md")
        let heard = root.appending(path: "heard")
        let harness = try harness(for: agent, writingTo: heard)
        let id = UUID()
        /// How often the agent was told `word` in the messages since the last call.
        func times(_ word: String) throws -> Int {
            let text = try String(contentsOf: heard, encoding: .utf8)
            try Data().write(to: heard)
            return text.components(separatedBy: word).count - 1
        }
        func turn(resuming saved: String? = nil) async {
            for await _ in await harness.start(
                request: request(.readOnly, socket: nil, id: id, resuming: saved, persists: true))
            {}
        }
        // A session from before Ohm started, which may never have heard of the folder.
        await turn(resuming: id.uuidString)
        #expect(try times("KUMQUAT") == 1)
        await turn()
        #expect(try times("KUMQUAT") == 0)
        try write("Say TANGERINE.", to: "project/CLAUDE.md")
        await turn()
        #expect(try times("TANGERINE") == 1)
        await turn()
        #expect(try times("TANGERINE") == 0)
        await harness.stop()
    }

    // MARK: - Mutators

    private func write(_ text: String, to path: String) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    @Test("Only Full Access hears that it is the person's yes, and never in a private Space")
    func fullAccessYes() {
        func hears(_ dial: TrustDialMode, _ mode: HarnessPermissionMode, isPrivate: Bool = false) -> Bool {
            HarnessRequest(
                prompt: "hey", workingDirectory: folder,
                policyContext: AgentPolicyContext(isPrivateSpace: isPrivate, trustDialMode: dial),
                permissionMode: mode, mcpSocketPath: "/s"
            ).resolvedSystemInstructions?.contains(AskPack.current[.fullAccessYes]) == true
        }
        #expect(hears(.handsFree, .fullAccess))
        #expect(!hears(.ask, .fullAccess))
        #expect(!hears(.ask, .askInFolder))
        #expect(!hears(.look, .readFolder))
        #expect(!hears(.handsFree, .fullAccess, isPrivate: true))
    }

    @Test("A chat without a chosen project folder skips home rules, model catalog, and recent context")
    func noFolderSkipsHomeRulesAndContextDumps() throws {
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        try write("GLOBAL_HOME_RULE", to: "home/.agents/AGENTS.md")
        try write("GLOBAL_HOME_CLAUDE", to: "home/.claude/CLAUDE.md")
        #expect(FolderInstructions(of: home, home: home).isEmpty)
        #expect(FolderInstructions(of: home, home: home).text == nil)
        #expect(FolderInstructions.isHomeDirectory(home, home: home))

        let noFolderHome = HarnessRequest(
            prompt: "what is the weather?",
            workingDirectory: FileManager.default.homeDirectoryForCurrentUser,
            includeFolderInstructions: false,
            policyContext: AgentPolicyContext(isPrivateSpace: false, trustDialMode: .handsFree),
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/ohm.sock")
        #expect(noFolderHome.folderInstructions == nil)
        #expect(noFolderHome.folderBrief == nil)
        let instructions = try #require(noFolderHome.resolvedSystemInstructions)
        #expect(!instructions.contains("This chat's folder is"))
        #expect(!instructions.contains(".agents/AGENTS.md"))

        let implicitHome = HarnessRequest(
            prompt: "what is the weather?",
            workingDirectory: FileManager.default.homeDirectoryForCurrentUser,
            policyContext: AgentPolicyContext(isPrivateSpace: false, trustDialMode: .handsFree),
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/ohm.sock")
        #expect(implicitHome.folderInstructions == nil)
        #expect(implicitHome.folderBrief == nil)

        let turnContext = OhmContextLayer.turnContext(
            pageTitle: nil, pageAddress: nil, memory: .empty, isPrivateSpace: false, hostName: "Test Mac")
        #expect(turnContext?.contains("Models for `delegate_task`") == false)
        #expect(turnContext?.contains("<ohm-recent-context>") == false)
    }

    private func request(
        _ mode: Mode, socket: String?, id: UUID = UUID(), resuming saved: String? = nil, persists: Bool = false
    ) -> HarnessRequest {
        HarnessRequest(
            sessionID: id, prompt: "hey", workingDirectory: folder,
            policyContext: AgentPolicyContext(
                isPrivateSpace: mode == .privateSpace, trustDialMode: mode == .look ? .look : .ask,
                approvalHandler: { _ in false }),
            permissionMode: mode.permission, mcpSocketPath: socket, resumeSessionID: saved, persistSession: persists)
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    /// All that `agent` is told as it starts.
    private func heard(by agent: Agent, _ request: HarnessRequest) -> String {
        func instructions(_ arguments: [String]) -> String {
            ["--system-prompt", "--append-system-prompt"].compactMap { value(after: $0, in: arguments) }.joined()
        }
        switch agent {
        case .claude, .claudeOnce:
            return instructions(
                ClaudeCodeHarness.buildArguments(
                    executablePath: "claude", request: request,
                    mcpConfigPath: request.mcpSocketPath.map { _ in "/m.json" },
                    inputFormatStreamJSON: agent == .claude))
        case .codexServer:
            let key = CodexHarness.WarmKey(request: request)
            let (_, params) = CodexHarness.appServerThreadParams(
                request: request, baseInstructions: key.baseInstructions, resumeThreadID: nil)
            return params["baseInstructions"] as? String ?? ""
        case .codexExec: return CodexHarness.combinedPrompt(for: request)
        case .pi:
            return instructions(
                PiHarness.buildArguments(
                    executablePath: "pi", request: request, extensionPath: "/x.ts", resumeID: nil,
                    environment: ["PI_CODING_AGENT_DIR": "/nowhere"]))
        case .acp: return ACPHarness.combinedPrompt(for: request)
        }
    }

    /// `agent` played by a script that goes on in any session and writes down each message it gets to `file`.
    private func harness(for agent: Agent, writingTo file: URL) throws -> any HarnessTransport {
        let script = try MockAgentScript.writePython(
            "agent", in: root,
            body: """
                def say(value): print(json.dumps(value), flush=True)
                def note(text): open("\(file.path)", "a").write(text + "\\n")
                if sys.argv[1:2] == ["exec"]:
                    note(sys.argv[-1])
                    say({"type": "thread.started", "thread_id": "t"})
                    say({"type": "item.completed", "item": {"type": "agent_message", "id": "m", "text": "ok"}})
                    say({"type": "turn.completed"})
                    sys.exit()
                for raw in sys.stdin:
                    message = json.loads(raw)
                    if message.get("type") == "user":
                        note(json.dumps(message["message"]["content"]))
                        say({"type": "result", "result": "ok"})
                    method = message.get("method")
                    if method == "initialize": say({"id": message["id"], "result": {"agentCapabilities": {"loadSession": True}}})
                    if method == "session/load": say({"id": message["id"], "result": {}})
                    if method == "session/prompt":
                        note(json.dumps(message["params"]["prompt"]))
                        say({"id": message["id"], "result": {"stopReason": "end_turn", "text": "ok"}})
                """)
        return switch agent {
        case .acp: ACPHarness(executablePath: script.path, arguments: [], displayName: "Agent", guardSetup: ACPGuard())
        case .codexExec: CodexHarness(executablePath: script.path, mode: .execJSON)
        default: ClaudeCodeHarness(executablePath: script.path)
        }
    }
}
