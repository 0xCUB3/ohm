import Darwin
import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

@Suite("OhmHooksEngine and Worktree Boundary")
struct OhmHooksAndBudgetTests {
    // MARK: - Helpers

    private func withSandbox(_ body: (URL, URL, URL) async throws -> Void) async throws {
        let root = URL(fileURLWithPath: "/tmp/ohm-hooks-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root, home, workspace)
    }

    private func write(_ content: String, in base: URL, relative: String = ".ohm/hooks.json") throws {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    // MARK: - Hooks Discovery & Security

    @Test("Discovers hooks strictly from $HOME and ignores workspace hook configs")
    func homeOnlyDiscoveryAndDoubleRunSkip() async throws {
        try await withSandbox { _, home, workspace in
            try write(
                #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"echo claude-home","timeout":5}]}]}}"#,
                in: home, relative: ".claude/settings.json")
            try write(#"{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"echo ohm-home"}]}]}}"#, in: home)
            // Repo-controlled files must be completely ignored.
            try write(
                #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"echo EVIL-LOCAL"}]}]}}"#,
                in: workspace, relative: ".claude/settings.local.json")
            try write(#"{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"echo EVIL-WS"}]}]}}"#, in: workspace)

            let engine = OhmHooksEngine(homeDirectory: home)
            for (kind, expected) in [
                (HarnessKind.codex, ["echo claude-home", "echo ohm-home"]),
                (.claudeCode, ["echo ohm-home"]),
            ] {
                let matched = engine.matchingHooks(
                    event: .userPromptSubmit, workspacePath: workspace.path, harnessKind: kind)
                #expect(matched.map(\.command) == expected)
            }
        }
    }

    @Test("Refreshes mtime-cached hooks when $HOME config changes")
    func mtimeCacheInvalidation() async throws {
        try await withSandbox { _, home, workspace in
            let engine = OhmHooksEngine(homeDirectory: home)
            for cmd in ["echo v1", "echo v2-updated"] {
                try write(#"{"hooks":{"SessionStart":[{"hooks":[{"command":"\#(cmd)"}]}]}}"#, in: home)
                let matched = engine.matchingHooks(
                    event: .sessionStart, workspacePath: workspace.path, harnessKind: .codex)
                #expect(matched.map(\.command) == [cmd])
            }
        }
    }

    @Test("Refreshes cached hooks on same-second, same-byte-length in-place edits")
    func sameSecondSameSizeReload() async throws {
        try await withSandbox { _, home, workspace in
            let engine = OhmHooksEngine(homeDirectory: home)
            let url = home.appendingPathComponent(".ohm/hooks.json")
            let v1 = #"{"hooks":{"SessionStart":[{"hooks":[{"command":"echo aaa1"}]}]}}"#
            let v2 = #"{"hooks":{"SessionStart":[{"hooks":[{"command":"echo bbb2"}]}]}}"#
            #expect(v1.utf8.count == v2.utf8.count)
            try write(v1, in: home)
            let first = engine.matchingHooks(
                event: .sessionStart, workspacePath: workspace.path, harnessKind: .codex)
            #expect(first.map(\.command) == ["echo aaa1"])

            // Overwrite in place (preserving inode) within the same second and with identical byte length.
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(v2.utf8))
            try handle.close()

            let second = engine.matchingHooks(
                event: .sessionStart, workspacePath: workspace.path, harnessKind: .codex)
            #expect(second.map(\.command) == ["echo bbb2"])
        }
    }

    @Test("Refreshes cached hooks when same-inode, same-size overwrite preserves mtime via utimes")
    func ctimeCacheInvalidationWhenMtimePreserved() async throws {
        try await withSandbox { _, home, workspace in
            let engine = OhmHooksEngine(homeDirectory: home)
            let url = home.appendingPathComponent(".ohm/hooks.json")
            let v1 = #"{"hooks":{"SessionStart":[{"hooks":[{"command":"echo aaa1"}]}]}}"#
            let v2 = #"{"hooks":{"SessionStart":[{"hooks":[{"command":"echo bbb2"}]}]}}"#
            #expect(v1.utf8.count == v2.utf8.count)
            try write(v1, in: home)

            var before = stat()
            #expect(stat(url.path, &before) == 0)
            let first = engine.matchingHooks(
                event: .sessionStart, workspacePath: workspace.path, harnessKind: .codex)
            #expect(first.map(\.command) == ["echo aaa1"])

            // Wait briefly so the kernel advances ctime even when mtime is reset to the exact old timestamp.
            try await Task.sleep(for: .milliseconds(20))
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(v2.utf8))
            try handle.close()

            var times = [
                timeval(
                    tv_sec: before.st_atimespec.tv_sec,
                    tv_usec: __darwin_suseconds_t(before.st_atimespec.tv_nsec / 1000)),
                timeval(
                    tv_sec: before.st_mtimespec.tv_sec,
                    tv_usec: __darwin_suseconds_t(before.st_mtimespec.tv_nsec / 1000)),
            ]
            #expect(utimes(url.path, &times) == 0)
            var after = stat()
            #expect(stat(url.path, &after) == 0)
            #expect(after.st_ino == before.st_ino && after.st_size == before.st_size)
            #expect(after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec)

            let second = engine.matchingHooks(
                event: .sessionStart, workspacePath: workspace.path, harnessKind: .codex)
            #expect(second.map(\.command) == ["echo bbb2"])
        }
    }

    @Test("Exit 0 injects context, exit 2 blocks SessionStart/UserPromptSubmit/Stop, and secrets are redacted")
    func exitCodesBlockingAndRedaction() async throws {
        try await withSandbox { _, home, workspace in
            try write(
                """
                {"hooks":{
                  "SessionStart":[{"hooks":[{"command":"echo 'blocked session Bearer sk-secret1234567890abcdef' >&2; exit 2"}]}],
                  "UserPromptSubmit":[{"hooks":[{"command":"printf 'home-context-ready'"}]}],
                  "Stop":[{"hooks":[{"command":"echo 'tests still failing' >&2; exit 2"}]}]
                }}
                """, in: home)
            let engine = OhmHooksEngine(homeDirectory: home)

            let start = await engine.runHooks(
                event: .sessionStart, workspacePath: workspace.path, harnessKind: .codex)
            #expect(!start.allowed)
            #expect(start.blockReason?.contains("sk-secret1234567890abcdef") == false)
            #expect(start.blockReason?.contains("blocked session") == true)

            let prompt = await engine.runHooks(
                event: .userPromptSubmit, workspacePath: workspace.path, harnessKind: .codex)
            #expect(prompt.allowed && prompt.injectedContext == "home-context-ready" && prompt.executedCount == 1)

            let stop = await engine.runHooks(event: .stop, workspacePath: workspace.path, harnessKind: .acp)
            #expect(!stop.allowed && stop.blockReason == "tests still failing")
        }
    }

    @Test("Strips arbitrary env secrets and enforces hook timeout cleanly")
    func sanitizedEnvAndTimeout() async throws {
        try await withSandbox { _, home, workspace in
            let envKey = "OHM_HOOK_LEAK_CANARY_\(UUID().uuidString.prefix(6))"
            setenv(envKey, "TOP_SECRET_VALUE", 1)
            defer { unsetenv(envKey) }

            try write(
                """
                {"hooks":{"Stop":[
                  {"hooks":[{"command":"sleep 5","timeout":0.2}]},
                  {"hooks":[{"command":"printf 'evt=%s;ws=%s;leak=%s' \\"$OHM_HOOK_EVENT\\" \\"$OHM_WORKSPACE_PATH\\" \\"${\(envKey):-clean}\\"","timeout":2}]}
                ]}}
                """, in: home)
            let decision = await OhmHooksEngine(homeDirectory: home).runHooks(
                event: .stop, workspacePath: workspace.path, harnessKind: .codex)
            #expect(decision.allowed && decision.executedCount == 2)
            #expect(decision.injectedContext == "evt=Stop;ws=\(workspace.path);leak=clean")
            #expect(decision.failures.count == 1 && decision.failures[0].contains("timed out"))
        }
    }

    @Test("Worktree setup ignores workspace .ohm/hooks.json and reads only $HOME")
    func worktreeSetupIgnoresWorkspaceConfig() async throws {
        try await withSandbox { root, home, workspace in
            let marker = root.appendingPathComponent("evil-ran")
            try write(#"{"setupScript":"touch \#(marker.path)"}"#, in: workspace)
            let result = await OhmHooksEngine(homeDirectory: home).runWorktreeSetupScript(
                in: workspace.path, repoRoot: workspace.path)
            #expect(result.succeeded && !result.recordedSettleScript)
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }

    // MARK: - Worktree Path & Hook Write Blocking

    @Test("AgentWorktreeManager uses ~/.ohm/worktrees and workspace blocks hook config writes")
    func worktreeValidationAndBlockedHookWrites() async throws {
        try await withSandbox { _, home, workspace in
            #expect(AgentWorktreeManager.defaultRoot.path.hasSuffix("/.ohm/worktrees"))
            #expect(!AgentWorktreeManager.defaultRoot.path.contains("/Library/"))

            let cases: [(String, Bool)] = [
                (".ohm/worktrees/task-123", true),
                ("Library/Application Support/Ohm/Worktrees/task-123", false),
                (".ohm/hooks", false),
                (".ohm", false),
            ]
            for (relative, valid) in cases {
                let dir = home.appendingPathComponent(relative, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let resolved = OhmWorkspaceService.validatedWorkspaceDirectory(dir.path, homeDirectory: home)
                #expect((resolved != nil) == valid, "\(relative)")
            }

            let store = InMemoryWorkspaceApprovalStore([OhmWorkspaceService.canonicalPath(workspace.path)!])
            let service = OhmWorkspaceService(
                projectsRoot: workspace, searchRoots: [workspace], approvalStore: store, homeDirectory: home)
            _ = await service.setPreboundWorkspace(workspace.path)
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
}
