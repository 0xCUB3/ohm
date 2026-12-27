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
        #expect(args.contains("mcp_servers.ohm.tools.tool_call.approval_mode=\"approve\""))

        let askRequest = HarnessRequest(
            prompt: "Read repo",
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            policyContext: AgentPolicyContext(trustDialMode: .ask, approvalHandler: { _ in true }),
            permissionMode: .askInFolder,
            mcpSocketPath: "/tmp/test.sock",
            mcpNonce: "abc123",
            persistSession: true)
        let askArgs = CodexHarness.appServerArguments(
            executablePath: "/usr/local/bin/codex", request: askRequest,
            codexHome: URL(fileURLWithPath: "/tmp/missing-codex-home"))
        #expect(askArgs.contains("web_search=\"disabled\""))
        #expect(askArgs.contains("mcp_servers.ohm.tools.tool_call.approval_mode=\"approve\""))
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

    @Test("MCP tools/list includes orchestration only for Ask sockets and honors excluded tools")
    func mcpToolsFiltering() {
        let askTools =
            ((OhmMCPProtocol.toolsListResult(includeWorkspaceTools: true, excludedTools: ["workspace_run"])["tools"]
            as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        #expect(askTools.contains("delegate_task"))
        #expect(askTools.contains("orchestrator_capabilities"))
        #expect(askTools.contains("thread_launch"))
        #expect(!askTools.contains("workspace_run"))

        let externalTools =
            ((OhmMCPProtocol.toolsListResult(includeWorkspaceTools: false)["tools"] as? [[String: Any]]) ?? [])
            .compactMap { $0["name"] as? String }
        #expect(!externalTools.contains("delegate_task"))
        #expect(!externalTools.contains("thread_launch"))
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
        try source("init", "--quiet")
        await #expect(throws: AgentDelegationError.self) {
            try await AgentWorktreeManager.createWorktree(repoPath: origin.path, taskID: UUID(), root: worktrees)
        }
        try source("commit", "--quiet", "--allow-empty", "-m", "first")
        try Git(root.path)("clone", "--quiet", origin.path, repo.path)
        await #expect(throws: AgentDelegationError.self) {
            try await AgentWorktreeManager.createWorktree(
                repoPath: origin.path, taskID: UUID(), from: .origin, root: worktrees)
        }

        try Git(repo.path)("commit", "--quiet", "--allow-empty", "-m", "only here")
        try source("commit", "--quiet", "--allow-empty", "-m", "newer there")
        let theirs = try await AgentWorktreeManager.createWorktree(
            repoPath: repo.path, taskID: UUID(), from: .origin, root: worktrees)
        #expect(try Git(theirs.path)("log", "-1", "--format=%s") == "newer there")

        // A worktree of a detached worktree starts from the commit that one is at.
        try Git(theirs.path)("checkout", "--quiet", "--detach")
        try Git(theirs.path)("commit", "--quiet", "--allow-empty", "-m", "detached")
        let nested = try await AgentWorktreeManager.createWorktree(
            repoPath: theirs.path, taskID: UUID(), root: worktrees)
        #expect(try Git(nested.path)("log", "-1", "--format=%s") == "detached")
    }
}
