import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// A run that gave one task, as Ohm tells of it at the end.
private struct FinishedRun: AgentOrchestrationHost {
    let run: UUID

    func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus {
        guard taskID == run else { throw AgentDelegationError.taskNotFound(taskID) }
        var (status, task) = (Self.status, Self.status)
        task.usage = [.inputTokens: 90, .costMicros: 250_000]
        status.tasks = [task]
        return status
    }
    private static var status: AgentDelegatedTaskStatus {
        .init(taskId: "", childThreadId: "", provider: nil, model: nil, workState: "result_available", status: "done")
    }

    func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities { throw CancellationError() }
    func delegateTask(_: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskStatus {
        throw CancellationError()
    }
    func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult { throw CancellationError() }
    func threadList(_: AgentThreadListRequest) async throws -> AgentThreadListResult { throw CancellationError() }
    func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult { throw CancellationError() }
    func threadLaunch(_: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult { throw CancellationError() }
    func threadSend(_: AgentThreadSendRequest) async throws -> AgentThreadSendResult { throw CancellationError() }
}

/// An agent whose words end as soon as it is told to stop, and which is gone only a while later.
private final class SlowToStop: HarnessTransport {
    let kind = HarnessKind.acp
    let isGone = Mutex(false)
    private let (events, output) = AsyncStream<HarnessEvent>.makeStream()

    func start(request _: HarnessRequest) async -> AsyncStream<HarnessEvent> { events }
    func stop() async {
        output.finish()
        try? await Task.sleep(for: .milliseconds(100))
        isGone.withLock { $0 = true }
    }
}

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

        // Read only reads them too. Full Access has no sandbox to open, and the person's own chats have none at all.
        #expect(try settings(request(.look, skills: [skills])).allow.count == 2)
        #expect(try settings(request(.handsFree)).files == nil)
        #expect(try settings(request(isRun: false)).files == nil)
    }

    @Test("A folder approved for a run is worked in for that turn only, and never saved")
    func runFolders() async throws {
        let suite = "ohm-exec-run-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let saved = UserDefaultsWorkspaceApprovalStore(suiteName: suite)
        saved.approve(stranger.path)
        let service = OhmWorkspaceService(approvalStore: saved)
        #expect(await service.setPreboundWorkspace(folder.path) == nil)
        #expect(await service.setPreboundWorkspace(folder.path, runFolders: [folder.path])?.path == folder.path)
        #expect(saved.approvedPaths() == [stranger.path])
        #expect(await service.setPreboundWorkspace(folder.path) == nil)
        #expect(await service.setPreboundWorkspace(stranger.path)?.path == stranger.path)
    }

    @Test(
        "A relative Git directory exposes history for reads without making it a workspace candidate",
        arguments: ["metadata", "worktrees/meta", "p👨‍💻"])
    func separateGitDirectory(metadata: String) async throws {
        let git = Git(folder.path)
        try FileManager.default.createDirectory(
            at: root.appending(path: metadata).deletingLastPathComponent(), withIntermediateDirectories: true)
        try await git("init", "-q", "--separate-git-dir=../\(metadata)")
        try await git("remote", "add", "origin", "https://github.com/Team/Repo.git")
        let pointer = folder.appending(path: ".git")
        try Data("gitdir: ../\(metadata)\n".utf8).write(to: pointer)
        let common = try await git("rev-parse", "--path-format=absolute", "--git-common-dir")
        #expect(OhmWorkspaceService.gitDirectory(of: folder.path) == common)
        #expect(WorkspaceFolderFacts.repository(of: folder) != nil)
        #expect(await !OhmWorkspaceService().gitInfo(at: folder.path).hasGit)
        #expect(try String(contentsOf: pointer, encoding: .utf8) == "gitdir: ../\(metadata)\n")
    }

    @Test(
        "A worktree of a project or submodule reads its own branch and shares only its repository's history and origin",
        arguments: ["repo/.git", "repo/.git/modules/lib"])
    func relativeWorktree(metadata: String) async throws {
        let git = Git(folder.path)
        let repository = root.appending(path: metadata)
        try FileManager.default.createDirectory(
            at: repository.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await git("init", "-q", "-b", "main", "--separate-git-dir=\(repository.path)")
        try await git("remote", "add", "origin", "https://github.com/Team/Repo.git")
        try await git("commit", "-qm", "root", "--allow-empty")
        let tree = root.appending(path: "tree")
        try await git("worktree", "add", "-q", "-b", "feature", tree.path)
        let sub = tree.appending(path: "sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        #expect(OhmWorkspaceService.gitDirectory(of: sub.path) == repository.path)
        try Data("gitdir: ../\(metadata)/worktrees/tree\n".utf8).write(to: tree.appending(path: ".git"))
        let shared = repository.appending(path: "worktrees/tree/commondir")
        try Data("../..\n".utf8).write(to: shared)
        let common = try await Git(tree.path)("rev-parse", "--path-format=absolute", "--git-common-dir")
        #expect(OhmWorkspaceService.gitDirectory(of: tree.path) == common)
        let service = OhmWorkspaceService()
        let info = await service.gitInfo(at: tree.path)
        #expect(info.hasGit && info.branch == "feature")
        #expect(info.remote == "https://github.com/Team/Repo.git")
        #expect(WorkspaceFolderFacts.repository(of: tree) == WorkspaceFolderFacts.repository(of: folder))

        try await Git(stranger.path)("init", "-q")
        try await Git(stranger.path)("remote", "add", "origin", "https://github.com/Other/Repo.git")
        for invalid in ["", "missing", "HEAD", "../../../../stranger/.git", "\(stranger.path)/.git"] {
            try Data(invalid.utf8).write(to: shared)
            #expect(OhmWorkspaceService.gitDirectory(of: tree.path) == nil)
            #expect(await !service.gitInfo(at: tree.path).hasGit)
            #expect(WorkspaceFolderFacts.repository(of: tree) == nil)
        }
        try FileManager.default.removeItem(at: shared)
        #expect(OhmWorkspaceService.gitDirectory(of: tree.path) == nil)
        try Data("../..\n".utf8).write(to: shared)
        try FileManager.default.removeItem(at: repository.appending(path: "HEAD"))
        #expect(OhmWorkspaceService.gitDirectory(of: tree.path) == nil)
    }

    @Test("Malformed or missing Git targets cannot grant access to a nearby repository")
    func invalidGitPointers() async throws {
        try await Git(stranger.path)("init", "-q")
        let pointer = folder.appending(path: ".git")
        for invalid in [
            "../stranger/.git", "gitdir: ", "gitdir: ../missing", "gitdir: ../stranger/.git/HEAD",
            "gitdir: ../stranger/.git\0ignored", "gitdir: ../stranger/.git/worktrees/missing",
            "ignored\ngitdir: ../stranger/.git", "gitdir: \n../stranger/.git", "gitdir: loose/.git",
            "gitdir: \(stranger.path)", "gitdir: \(stranger.path)/.git/worktrees/missing",
        ] {
            try Data(invalid.utf8).write(to: pointer)
            #expect(OhmWorkspaceService.gitDirectory(of: folder.path) == nil)
        }
    }

    // MARK: - Actions - Commands

    @Test("An ACP agent's sandboxed command runs unasked, and one that leaves the sandbox waits")
    func acpCommands() async throws {
        let sandbox = try #require(ACPGuard.byAgent["antigravity"]?.sandbox)
        func isAllowed(
            _ input: [String: Any], name: String = "run_command", once: String = "allow_once",
            in box: ACPGuard.Sandbox?
        ) async -> Bool {
            let options = [["optionId": "yes", "kind": once], ["optionId": "no", "kind": "reject_once"]]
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
        #expect(await !isAllowed(plain, once: "allow_always", in: sandbox), "One command never opens the door to all.")
    }

    @Test("An ACP agent has its sandbox on in an exec run, and asks as ever in the person's own chats")
    func acpSandboxIsForRuns() async throws {
        let agent = try acpAgent(onPrompt: #"said(" ".join(sys.argv[1:])); end(None)"#)
        #expect(await exec(agent).text == "acp --sandbox")
        var last: HarnessEvent?
        for await event in await agent.start(request: request(isRun: false)) { last = event }
        #expect(last == .completed(finalText: "acp"))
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
            result.usage == [.inputTokens: 45, .outputTokens: 3],
            "Both prompts of the turn count, and what one of them doesn't tell is unknown of the turn.")
        #expect(events.withLock { $0 }.contains { if case .approvalRequired = $0 { true } else { false } })
    }

    @Test("An agent refused again and again that still ends its turn hasn't failed")
    func refusalsEndCleanly() async throws {
        let agent = try acpAgent(
            onPrompt:
                #"say({"id": 90, "method": "session/request_permission", "params": {"toolCall": {"name": "run_command", "kind": "execute", "rawInput": {"CommandLine": "git push", "BypassSandbox": True}}, "options": [{"optionId": "no", "kind": "reject_once"}]}})"#,
            onReply: "end(None)")
        let result = await exec(agent)
        #expect(result.outcome == .completed && result.approvalsNeeded.count == 3)
    }

    @Test("A run cut short is over only once its agent is gone")
    func slowStop() async {
        let agent = SlowToStop()
        let result = await exec(agent, timeoutSeconds: 0.01)
        #expect(result.outcome == .timedOut && agent.isGone.withLock { $0 })
    }

    @Test(
        "A total says nothing of a count that one part of it doesn't tell",
        arguments: [
            ([:], [:]), ([.inputTokens: 90], [.inputTokens: 190]),
            (
                [.inputTokens: 90, .cacheReadTokens: 0, .outputTokens: 2],
                [.inputTokens: 190, .cacheReadTokens: 60, .outputTokens: 22]
            ),
        ] as [(HarnessUsage, HarnessUsage)])
    func unknownCounts(child: HarnessUsage, total: HarnessUsage) {
        #expect(.total([[.inputTokens: 100, .cacheReadTokens: 60, .outputTokens: 20], child]) == total)
    }

    @Test("What a run's agent waits for goes with the agent, while another app's requests are still answered")
    func hangingUp() async throws {
        let (socket, nonce) = (
            URL(filePath: "/tmp/ohm-exec-\(UUID().uuidString.prefix(8))/mcp.sock"), String(repeating: "a", count: 64)
        )
        defer { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        let asked = AsyncStream<Bool>.makeStream()
        let server = OhmUnixMCPServer(
            socketURL: socket, sessionNonce: nonce,
            dispatcherFactory: { _ in
                let dispatcher = AgentToolDispatcher()
                await dispatcher.setREPLEvaluator { _, _, _ in
                    asked.continuation.yield(false)
                    try? await Task.sleep(for: .seconds(1))
                    asked.continuation.yield(Task.isCancelled)
                    return "1"
                }
                return dispatcher
            })
        try await server.start()
        for run in [MCPAgentRun(title: "", providerID: "codex", effortID: nil, request: request()), nil] {
            let input = Pipe()
            let output = Pipe()
            var options = OhmMCPStdioBridge.Options(socketPath: socket.path, socketIsExplicit: true, nonce: nonce)
            options.run = run
            let bridge = Task.detached { [options] in
                OhmMCPStdioBridge.run(
                    options: options, inputFD: input.fileHandleForReading.fileDescriptor,
                    outputFD: output.fileHandleForWriting.fileDescriptor)
            }
            let call: [String: Any] = [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "browser_repl", "arguments": ["code": "1"]],
            ]
            input.fileHandleForWriting.write(Data((OhmJSON.string(call) + "\n").utf8))
            var told = asked.stream.makeAsyncIterator()
            #expect(await told.next() == false)
            try input.fileHandleForWriting.close()
            #expect(await told.next() == (run != nil))
            _ = await bridge.value
        }
        await server.stop()
    }

    // MARK: - Actions - Usage

    @Test("A run cut short before its agent counted anything says that it doesn't know")
    func interruptedRun() async throws {
        let claude = try script("for raw in sys.stdin: pass")
        let run = OhmExecRun { _ in }
        run.interrupt()
        let interrupted = await run.run(request(), on: ClaudeCodeHarness(executablePath: claude))
        let timedOut = await exec(ClaudeCodeHarness(executablePath: claude), timeoutSeconds: 0.3)
        for (result, outcome) in [(interrupted, "interrupted"), (timedOut, "timedOut")] {
            let line = result.json
            #expect(line["event"] as? String == "result" && line["outcome"] as? String == outcome)
            for key in ["usage", "totalUsage"] {
                let usage = try #require(line[key] as? [String: Any])
                #expect(usage.count == 6 && usage.values.allSatisfy { $0 is NSNull })
            }
        }
    }

    @Test("A result that tells only the cost keeps the tokens counted before it")
    func costOnlyResult() async throws {
        let claude = try script(
            """
            for raw in sys.stdin:
                message = json.loads(raw)
                if message["type"] != "user": continue
                say({"type": "user", "uuid": message["uuid"]})
                say({"type": "stream_event", "event": {"type": "message_start", "message": {"id": "a", "usage": {"input_tokens": 4, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 20, "output_tokens": 9}}}})
                say({"type": "result", "result": "ok", "total_cost_usd": 0.5})
            """)
        #expect(
            await exec(ClaudeCodeHarness(executablePath: claude)).usage
                == [
                    .inputTokens: 124, .cacheReadTokens: 100, .cacheWriteTokens: 20, .outputTokens: 9,
                    .costMicros: 500_000,
                ])
    }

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
                event({"type": "message_start", "message": {"id": "b", "usage": {"input_tokens": 6, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0, "output_tokens": 1}}})
            """)
        let result = await exec(ClaudeCodeHarness(executablePath: claude), timeoutSeconds: 1.5)
        #expect(result.outcome == .timedOut)
        #expect(
            result.usage
                == [.inputTokens: 130, .cacheReadTokens: 100, .cacheWriteTokens: 20, .outputTokens: 51])

        let line = result.json
        let usage = try #require(line["usage"] as? [String: Any])
        #expect(usage["costMicros"] is NSNull, "An unknown cost is written as one, not left out or made zero.")
        #expect(usage["cacheReadTokens"] as? Int == 100 && line["outcome"] as? String == "timedOut")
    }

    @Test("Codex counts the turn and not its thread, splits the cache, and names no cost")
    func codexUsage() async throws {
        let codex = try script(
            """
            turns = 0
            def counts(read, cached, wrote): return {"inputTokens": read, "cachedInputTokens": cached, "cacheWriteInputTokens": 0, "outputTokens": wrote, "reasoningOutputTokens": 1}
            for raw in sys.stdin:
                message = json.loads(raw)
                method = message.get("method")
                if method == "initialize": say({"id": message["id"], "result": {}})
                if method == "thread/start": say({"id": message["id"], "result": {"thread": {"id": "t"}}})
                if method == "turn/start":
                    turns += 1
                    def used(turn, total, last): say({"method": "thread/tokenUsage/updated", "params": {"threadId": "t", "turnId": turn, "tokenUsage": {"total": total, "last": last}}})
                    say({"id": message["id"], "result": {"turn": {"id": "u%d" % turns}}})
                    if turns == 1:
                        used("u1", counts(1000, 810, 10), counts(1000, 810, 10))
                    else:
                        # The last count of the first turn comes late.
                        used("u1", counts(1000, 810, 10), counts(1000, 810, 10))
                        used("u2", counts(1100, 900, 12), counts(100, 90, 2))
                        used("u2", counts(1300, 1080, 15), counts(200, 180, 3))
                    say({"method": "turn/completed", "params": {"turn": {"id": "u%d" % turns, "status": "completed"}}})
            """)
        let harness = CodexHarness(executablePath: codex, mode: .appServer)
        let chat = UUID()
        var used: [HarnessUsage] = []
        for _ in 1...2 {
            var turn = [:] as HarnessUsage
            let request = HarnessRequest(sessionID: chat, prompt: "go", persistSession: true)
            for await event in await harness.start(request: request) {
                if case .usage(let usage) = event { turn = usage }
            }
            used.append(turn)
        }
        #expect(await harness.warmSessionReuseCount == 1)
        #expect(used.map(\.[.inputTokens]) == [1000, 300] && used.map(\.[.cacheReadTokens]) == [810, 270])
        #expect(used.map(\.[.outputTokens]) == [10, 5] && used.map(\.[.cacheWriteTokens]) == [0, 0])
        #expect(used.allSatisfy { $0[.costMicros] == nil })
        await harness.stop()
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
                == [
                    .inputTokens: 10, .cacheReadTokens: 3, .cacheWriteTokens: 0, .outputTokens: 2, .reasoningTokens: 1,
                    .costMicros: 250_000,
                ])
    }

    @Test(
        "An answer that tells nothing of its usage leaves the turn's unknown, not that of the answers before it",
        arguments: [HarnessKind.acp, .pi])
    func untoldAnswer(kind: HarnessKind) async throws {
        let harness: any HarnessTransport =
            kind == .acp
            ? try acpAgent(
                onPrompt: """
                    if prompts == 1:
                        update({"sessionUpdate": "usage_update", "used": 9, "size": 99, "cost": {"amount": 0.2, "currency": "USD"}})
                        say({"id": 90, "method": "session/request_permission", "params": {"toolCall": {"name": "run_command", "kind": "execute", "rawInput": {"CommandLine": "git push", "BypassSandbox": True}}, "options": [{"optionId": "no", "kind": "reject_once"}]}})
                    else:
                        said("Done")
                        end(None)
                    """,
                onReply: #"end({"inputTokens": 4})"#)
            : PiHarness(
                executablePath: try script(
                    """
                    def answer(text, **told):
                        say({"type": "message_start", "message": {"role": "assistant"}})
                        say({"type": "message_end", "message": {"role": "assistant", "content": [{"type": "text", "text": text}], "stopReason": "stop", **told}})
                    for raw in sys.stdin:
                        command = json.loads(raw)
                        kind = command["type"]
                        data = {"model": None, "sessionId": "s", "messageCount": 0} if kind == "get_state" else {}
                        say({"type": "response", "id": command.get("id"), "command": kind, "success": True, "data": data})
                        if kind != "prompt": continue
                        answer("Looking", usage={"input": 4, "cost": {"total": 0.2}})
                        answer("Done")
                        say({"type": "agent_settled"})
                    """))
        let told = Mutex<[HarnessUsage]>([])
        let result = await exec(harness) { event in
            if case .usage(let usage) = event { told.withLock { $0.append(usage) } }
        }
        #expect(result.outcome == .completed && result.text == "Done", "\(result.message ?? "")")
        #expect(told.withLock { $0 }.contains([.inputTokens: 4, .costMicros: 200_000]))
        #expect(result.usage == [:])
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

    @Test(
        "A task given through tool_call counts, and without Ohm's answer the total is unknown, not the agent's own",
        arguments: ["delegate_task", "tool_call"])
    func subagentUsage(tool: String) async throws {
        let claude = try script(
            """
            for raw in sys.stdin:
                message = json.loads(raw)
                if message["type"] != "user": continue
                say({"type": "user", "uuid": message["uuid"]})
                say({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "c", "name": "mcp__ohm__\(tool)", "input": {"name": "delegate_task", "arguments": {"task": "Look"}}}]}})
                say({"type": "result", "result": "ok", "total_cost_usd": 0.5, "usage": {"input_tokens": 10, "output_tokens": 1}})
            """)
        let (socket, nonce) = (
            URL(filePath: "/tmp/ohm-exec-\(UUID().uuidString.prefix(8))/mcp.sock"), String(repeating: "a", count: 64)
        )
        defer { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        let run = MCPAgentRun(title: "Run", providerID: "claude", effortID: nil, request: request())
        let server = OhmUnixMCPServer(
            socketURL: socket, sessionNonce: nonce,
            dispatcherFactory: { _ in
                let dispatcher = AgentToolDispatcher()
                await dispatcher.setOrchestrationHost(FinishedRun(run: run.id))
                return dispatcher
            })
        try await server.start()
        let target = OhmLiveTarget(socketPath: socket.path, nonce: nonce)
        let result = await exec(ClaudeCodeHarness(executablePath: claude))

        var told = result
        told.addSubagents(of: run, target: target)
        #expect(told.subagents?.map(\.usage[.inputTokens]) == [90])
        #expect(told.totalUsage == [.inputTokens: 100, .costMicros: 750_000], "The task told no output.")

        await server.stop()
        var untold = result
        untold.addSubagents(of: run, target: target)
        let line = untold.json
        #expect(line["subagents"] is NSNull && line["totalUsage"] is NSNull)
        #expect((line["usage"] as? [String: Any])?["inputTokens"] as? Int == 10)
    }

    @Test("Hidden folders report eligibility upfront and keep failed dispatches in solo results")
    func hiddenFolderEligibilityAndFailedSubagentResult() async throws {
        let fakeHome = root.appending(path: "home", directoryHint: .isDirectory)
        let hidden = fakeHome.appending(path: ".t3/scratch/fixture", directoryHint: .isDirectory)
        let visible = fakeHome.appending(path: "projects/fixture", directoryHint: .isDirectory)
        for dir in [hidden, visible] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Single source of truth: .t3 stays ineligible while non-hidden project folders stay eligible.
        #expect(OhmWorkspaceService.validatedWorkspaceDirectory(hidden.path, homeDirectory: fakeHome) == nil)
        #expect(OhmWorkspaceService.validatedWorkspaceDirectory(visible.path, homeDirectory: fakeHome) != nil)
        let reason = try #require(
            OhmWorkspaceService.workspaceIneligibilityReason(for: hidden.path, homeDirectory: fakeHome))
        #expect(reason.contains(".t3"))
        #expect(reason.contains("non-hidden"))
        #expect(OhmWorkspaceService.workspaceIneligibilityReason(for: visible.path, homeDirectory: fakeHome) == nil)

        // Exec prompt surfaces the actionable reason upfront before any delegation call, and stays quiet for eligible
        // or private runs.
        let hiddenPrompt = OhmContextLayer.execPrompt(
            isPrivateSpace: false, trustDialMode: .ask, workingDirectory: hidden, homeDirectory: fakeHome)
        #expect(hiddenPrompt.contains(reason))
        let visiblePrompt = OhmContextLayer.execPrompt(
            isPrivateSpace: false, trustDialMode: .ask, workingDirectory: visible, homeDirectory: fakeHome)
        #expect(!visiblePrompt.contains("Subagent Delegation"))
        let privatePrompt = OhmContextLayer.execPrompt(
            isPrivateSpace: true, trustDialMode: .ask, workingDirectory: hidden, homeDirectory: fakeHome)
        #expect(!privatePrompt.contains(reason))

        // Solo fallback after failed subagent starts preserves failed entries in result.subagents while keeping
        // outcome == .completed and preserving parent token totals.
        struct FailedDispatchRun: AgentOrchestrationHost {
            let run: UUID
            let reason: String

            func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus {
                guard taskID == run else { throw AgentDelegationError.taskNotFound(taskID) }
                var failed = AgentDelegatedTaskStatus(
                    taskId: "", childThreadId: "", title: "Arena A", provider: "claude", model: "opus",
                    workState: "result_available", status: "failed", summary: reason)
                failed.usage = .zero
                var status = AgentDelegatedTaskStatus(
                    taskId: run.uuidString, childThreadId: run.uuidString, provider: "codex", model: "gpt-6.3-astra",
                    workState: "result_available", status: "done")
                status.usage = .zero
                status.tasks = [failed]
                return status
            }
            func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
                throw CancellationError()
            }
            func delegateTask(_: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskStatus {
                throw CancellationError()
            }
            func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult { throw CancellationError() }
            func threadList(_: AgentThreadListRequest) async throws -> AgentThreadListResult {
                throw CancellationError()
            }
            func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult {
                throw CancellationError()
            }
            func threadLaunch(_: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult {
                throw CancellationError()
            }
            func threadSend(_: AgentThreadSendRequest) async throws -> AgentThreadSendResult {
                throw CancellationError()
            }
        }

        let claude = try script(
            """
            for raw in sys.stdin:
                message = json.loads(raw)
                if message["type"] != "user": continue
                say({"type": "user", "uuid": message["uuid"]})
                say({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "c", "name": "mcp__ohm__delegate_task", "input": {"task": "Look"}}]}})
                say({"type": "result", "result": "Finished solo after delegation failed.", "usage": {"input_tokens": 80, "output_tokens": 12}})
            """)
        let (socket, nonce) = (
            URL(filePath: "/tmp/ohm-exec-\(UUID().uuidString.prefix(8))/mcp.sock"), String(repeating: "b", count: 64)
        )
        defer { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        let run = MCPAgentRun(title: "Solo fallback", providerID: "claude", effortID: nil, request: request())
        let server = OhmUnixMCPServer(
            socketURL: socket, sessionNonce: nonce,
            dispatcherFactory: { _ in
                let dispatcher = AgentToolDispatcher()
                await dispatcher.setOrchestrationHost(FailedDispatchRun(run: run.id, reason: reason))
                return dispatcher
            })
        try await server.start()
        defer { Task { await server.stop() } }

        var result = await exec(ClaudeCodeHarness(executablePath: claude))
        result.addSubagents(of: run, target: OhmLiveTarget(socketPath: socket.path, nonce: nonce))
        #expect(result.outcome == .completed)
        #expect(result.text == "Finished solo after delegation failed.")
        #expect(result.subagents?.count == 1)
        #expect(result.subagents?.first?.status == "failed")
        #expect(result.subagents?.first?.summary == reason)
        #expect(result.subagents?.first?.provider == "claude")
        #expect(result.subagents?.first?.model == "opus")
        #expect(result.totalUsage?[.inputTokens] == 80)
        #expect(result.totalUsage?[.outputTokens] == 12)
        #expect(result.totalUsage?[.costMicros] == nil)
    }

    // MARK: - Helpers

    private func request(
        _ mode: TrustDialMode = .ask, skills: [URL] = [], isPrivate: Bool = false, isRun: Bool = true
    ) -> HarnessRequest {
        var request = HarnessRequest(
            prompt: "go", workingDirectory: folder, skillFolders: skills,
            policyContext: AgentPolicyContext(
                isPrivateSpace: isPrivate, trustDialMode: mode, approvalHandler: { _ in false }),
            permissionMode: .fullAccess)
        request.sandboxesCommands = isRun
        return request
    }

    private func exec(
        _ harness: any HarnessTransport, timeoutSeconds: TimeInterval? = 20,
        onEvent: @escaping @Sendable (HarnessEvent) -> Void = { _ in }
    ) async -> OhmExecRun.Result {
        let run = OhmExecRun(onEvent: onEvent)
        var request = HarnessRequest(
            prompt: "go", workingDirectory: folder,
            policyContext: run.policy(trustDialMode: .ask, isPrivateSpace: false), permissionMode: .fullAccess)
        request.sandboxesCommands = true
        return await run.run(request, on: harness, timeoutSeconds: timeoutSeconds)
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
