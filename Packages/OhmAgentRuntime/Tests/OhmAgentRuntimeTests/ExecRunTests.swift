import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// What holds an agent when nobody watches it. A slip here opens a folder, runs a command or loses a count unseen.
@Suite("Runs with nobody to ask")
final class ExecRunTests {
    // MARK: - Variables

    private let root: URL
    private let folder: URL
    private let skills: URL
    private let stranger: URL

    // MARK: - Initializers

    /// A folder that links to skills the person named, and to a folder nobody named.
    init() throws {
        let made = try MockAgentScript.tempDirectory(prefix: "ohm-exec-run")
        root = try #require(OhmWorkspaceService.existingDirectory(made.path))
        (folder, skills, stranger) = (
            root.appending(path: "work"), root.appending(path: "skills"), root.appending(path: "stranger")
        )
        for place in [folder, skills, stranger] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        }
        for (name, place) in [("skills", skills), ("loose", stranger)] {
            try FileManager.default.createSymbolicLink(at: folder.appending(path: name), withDestinationURL: place)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    // MARK: - Actions - Skill folders

    @Test("Only folders the person named are skills, and never the home folder or a secret")
    func skillFolders() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let linked = request(skills: [folder.appending(path: "skills")])
        #expect(linked.skillFolders.map(\.path) == [skills.path], "A link counts as the folder it leads to.")
        let refused = [home, home.deletingLastPathComponent(), URL(filePath: "/"), home.appending(path: "Library")]
        #expect(request(skills: refused + [home.appending(path: ".ssh")]).skillFolders.isEmpty)
        #expect(request().skillFolders.isEmpty, "A link in the folder names nothing by itself.")
        #expect(request(skills: [skills], isPrivate: true).skillFolders.isEmpty)
    }

    @Test("Claude reads the named skills in its tools and its sandbox, and nothing else a link leads to")
    func claudeSkillFolders() throws {
        func settings(_ request: HarnessRequest) throws -> (allow: [String], files: [String: [String]]?) {
            let arguments = ClaudeCodeHarness.buildArguments(
                executablePath: "claude", request: request, mcpConfigPath: nil)
            let index = try #require(arguments.firstIndex(of: "--settings"))
            let object = try #require(OhmJSON.parseObject(arguments[index + 1]))
            #expect(!arguments[index + 1].contains(stranger.path))
            return (
                (object["permissions"] as? [String: [String]])?["allow"] ?? [],
                (object["sandbox"] as? [String: Any])?["filesystem"] as? [String: [String]]
            )
        }
        let auto = try settings(request(skills: [skills]))
        #expect(auto.allow == ["Read(/\(folder.path)/**)", "Read(/\(skills.path)/**)"])
        #expect(auto.files?["allowRead"]?.contains(skills.path) == true)
        #expect(auto.files?["denyRead"]?.contains("~/") == true)
        #expect(auto.files?["allowWrite"]?.contains { skills.path == $0 || $0.hasPrefix(skills.path) } == false)
        #expect(try settings(request()).allow.isEmpty)

        // Read only reads them too, and Full Access has no sandbox to open.
        #expect(try settings(request(.look, skills: [skills])).allow.count == 2)
        #expect(try settings(request(.handsFree)).files == nil)
    }

    @Test("A worktree's history is found in its repository, and a made-up one opens nothing")
    func worktreeHistory() throws {
        let worktree = root.appending(path: "tree/sub")
        let link = root.appending(path: "tree/.git")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let repository = root.appending(path: "repo/.git")
        for name in ["objects", "worktrees/tree"] {
            try FileManager.default.createDirectory(
                at: repository.appending(path: name), withIntermediateDirectories: true)
        }
        try "gitdir: \(repository.path)/worktrees/tree\n".write(to: link, atomically: true, encoding: .utf8)
        #expect(OhmWorkspaceService.gitDirectory(of: worktree.path) == nil, "It has no HEAD, so it is no repository.")
        try "ref: refs/heads/main\n".write(to: repository.appending(path: "HEAD"), atomically: true, encoding: .utf8)
        #expect(OhmWorkspaceService.gitDirectory(of: worktree.path) == repository.path)
        try "gitdir: \(stranger.path)\n".write(to: link, atomically: true, encoding: .utf8)
        #expect(OhmWorkspaceService.gitDirectory(of: worktree.path) == nil)
    }

    // MARK: - Actions - Commands

    @Test("An ACP agent's sandboxed command runs unasked, and one that leaves the sandbox waits")
    func acpCommands() async throws {
        let sandbox = try #require(ACPGuard.byAgent["antigravity"]?.sandbox)
        func isAllowed(_ input: [String: Any], name: String = "run_command", in box: ACPGuard.Sandbox?) async -> Bool {
            let options = [["optionId": "yes", "kind": "allow_once"], ["optionId": "no", "kind": "reject_once"]]
            return await !ACPHarness.reply(
                toAgentRequest: "session/request_permission", id: 1,
                params: ["toolCall": ["name": name, "kind": "execute", "rawInput": input], "options": options],
                for: request(), sandbox: box
            ).deniedPermission
        }
        let plain: [String: Any] = ["CommandLine": "python3 -m unittest", "toolSummary": "Test"]
        #expect(await isAllowed(plain, in: sandbox))
        #expect(await isAllowed(plain.merging(["BypassSandbox": false]) { $1 }, in: sandbox))
        #expect(await !isAllowed(plain.merging(["BypassSandbox": true]) { $1 }, in: sandbox))
        #expect(await !isAllowed(plain.merging(["BypassSandbox": "false"]) { $1 }, in: sandbox))
        #expect(await !isAllowed(plain.merging(["Unheard": 1]) { $1 }, in: sandbox))
        #expect(await !isAllowed(plain, name: "other_tool", in: sandbox))
        #expect(await !isAllowed(plain, in: nil), "An agent without a sandbox asks about every command.")
    }

    @Test(
        "Claude's commands run unasked only while it says its sandbox holds all of them",
        arguments: [
            (isOn: true, excludes: false, leaves: false, runs: true), (true, false, true, false),
            (true, true, false, false), (false, false, false, false),
        ])
    func claudeCommands(_ c: (isOn: Bool, excludes: Bool, leaves: Bool, runs: Bool)) async throws {
        if c.excludes {
            let settings = folder.appending(path: ".claude")
            try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
            try #"{"sandbox":{"excludedCommands":["python3 *"]}}"#.write(
                to: settings.appending(path: "settings.json"), atomically: true, encoding: .utf8)
        }
        let leaving = c.leaves ? #", "dangerouslyDisableSandbox": True"# : ""
        let claude = try script(
            """
            for raw in sys.stdin:
                message = json.loads(raw)
                if message["type"] == "user":
                    say({"type": "system", "subtype": "init", "sandbox_enabled": \(c.isOn ? "True" : "False")})
                    say({"type": "control_request", "request_id": "q", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "python3 -m unittest; echo $?"\(leaving)}}})
                if message["type"] == "control_response":
                    say({"type": "result", "result": message["response"]["response"]["behavior"]})
            """)
        let harness = ClaudeCodeHarness(
            executablePath: claude, extraEnvironment: ["CLAUDE_CONFIG_DIR": root.appending(path: "none").path])
        let result = await exec(harness)
        #expect(result.text == (c.runs ? "allow" : "deny"))
        #expect(result.approvalsNeeded.count == (c.runs ? 0 : 1))
    }

    @Test("Codex has the person approve what leaves its sandbox when nobody is there, never a model of its own")
    func codexReviewer() {
        func reviewer(_ request: HarnessRequest) -> String? {
            CodexHarness.appServerThreadParams(request: request, baseInstructions: nil, resumeThreadID: nil)
                .params["approvalsReviewer"] as? String
        }
        let run = OhmExecRun { _ in }
        let unattended = HarnessRequest(
            prompt: "go", workingDirectory: folder,
            policyContext: run.policy(trustDialMode: .ask, isPrivateSpace: false), permissionMode: .fullAccess)
        #expect(CodexHarness.desiredApprovalPolicy(for: unattended) == "on-request")
        #expect(reviewer(unattended) == "user")
        #expect(reviewer(request()) == nil)
    }

    // MARK: - Actions - Approvals nobody gives

    @Test("A refused call is told as an event, and an agent that stopped at it goes on without it")
    func refusalGoesOn() async throws {
        let agent = try acpAgent(
            onPrompt: """
                if prompts == 1:
                    said("I'll push it.")
                    update({"sessionUpdate": "tool_call", "toolCallId": "c", "name": "run_command", "kind": "execute", "status": "pending"})
                    say({"id": 90, "method": "session/request_permission", "params": {"toolCall": {"name": "run_command", "kind": "execute", "rawInput": {"CommandLine": "git push", "BypassSandbox": True}}, "options": [{"optionId": "no", "kind": "reject_once"}]}})
                else:
                    said(message["params"]["prompt"][0]["text"])
                    end({"inputTokens": 5, "outputTokens": 1})
                """,
            onReply: #"end({"inputTokens": 10, "cachedReadTokens": 30, "outputTokens": 2})"#)
        let events = Mutex<[HarnessEvent]>([])
        let result = await exec(agent) { event in events.withLock { $0.append(event) } }
        #expect(result.outcome == .completed && result.text.contains("Nobody is here to approve this"))
        #expect(result.approvalsNeeded.map(\.actionSummary) == ["git push"])
        #expect(
            result.usage == HarnessUsage(inputTokens: 45, cacheReadTokens: 30, outputTokens: 3),
            "Both prompts of the turn count, and a cost nobody told stays unknown.")
        #expect(events.withLock { $0 }.contains { if case .approvalRequired = $0 { true } else { false } })
    }

    // MARK: - Actions - Usage

    @Test("A run that times out keeps what it had used by then")
    func timeoutKeepsUsage() async throws {
        let claude = try script(
            """
            for raw in sys.stdin:
                message = json.loads(raw)
                if message["type"] != "user": continue
                say({"type": "user", "uuid": message["uuid"]})
                def event(value): say({"type": "stream_event", "event": value})
                event({"type": "message_start", "message": {"id": "a", "usage": {"input_tokens": 4, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 20, "output_tokens": 1}}})
                event({"type": "message_delta", "usage": {"output_tokens": 50}})
                event({"type": "message_start", "message": {"id": "b", "usage": {"input_tokens": 6, "output_tokens": 1}}})
            """)
        let result = await exec(ClaudeCodeHarness(executablePath: claude), timeoutSeconds: 1.5)
        #expect(result.outcome == .timedOut)
        #expect(
            result.usage
                == HarnessUsage(inputTokens: 130, cacheReadTokens: 100, cacheWriteTokens: 20, outputTokens: 51))

        let line = try #require(OhmJSON.object(result) as? [String: Any])
        let usage = try #require(line["usage"] as? [String: Any])
        #expect(usage["costMicros"] is NSNull, "An unknown cost is written as one, not left out or made zero.")
        #expect(usage["cacheReadTokens"] as? Int == 100 && line["outcome"] as? String == "timedOut")
    }

    @Test("Codex counts the turn and not its thread, splits the cache, and names no cost")
    func codexUsage() async throws {
        let codex = try script(
            """
            def counts(read, cached, wrote): return {"inputTokens": read, "cachedInputTokens": cached, "cacheWriteInputTokens": 0, "outputTokens": wrote, "reasoningOutputTokens": 1}
            for raw in sys.stdin:
                message = json.loads(raw)
                method = message.get("method")
                if method == "initialize": say({"id": message["id"], "result": {}})
                if method == "thread/start": say({"id": message["id"], "result": {"thread": {"id": "t"}}})
                if method == "turn/start":
                    say({"id": message["id"], "result": {"turn": {"id": "u"}}})
                    say({"method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"total": counts(1100, 900, 12), "last": counts(100, 90, 2)}}})
                    say({"method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"total": counts(1300, 1080, 15), "last": counts(200, 180, 3)}}})
                    say({"method": "turn/completed", "params": {"turn": {"status": "completed"}}})
            """)
        let result = await exec(CodexHarness(executablePath: codex, mode: .appServer))
        #expect(result.usage?.inputTokens == 300 && result.usage?.cacheReadTokens == 270)
        #expect(result.usage?.cacheWriteTokens == 0 && result.usage?.outputTokens == 5)
        #expect(result.usage?.costMicros == nil)
    }

    @Test("An ACP agent's running count and its cost reach the run")
    func acpUsage() async throws {
        let agent = try acpAgent(
            onPrompt: """
                update({"sessionUpdate": "usage_update", "used": 9, "size": 99, "cost": {"amount": 0.25, "currency": "USD"}, "_meta": {"antigravity": {"turnUsage": {"inputTokens": 7, "cachedReadTokens": 3, "cachedWriteTokens": 0, "outputTokens": 2, "thoughtTokens": 1}}}})
                said("ok")
                end(None)
                """)
        let result = await exec(agent)
        #expect(
            result.usage
                == HarnessUsage(
                    inputTokens: 10, cacheReadTokens: 3, cacheWriteTokens: 0, outputTokens: 2, reasoningTokens: 1,
                    costMicros: 250_000))
    }

    // MARK: - Actions - Delegation

    @Test("An exec run's connection delegates through Ohm's own host, and no other connection can")
    func delegation() async throws {
        let (socket, nonce) = (
            URL(filePath: "/tmp/ohm-exec-\(UUID().uuidString.prefix(8))/mcp.sock"), String(repeating: "a", count: 64)
        )
        defer { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        let heard = Mutex<[MCPAgentRun?]>([])
        let server = OhmUnixMCPServer(
            socketURL: socket, sessionNonce: nonce,
            dispatcherFactory: { identity in
                heard.withLock { $0.append(identity.run) }
                return AgentToolDispatcher()
            })
        try await server.start()
        let run = MCPAgentRun(
            title: "Fix it", providerID: "codex", effortID: "low", request: request(skills: [skills]))
        func answer(_ tool: String, run: MCPAgentRun?) -> String {
            let client = OhmSocketClient(target: OhmLiveTarget(socketPath: socket.path, nonce: nonce, run: run))
            do { return try client.callTool(tool, arguments: ["task": "Look", "action": "list"]) } catch {
                return "\(error)"
            }
        }
        let unavailable = AgentDelegationError.unavailable.localizedDescription
        #expect(answer("delegate_task", run: run).contains(unavailable), "It reaches the host, which is none here.")
        #expect(answer("delegate_task", run: nil).contains("Tool not found"))
        for tool in ["thread", "watch", "schedule_task"] { #expect(answer(tool, run: run).contains("Tool not found")) }
        #expect(heard.withLock { $0.compactMap(\.self) } == [run], "The run arrives whole.")
        #expect(run.folder == folder.path && run.skillFolders == [skills.path] && run.trustDialMode == .ask)
        await server.stop()

        let (target, rest) = OhmCLIArgParser.extractLiveTarget(["mcp", "--run", run.argument])
        #expect(target.run == run && rest == ["mcp"])
    }

    // MARK: - Helpers

    private func request(
        _ mode: TrustDialMode = .ask, skills: [URL] = [], isPrivate: Bool = false
    ) -> HarnessRequest {
        HarnessRequest(
            prompt: "go", workingDirectory: folder, skillFolders: skills,
            policyContext: AgentPolicyContext(
                isPrivateSpace: isPrivate, trustDialMode: mode, approvalHandler: { _ in false }),
            permissionMode: .fullAccess)
    }

    private func exec(
        _ harness: any HarnessTransport, timeoutSeconds: TimeInterval? = 20,
        onEvent: @escaping @Sendable (HarnessEvent) -> Void = { _ in }
    ) async -> OhmExecRun.Result {
        let run = OhmExecRun(onEvent: onEvent)
        return await run.run(
            HarnessRequest(
                prompt: "go", workingDirectory: folder,
                policyContext: run.policy(trustDialMode: .ask, isPrivateSpace: false), permissionMode: .fullAccess),
            on: harness, timeoutSeconds: timeoutSeconds)
    }

    private func script(_ body: String) throws -> String {
        try MockAgentScript.writePython(
            "agent", in: root, body: "def say(value): print(json.dumps(value), flush=True)\n" + body
        ).path
    }

    private func acpAgent(onPrompt: String, onReply: String = "pass") throws -> ACPHarness {
        func indented(_ code: String) -> String {
            code.split(separator: "\n").map { "        \($0)" }.joined(separator: "\n")
        }
        let agent = try script(
            """
            prompts, prompt_id = 0, None
            def update(value): say({"method": "session/update", "params": {"sessionId": "s", "update": value}})
            def said(text): update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}})
            def end(usage): say({"id": prompt_id, "result": {"stopReason": "end_turn", **({"usage": usage} if usage else {})}})
            for raw in sys.stdin:
                message = json.loads(raw)
                method = message.get("method")
                if method == "initialize": say({"id": message["id"], "result": {}})
                elif method == "session/new": say({"id": message["id"], "result": {"sessionId": "s"}})
                elif method == "session/prompt":
                    prompts, prompt_id = prompts + 1, message["id"]
            \(indented(onPrompt))
                elif method: say({"id": message.get("id"), "result": {}})
                else:
            \(indented(onReply))
            """)
        return ACPHarness(executablePath: agent, arguments: ["acp"], guardSetup: ACPGuard.byAgent["antigravity"])
    }
}
