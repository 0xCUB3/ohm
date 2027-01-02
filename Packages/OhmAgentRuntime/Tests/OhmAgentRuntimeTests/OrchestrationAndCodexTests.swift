import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

@Suite("CodexHarness fixes and orchestration contracts")
struct OrchestrationAndCodexTests {
    @Test("Codex app-server passes reasoning summary and priority service tier in Full Access and omits workspace_run")
    func codexAppServerArgsAndParams() {
        let request = HarnessRequest(
            prompt: "Run checks",
            model: "gpt-6.2-sol",
            reasoningEffort: .high,
            fastMode: true,
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            policyContext: AgentPolicyContext(trustDialMode: .handsFree),
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/test.sock",
            mcpNonce: "abc123",
            persistSession: true)

        let args = CodexHarness.appServerArguments(
            executablePath: "/usr/local/bin/codex", request: request,
            codexHome: URL(fileURLWithPath: "/tmp/missing-codex-home"))

        #expect(args.contains("model_reasoning_summary=\"auto\""))
        #expect(args.contains("service_tier=\"priority\""))
        #expect(args.contains("web_search=\"disabled\""))
        #expect(!args.contains("mcp_servers.ohm.tools.workspace_run.approval_mode=\"approve\""))
        #expect(args.contains("mcp_servers.ohm.tools.delegate_task.approval_mode=\"approve\""))
        #expect(args.contains("mcp_servers.ohm.tools.device.approval_mode=\"approve\""))

        let askRequest = HarnessRequest(
            prompt: "Read repo",
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            policyContext: AgentPolicyContext(trustDialMode: .ask, approvalHandler: { _ in true }),
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/test.sock",
            mcpNonce: "abc123",
            persistSession: true)
        let askArgs = CodexHarness.appServerArguments(
            executablePath: "/usr/local/bin/codex", request: askRequest,
            codexHome: URL(fileURLWithPath: "/tmp/missing-codex-home"))
        #expect(askArgs.contains("web_search=\"disabled\""))
        #expect(askArgs.contains("mcp_servers.ohm.tools.device.approval_mode=\"approve\""))
        #expect(!askArgs.contains("mcp_servers.ohm.tools.workspace_run.approval_mode=\"approve\""))

        let (_, startParams) = CodexHarness.appServerThreadParams(
            request: request, baseInstructions: nil, resumeThreadID: nil)
        #expect(startParams["serviceTier"] as? String == "priority")
        #expect((startParams["config"] as? [String: Any])?["model_reasoning_summary"] as? String == "auto")

        let (resumeMethod, resumeParams) = CodexHarness.appServerThreadParams(
            request: request, baseInstructions: nil, resumeThreadID: "thread-123")
        #expect(resumeMethod == "thread/resume")
        #expect(resumeParams["serviceTier"] as? String == "priority")
        #expect((resumeParams["config"] as? [String: Any])?["model_reasoning_summary"] as? String == "auto")

        let turnParams = CodexHarness.appServerTurnStartParams(threadID: "thread-123", request: request)
        #expect(turnParams["serviceTier"] as? String == "priority")
        #expect(turnParams["summary"] as? String == "auto")
    }

    @Test("A chat compacts at the chosen limit within its model's own window, and by the agent's own rule without one")
    func compactionLimit() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "ohm-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let cache =
            #"{"models":[{"slug":"wide","context_window":272000,"max_context_window":1000000},"#
            + #"{"slug":"small","context_window":200000}]}"#
        try Data(cache.utf8).write(to: home.appending(path: "models_cache.json"))
        func overrides(_ model: String, _ limit: Int?) -> [[String]] {
            let request = HarnessRequest(
                prompt: "Go", model: model, compactLimit: AskCompactionLimit(tokens: limit), persistSession: true)
            return [
                CodexHarness.appServerArguments(executablePath: "codex", request: request, codexHome: home),
                CodexHarness.buildArguments(executablePath: "codex", request: request, codexHome: home),
            ].map { $0.filter { $0.hasPrefix("model_context") || $0.hasPrefix("model_auto_compact") } }
        }
        for found in overrides("wide", 850_000) {
            #expect(found == ["model_context_window=1000000", "model_auto_compact_token_limit=850000"])
        }
        for found in overrides("small", 850_000) {
            #expect(found == ["model_context_window=200000", "model_auto_compact_token_limit=200000"])
        }
        #expect(overrides("unlisted", 400_000).allSatisfy { $0 == ["model_auto_compact_token_limit=400000"] })
        #expect(overrides("wide", nil) == [[], []])

        let variable = "CLAUDE_CODE_AUTO_COMPACT_WINDOW"
        let automatic = HarnessRequest(prompt: "Go", persistSession: true)
        let limited = HarnessRequest(
            prompt: "Go", compactLimit: AskCompactionLimit(tokens: 850_000), persistSession: true)
        #expect(ClaudeCodeHarness.environment(for: limited, base: [:])[variable] == "850000")
        #expect(ClaudeCodeHarness.environment(for: automatic, base: [:])[variable] == nil)
        // A warm session started under another limit can't take the turn.
        #expect(ClaudeCodeHarness.WarmKey(request: limited) != ClaudeCodeHarness.WarmKey(request: automatic))
        #expect(CodexHarness.WarmKey(request: limited) != CodexHarness.WarmKey(request: automatic))
        #expect(AskCompactionLimit(tokens: 0) == nil)
        #expect(AskCompactionLimit(tokens: 99_000_000)?.tokens == 2_000_000)
        #expect(AskCompactionLimit(tokens: 400_000)?.tokens(in: 0) == 400_000)
        #expect(AskCompactionLimit(tokens: 400_000)?.tokens(in: -100) == 400_000)
    }

    @Test("Codex command tool detail strips zsh wrapper into concise readable titles")
    func codexCommandFormatting() {
        let wrapped = "/bin/zsh -lc 'cd /tmp/repo && swift test --filter Foo'"
        #expect(HarnessToolKind.innerCommand(wrapped) == "cd /tmp/repo && swift test --filter Foo")
        #expect(HarnessToolKind.readableCommandTitle(wrapped) == "swift test --filter Foo")

        let splitFlags = "/bin/zsh -l -c 'echo hello   world'"
        #expect(HarnessToolKind.innerCommand(splitFlags) == "echo hello   world")
        #expect(HarnessToolKind.readableCommandTitle(splitFlags) == "echo hello world")

        let detail = CodexHarness.codexToolDetail(
            itemType: "commandExecution",
            item: ["command": wrapped])
        #expect(detail?.name == "shell")
        #expect(detail?.kind == .command)
        #expect(detail?.target == "swift test --filter Foo")
    }

    @Test("MCP tools/list serves eager tools and tool_search exposes orchestration only for Ask sockets")
    func mcpToolsFiltering() async {
        let eagerAsk =
            ((OhmMCPProtocol.toolsListResult(
                named: AgentToolCatalog.askMCPToolNames.subtracting(["browser_search", "task_status"]))["tools"]
            as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        #expect(Set(eagerAsk) == AgentToolCatalog.eagerToolNames.subtracting(["browser_search", "task_status"]))
        #expect(eagerAsk.contains("tool_search") && eagerAsk.contains("tool_call"))

        let askDispatcher = AgentToolDispatcher(allowedToolNames: AgentToolCatalog.askMCPToolNames)
        let askSearch = await askDispatcher.dispatch(
            AgentToolCall(
                name: "tool_search",
                argumentsJSON: #"{"queries":["delegate_task","orchestrator_capabilities","thread"]}"#))
        let askFound = Set(
            ((OhmJSON.parseObject(askSearch.contentJSON)?["tools"] as? [[String: Any]]) ?? [])
                .compactMap { $0["name"] as? String })
        #expect(askFound == ["delegate_task", "orchestrator_capabilities", "thread"])

        let externalDispatcher = AgentToolDispatcher(allowedToolNames: AgentToolCatalog.mcpToolNames)
        let extSearch = await externalDispatcher.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"queries":["delegate_task","thread"]}"#))
        let extFound =
            ((OhmJSON.parseObject(extSearch.contentJSON)?["tools"] as? [[String: Any]]) ?? [])
            .compactMap { $0["name"] as? String }
        #expect(extFound.isEmpty)
    }

    @Test("AgentWorktreeManager creates isolated checkout from HEAD without uncommitted edits")
    func createsCleanWorktree() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-wt-test-\(UUID().uuidString)")
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let wtRoot = root.appendingPathComponent("worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let git = Git(repo.path)
        _ = try await git.runAsync(["init"])
        try Data("committed\n".utf8).write(to: repo.appendingPathComponent("file.txt"))
        _ = try await git.runAsync(["add", "file.txt"])
        _ = try await git.runAsync(["commit", "-m", "initial"])
        // Uncommitted edit must NOT appear in the isolated worktree.
        try Data("dirty\n".utf8).write(to: repo.appendingPathComponent("file.txt"))

        let taskID = UUID()
        let created = try await AgentWorktreeManager.createWorktree(
            repoPath: repo.path, taskID: taskID, title: "Fix bug!", root: wtRoot)
        #expect(created.branch.hasPrefix("ohm/fix-bug-"))
        let worktreeFile = try String(
            contentsOf: URL(fileURLWithPath: created.path).appendingPathComponent("file.txt"), encoding: .utf8)
        #expect(worktreeFile == "committed\n")
    }

    @Test("A worktree off origin has what origin has, and one with nothing to start from says so")
    func worktreeBases() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-wt-test-\(UUID().uuidString)")
        let (origin, repo) = (root.appendingPathComponent("origin"), root.appendingPathComponent("repo"))
        let worktrees = root.appendingPathComponent("worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = Git(origin.path)
        try await source("init", "--quiet")
        await #expect(throws: AgentDelegationError.self) {
            try await AgentWorktreeManager.createWorktree(repoPath: origin.path, taskID: UUID(), root: worktrees)
        }
        try await source("commit", "--quiet", "--allow-empty", "-m", "first")
        try await Git(root.path)("clone", "--quiet", origin.path, repo.path)
        await #expect(throws: AgentDelegationError.self) {
            try await AgentWorktreeManager.createWorktree(
                repoPath: origin.path, taskID: UUID(), from: .origin, root: worktrees)
        }

        try await Git(repo.path)("commit", "--quiet", "--allow-empty", "-m", "only here")
        try await source("commit", "--quiet", "--allow-empty", "-m", "newer there")
        let theirs = try await AgentWorktreeManager.createWorktree(
            repoPath: repo.path, taskID: UUID(), from: .origin, root: worktrees)
        #expect(try await Git(theirs.path)("log", "-1", "--format=%s") == "newer there")

        // A worktree of a detached worktree starts from the commit that one is at.
        try await Git(theirs.path)("checkout", "--quiet", "--detach")
        try await Git(theirs.path)("commit", "--quiet", "--allow-empty", "-m", "detached")
        let nested = try await AgentWorktreeManager.createWorktree(
            repoPath: theirs.path, taskID: UUID(), root: worktrees)
        #expect(try await Git(nested.path)("log", "-1", "--format=%s") == "detached")
    }

    @Test("delegate_task batches shared context, caps batch size, and blocks worktree in Look mode")
    func delegateTaskBatchingAndGuardrails() async throws {
        actor RecordingHost: AgentOrchestrationHost {
            var requests: [AgentDelegateTaskRequest] = []
            func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
                .init(
                    currentProvider: "claude", currentModel: "sonnet", currentEffort: "high", trustDial: "ask",
                    delegationDepth: 0, macs: [])
            }
            func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskStatus {
                requests.append(request)
                return .init(
                    taskId: UUID().uuidString, childThreadId: UUID().uuidString, provider: request.target?.provider,
                    model: request.target?.model, workState: "working", status: "running")
            }
            func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus {
                throw AgentDelegationError.taskNotFound(taskID)
            }
            func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult {
                throw AgentDelegationError.taskNotFound(taskID)
            }
            func threadList(_ request: AgentThreadListRequest) async throws -> AgentThreadListResult {
                .init(threads: [])
            }
            func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult {
                throw AgentDelegationError.threadNotFound(threadID)
            }
            func threadLaunch(_ request: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult {
                throw AgentDelegationError.unavailable
            }
            func threadSend(_ request: AgentThreadSendRequest) async throws -> AgentThreadSendResult {
                throw AgentDelegationError.unavailable
            }
        }
        let host = RecordingHost()
        let dispatcher = AgentToolDispatcher()
        await dispatcher.setOrchestrationHost(host)

        let batchArgs = OhmJSON.string([
            "context": "Shared repo rules",
            "tasks": (1...20).map { index -> [String: Any] in
                var item: [String: Any] = ["task": "Check \(index)", "title": "Item \(index)"]
                if index == 1 { item["target"] = ["model": "haiku"] }
                return item
            },
        ])
        let result = await dispatcher.dispatch(
            AgentToolCall(name: "delegate_task", argumentsJSON: batchArgs),
            context: AgentPolicyContext(trustDialMode: .handsFree))
        #expect(!result.isError)
        let recorded = await host.requests
        #expect(recorded.count == 20)
        #expect((OhmJSON.parseObject(result.contentJSON)?["tasks"] as? [[String: Any]])?.count == 20)
        #expect(recorded.allSatisfy { $0.mode == .async })
        #expect(recorded.allSatisfy { $0.task.hasPrefix("Shared repo rules\n\nTask:\n") })
        let byTitle = Dictionary(uniqueKeysWithValues: recorded.map { ($0.title ?? "", $0) })
        #expect(byTitle["Item 1"]?.target?.model == "haiku")

        let waited = await dispatcher.dispatch(
            AgentToolCall(name: "delegate_task", argumentsJSON: #"{"mode":"wait","tasks":[{"task":"Review"}]}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree))
        #expect(!waited.isError)
        #expect(await host.requests.last?.mode == .wait)

        // Look mode blocks a batch containing worktree isolation.
        let blocked = await dispatcher.dispatch(
            AgentToolCall(
                name: "delegate_task",
                argumentsJSON: OhmJSON.string([
                    "tasks": [["task": "Edit", "isolation": "worktree"]]
                ])),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(blocked.isError)

        // Exceeding maxActiveSubagents in a batch is refused.
        let tooMany = (1...21).map { ["task": "Item \($0)"] }
        let capped = await dispatcher.dispatch(
            AgentToolCall(name: "delegate_task", argumentsJSON: OhmJSON.string(["tasks": tooMany])),
            context: AgentPolicyContext(trustDialMode: .handsFree))
        #expect(capped.isError)
    }

    @Test("delegate_task batch returns every item, lists tasks via task_status, and keeps repeats")
    func delegateTaskBatchExplicitOutcomesAndTaskRecovery() async throws {
        actor MixedSpeedHost: AgentOrchestrationHost {
            private var launched: [AgentDelegatedTaskStatus] = []

            func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
                .init(
                    currentProvider: "codex", currentModel: "gpt-6.3-astra", currentEffort: "medium",
                    trustDial: "ask", delegationDepth: 0, macs: [])
            }

            func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskStatus {
                if request.isolation == .worktree {
                    try await Task.sleep(for: .milliseconds(40))
                }
                if request.target?.provider == "broken" {
                    throw AgentDelegationError.providerUnavailable("broken")
                }
                let status = AgentDelegatedTaskStatus(
                    taskId: UUID().uuidString, childThreadId: UUID().uuidString, title: request.title,
                    provider: request.target?.provider, model: request.target?.model, workState: "working",
                    status: "running", worktreePath: request.isolation == .worktree ? "/tmp/wt" : nil)
                launched.append(status)
                return status
            }

            func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus {
                guard let hit = launched.first(where: { $0.taskId == taskID.uuidString }) else {
                    throw AgentDelegationError.taskNotFound(taskID)
                }
                return hit
            }

            func listTasks() async throws -> [AgentDelegatedTaskStatus] { launched }
            func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult {
                throw AgentDelegationError.taskNotFound(taskID)
            }
            func threadList(_ request: AgentThreadListRequest) async throws -> AgentThreadListResult {
                .init(threads: [])
            }
            func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult {
                throw AgentDelegationError.threadNotFound(threadID)
            }
            func threadLaunch(_ request: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult {
                throw AgentDelegationError.unavailable
            }
            func threadSend(_ request: AgentThreadSendRequest) async throws -> AgentThreadSendResult {
                throw AgentDelegationError.unavailable
            }
        }

        let host = MixedSpeedHost()
        let dispatcher = AgentToolDispatcher()
        await dispatcher.setOrchestrationHost(host)

        // Slow worktree item at index 0, fast shared item at index 1, failure at index 2, and a legitimate repeated
        // candidate at index 3 (identical provider/model/title/task to index 1).
        let batchArgs = OhmJSON.string([
            "context": "Shared Arena prompt",
            "tasks": [
                [
                    "title": "Arena A", "task": "Propose patch", "isolation": "worktree",
                    "target": ["provider": "claude", "model": "opus"],
                ],
                [
                    "title": "Arena B", "task": "Propose patch", "isolation": "shared",
                    "target": ["provider": "antigravity", "model": "gemini-4-neon"],
                ],
                [
                    "title": "Arena C", "task": "Propose patch", "isolation": "shared",
                    "target": ["provider": "broken", "model": "none"],
                ],
                [
                    "title": "Arena B", "task": "Propose patch", "isolation": "shared",
                    "target": ["provider": "antigravity", "model": "gemini-4-neon"],
                ],
            ],
        ])
        let batch = await dispatcher.dispatch(
            AgentToolCall(name: "delegate_task", argumentsJSON: batchArgs),
            context: AgentPolicyContext(trustDialMode: .ask))
        #expect(!batch.isError)
        let items = try #require(OhmJSON.parseObject(batch.contentJSON)?["tasks"] as? [[String: Any]])
        #expect(items.count == 4, "Every batch item must produce an explicit outcome in input order.")
        #expect(items[0]["provider"] as? String == "claude")
        #expect(items[0]["title"] as? String == "Arena A")
        #expect(items[1]["provider"] as? String == "antigravity")
        #expect(items[1]["title"] as? String == "Arena B")
        #expect(items[2]["status"] as? String == "failed")
        #expect((items[2]["error"] as? String)?.contains("broken") == true)
        #expect(items[3]["provider"] as? String == "antigravity")
        #expect(items[3]["taskId"] as? String != items[1]["taskId"] as? String, "Repeated candidates stay distinct.")

        // Calling task_status without taskId lists all already-launched tasks for recovery before retrying.
        let listed = await dispatcher.dispatch(
            AgentToolCall(name: "task_status", argumentsJSON: "{}"),
            context: AgentPolicyContext(trustDialMode: .ask))
        #expect(!listed.isError)
        let recovered = try JSONDecoder().decode(AgentDelegatedTaskList.self, from: Data(listed.contentJSON.utf8))
        #expect(recovered.tasks.count == 3)
        let returnedIDs = Set([items[0], items[1], items[3]].compactMap { $0["taskId"] as? String })
        #expect(Set(recovered.tasks.map(\.taskId)) == returnedIDs)

        // tool_search("list delegated tasks") discovers task_status so agents find the listing contract.
        let search = await dispatcher.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"list delegated tasks"}"#),
            context: AgentPolicyContext(trustDialMode: .ask))
        let searchNames = (OhmJSON.parseObject(search.contentJSON)?["tools"] as? [[String: Any]] ?? [])
            .compactMap { $0["name"] as? String }
        #expect(searchNames.contains("task_status"))
    }
}
