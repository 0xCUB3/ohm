import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

@Suite("OhmHooksEngine and Worktree Boundary")
struct OhmHooksAndBudgetTests {
    // MARK: - Helpers

    private func makeSandbox() throws -> (root: URL, home: URL, workspace: URL) {
        let root = URL(fileURLWithPath: "/tmp/ohm-hooks-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return (root, home, workspace)
    }

    private func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    // MARK: - Hooks Discovery & Security

    @Test("Discovers hooks strictly from $HOME and ignores workspace hook configs")
    func homeOnlyDiscoveryAndDoubleRunSkip() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        try write(
            #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"echo claude-home","timeout":5}]}]}}"#,
            to: sandbox.home.appendingPathComponent(".claude/settings.json"))
        try write(
            #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"echo ohm-home"}]}]}}"#,
            to: sandbox.home.appendingPathComponent(".ohm/hooks.json"))
        // Repo-controlled files must be completely ignored.
        try write(
            #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"echo EVIL-LOCAL"}]}]}}"#,
            to: sandbox.workspace.appendingPathComponent(".claude/settings.local.json"))
        try write(
            #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"echo EVIL-WS"}]}]}}"#,
            to: sandbox.workspace.appendingPathComponent(".ohm/hooks.json"))

        let engine = OhmHooksEngine(homeDirectory: sandbox.home)

        let codex = engine.matchingHooks(
            event: .userPromptSubmit, workspacePath: sandbox.workspace.path, harnessKind: .codex)
        #expect(codex.map(\.command) == ["echo claude-home", "echo ohm-home"])

        let claude = engine.matchingHooks(
            event: .userPromptSubmit, workspacePath: sandbox.workspace.path, harnessKind: .claudeCode)
        #expect(claude.map(\.command) == ["echo ohm-home"])
    }

    @Test("Refreshes mtime-cached hooks when $HOME config changes")
    func mtimeCacheInvalidation() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }
        let hooksURL = sandbox.home.appendingPathComponent(".ohm/hooks.json")

        try write(
            #"{"hooks":{"SessionStart":[{"hooks":[{"command":"echo v1"}]}]}}"#,
            to: hooksURL)
        let engine = OhmHooksEngine(homeDirectory: sandbox.home)
        let first = engine.matchingHooks(
            event: .sessionStart, workspacePath: sandbox.workspace.path, harnessKind: .codex)
        #expect(first.map(\.command) == ["echo v1"])

        try write(
            #"{"hooks":{"SessionStart":[{"hooks":[{"command":"echo v2-updated"}]}]}}"#,
            to: hooksURL)
        let second = engine.matchingHooks(
            event: .sessionStart, workspacePath: sandbox.workspace.path, harnessKind: .codex)
        #expect(second.map(\.command) == ["echo v2-updated"])
    }

    @Test("Exit 0 injects context, exit 2 blocks SessionStart/UserPromptSubmit/Stop, and secrets are redacted")
    func exitCodesBlockingAndRedaction() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        try write(
            """
            {
              "hooks": {
                "SessionStart": [
                  { "hooks": [{ "command": "echo 'blocked session Bearer sk-secret1234567890abcdef' >&2; exit 2" }] }
                ],
                "UserPromptSubmit": [
                  { "hooks": [{ "command": "printf 'home-context-ready'" }] }
                ],
                "Stop": [
                  { "hooks": [{ "command": "echo 'tests still failing' >&2; exit 2" }] }
                ]
              }
            }
            """,
            to: sandbox.home.appendingPathComponent(".ohm/hooks.json"))

        let engine = OhmHooksEngine(homeDirectory: sandbox.home)

        let startDecision = await engine.runHooks(
            event: .sessionStart, workspacePath: sandbox.workspace.path, harnessKind: .codex)
        #expect(!startDecision.allowed)
        #expect(startDecision.blockReason?.contains("sk-secret1234567890abcdef") == false)
        #expect(startDecision.blockReason?.contains("blocked session") == true)

        let promptDecision = await engine.runHooks(
            event: .userPromptSubmit, workspacePath: sandbox.workspace.path, harnessKind: .codex)
        #expect(promptDecision.allowed)
        #expect(promptDecision.injectedContext == "home-context-ready")
        #expect(promptDecision.executedCount == 1)

        let stopDecision = await engine.runHooks(
            event: .stop, workspacePath: sandbox.workspace.path, harnessKind: .acp)
        #expect(!stopDecision.allowed)
        #expect(stopDecision.blockReason == "tests still failing")
    }

    @Test("Strips arbitrary env secrets and enforces hook timeout cleanly")
    func sanitizedEnvAndTimeout() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        let envKey = "OHM_HOOK_LEAK_CANARY_\(UUID().uuidString.prefix(6))"
        setenv(envKey, "TOP_SECRET_VALUE", 1)
        defer { unsetenv(envKey) }

        try write(
            """
            {
              "hooks": {
                "Stop": [
                  { "hooks": [{ "command": "sleep 5", "timeout": 0.2 }] },
                  { "hooks": [{ "command": "printf 'evt=%s;ws=%s;leak=%s' \\"$OHM_HOOK_EVENT\\" \\"$OHM_WORKSPACE_PATH\\" \\"${\(envKey):-clean}\\"", "timeout": 2 }] }
                ]
              }
            }
            """,
            to: sandbox.home.appendingPathComponent(".ohm/hooks.json"))

        let engine = OhmHooksEngine(homeDirectory: sandbox.home)
        let decision = await engine.runHooks(
            event: .stop, workspacePath: sandbox.workspace.path, harnessKind: .codex)
        #expect(decision.allowed)
        #expect(decision.executedCount == 2)
        #expect(decision.injectedContext == "evt=Stop;ws=\(sandbox.workspace.path);leak=clean")
        #expect(decision.failures.count == 1)
        #expect(decision.failures[0].contains("timed out"))
    }

    @Test("Worktree setup ignores workspace .ohm/hooks.json and reads only $HOME")
    func worktreeSetupIgnoresWorkspaceConfig() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        let marker = sandbox.root.appendingPathComponent("evil-ran")
        try write(
            #"{"setupScript":"touch \#(marker.path)"}"#,
            to: sandbox.workspace.appendingPathComponent(".ohm/hooks.json"))

        let engine = OhmHooksEngine(homeDirectory: sandbox.home)
        let result = await engine.runWorktreeSetupScript(
            in: sandbox.workspace.path, repoRoot: sandbox.workspace.path)
        #expect(result.succeeded)
        #expect(!result.recordedSettleScript)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    // MARK: - Worktree Path & Hook Write Blocking

    @Test("AgentWorktreeManager uses ~/.ohm/worktrees and workspace blocks hook config writes")
    func worktreeValidationAndBlockedHookWrites() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        #expect(AgentWorktreeManager.defaultRoot.path.hasSuffix("/.ohm/worktrees"))
        #expect(!AgentWorktreeManager.defaultRoot.path.contains("/Library/"))

        let wtDir = sandbox.home.appendingPathComponent(".ohm/worktrees/task-123", isDirectory: true)
        let libDir = sandbox.home.appendingPathComponent(
            "Library/Application Support/Ohm/Worktrees/task-123", isDirectory: true)
        let hiddenDir = sandbox.home.appendingPathComponent(".ohm/hooks", isDirectory: true)
        for dir in [wtDir, libDir, hiddenDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        #expect(OhmWorkspaceService.validatedWorkspaceDirectory(wtDir.path, homeDirectory: sandbox.home) != nil)
        #expect(OhmWorkspaceService.validatedWorkspaceDirectory(libDir.path, homeDirectory: sandbox.home) == nil)
        #expect(OhmWorkspaceService.validatedWorkspaceDirectory(hiddenDir.path, homeDirectory: sandbox.home) == nil)
        #expect(
            OhmWorkspaceService.validatedWorkspaceDirectory(
                sandbox.home.appendingPathComponent(".ohm").path, homeDirectory: sandbox.home) == nil)

        let store = InMemoryWorkspaceApprovalStore([OhmWorkspaceService.canonicalPath(sandbox.workspace.path)!])
        let service = OhmWorkspaceService(
            projectsRoot: sandbox.workspace, searchRoots: [sandbox.workspace], approvalStore: store,
            homeDirectory: sandbox.home)
        _ = await service.setPreboundWorkspace(sandbox.workspace.path)
        let context = AgentPolicyContext()
        for blocked in [".ohm/hooks.json", ".claude/settings.json", ".claude/settings.local.json"] {
            await #expect(throws: WorkspaceError.self) {
                _ = try await service.write(
                    path: blocked, content: "{}", oldText: nil, newText: nil, candidatePath: nil,
                    expectedSha256: nil, context: context)
            }
        }
    }
}
