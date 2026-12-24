import Darwin
import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

@Suite("OhmHooksEngine and OhmHandoffBudget")
struct OhmHooksAndBudgetTests {
    // MARK: - Helpers

    private func makeSandbox() throws -> (root: URL, home: URL, workspace: URL, settleURL: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-hooks-test-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let settleURL = root.appendingPathComponent("state/pending-settle.json")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return (root, home, workspace, settleURL)
    }

    private func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    // MARK: - Hooks Discovery & Filtering

    @Test("Discovers Claude and Ohm hooks, applies matcher, and skips Claude hooks on claudeCode harness")
    func discoveryMatcherAndDoubleRunSkip() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        try write(
            """
            {
              "hooks": {
                "PreToolUse": [
                  {
                    "matcher": "Bash|Write",
                    "hooks": [{ "type": "command", "command": "echo claude-global", "timeout": 5 }]
                  }
                ]
              }
            }
            """,
            to: sandbox.home.appendingPathComponent(".claude/settings.json"))

        try write(
            """
            {
              "hooks": {
                "PreToolUse": [
                  {
                    "matcher": "Bash",
                    "hooks": [{ "command": "echo claude-local" }]
                  }
                ]
              }
            }
            """,
            to: sandbox.workspace.appendingPathComponent(".claude/settings.local.json"))

        try write(
            """
            {
              "hooks": {
                "PreToolUse": [
                  {
                    "matcher": "*",
                    "hooks": [{ "command": "echo ohm-ws" }]
                  }
                ]
              }
            }
            """,
            to: sandbox.workspace.appendingPathComponent(".ohm/hooks.json"))

        let engine = OhmHooksEngine(
            homeDirectory: sandbox.home,
            pendingSettleScripts: PendingSettleScripts(fileURL: sandbox.settleURL))

        // Codex sees Claude global + Claude local + Ohm workspace for Bash
        let codexBash = engine.matchingHooks(
            event: .preToolUse, workspacePath: sandbox.workspace.path, harnessKind: .codex, toolName: "Bash")
        #expect(codexBash.map(\.command) == ["echo claude-global", "echo claude-local", "echo ohm-ws"])

        // Matcher filters out Read for Claude hooks, keeping Ohm wildcard hook
        let acpRead = engine.matchingHooks(
            event: .preToolUse, workspacePath: sandbox.workspace.path, harnessKind: .acp, toolName: "Read")
        #expect(acpRead.map(\.command) == ["echo ohm-ws"])

        // Claude Code skips .claude/settings*.json so hooks never double-run, while keeping .ohm/hooks.json
        let claudeBash = engine.matchingHooks(
            event: .preToolUse, workspacePath: sandbox.workspace.path, harnessKind: .claudeCode, toolName: "Bash")
        #expect(claudeBash.map(\.command) == ["echo ohm-ws"])

        // Pi also receives Claude hooks
        let piWrite = engine.matchingHooks(
            event: .preToolUse, workspacePath: sandbox.workspace.path, harnessKind: .pi, toolName: "Write")
        #expect(piWrite.map(\.command) == ["echo claude-global", "echo ohm-ws"])
    }

    @Test("Refreshes mtime-cached hooks when config file changes")
    func mtimeCacheInvalidation() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }
        let hooksURL = sandbox.workspace.appendingPathComponent(".ohm/hooks.json")

        try write(
            #"{"hooks":{"SessionStart":[{"hooks":[{"command":"echo v1"}]}]}}"#,
            to: hooksURL)
        let engine = OhmHooksEngine(
            homeDirectory: sandbox.home,
            pendingSettleScripts: PendingSettleScripts(fileURL: sandbox.settleURL))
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

    // MARK: - Hooks Execution

    @Test("Exit 0 injects stdout context and exit 2 blocks Stop and PreToolUse with stderr reason")
    func exitCodesContextInjectionAndBlocking() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        try write(
            """
            {
              "hooks": {
                "UserPromptSubmit": [
                  { "hooks": [{ "command": "printf 'repo-context-ready'" }] }
                ],
                "Stop": [
                  { "hooks": [{ "command": "echo 'tests still failing' >&2; exit 2" }] }
                ],
                "PreToolUse": [
                  {
                    "matcher": "DeleteFile",
                    "hooks": [
                      { "command": "echo 'pre-check' " },
                      { "command": "echo 'blocked dangerous delete' >&2; exit 2" },
                      { "command": "echo 'should-not-run'" }
                    ]
                  }
                ]
              }
            }
            """,
            to: sandbox.workspace.appendingPathComponent(".ohm/hooks.json"))

        let engine = OhmHooksEngine(
            homeDirectory: sandbox.home,
            pendingSettleScripts: PendingSettleScripts(fileURL: sandbox.settleURL))

        let promptDecision = await engine.runHooks(
            event: .userPromptSubmit, workspacePath: sandbox.workspace.path, harnessKind: .codex)
        #expect(promptDecision.allowed)
        #expect(promptDecision.injectedContext == "repo-context-ready")
        #expect(promptDecision.executedCount == 1)

        let stopDecision = await engine.runHooks(
            event: .stop, workspacePath: sandbox.workspace.path, harnessKind: .acp)
        #expect(!stopDecision.allowed)
        #expect(stopDecision.blockReason == "tests still failing")

        let preToolDecision = await engine.runHooks(
            event: .preToolUse, workspacePath: sandbox.workspace.path, harnessKind: .pi, toolName: "DeleteFile")
        #expect(!preToolDecision.allowed)
        #expect(preToolDecision.blockReason == "blocked dangerous delete")
        #expect(preToolDecision.injectedContext == "pre-check")
        #expect(preToolDecision.executedCount == 2)
    }

    @Test("Enforces hook timeout cleanly without blocking subsequent hooks")
    func hookTimeout() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        try write(
            """
            {
              "hooks": {
                "Notification": [
                  { "hooks": [{ "command": "sleep 5", "timeout": 0.2 }] },
                  { "hooks": [{ "command": "echo recovered", "timeout": 2 }] }
                ]
              }
            }
            """,
            to: sandbox.workspace.appendingPathComponent(".ohm/hooks.json"))

        let engine = OhmHooksEngine(
            homeDirectory: sandbox.home,
            pendingSettleScripts: PendingSettleScripts(fileURL: sandbox.settleURL))
        let decision = await engine.runHooks(
            event: .notification, workspacePath: sandbox.workspace.path, harnessKind: .codex)
        #expect(decision.allowed)
        #expect(decision.executedCount == 2)
        #expect(decision.injectedContext == "recovered")
        #expect(decision.failures.count == 1)
        #expect(decision.failures[0].contains("timed out"))
    }

    // MARK: - Worktree Setup & PendingSettleScripts

    @Test("Runs worktree setupScript and persists PendingSettleScripts as 0600 JSON only when non-empty")
    func worktreeSetupAndPendingSettleScripts() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox.root) }
        let settle = PendingSettleScripts(fileURL: sandbox.settleURL)
        #expect(!FileManager.default.fileExists(atPath: sandbox.settleURL.path))

        try write(
            """
            {
              "setupScript": "echo setup-ok:$OHM_WORKTREE_PATH",
              "stopOnSettle": "echo teardown-ok"
            }
            """,
            to: sandbox.workspace.appendingPathComponent(".ohm/hooks.json"))

        let engine = OhmHooksEngine(homeDirectory: sandbox.home, pendingSettleScripts: settle)
        let setupResult = await engine.runWorktreeSetupScript(
            in: sandbox.workspace.path, repoRoot: sandbox.workspace.path)
        #expect(setupResult.succeeded)
        #expect(setupResult.recordedSettleScript)
        #expect(setupResult.output.contains("setup-ok:"))

        var st = stat()
        #expect(stat(sandbox.settleURL.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        let settleResult = await engine.runPendingSettleScript(for: sandbox.workspace.path)
        #expect(settleResult?.succeeded == true)
        #expect(settleResult?.output == "teardown-ok")
        // File is removed once empty
        #expect(!FileManager.default.fileExists(atPath: sandbox.settleURL.path))
    }

    // MARK: - OhmHandoffBudget

    @Test("Clamps tokenCap into [1_024, 64_000] and byteCap into min(64_000, tokenCap * 4)")
    func budgetClamping() {
        let low = OhmHandoffBudget(tokenCap: 100)
        #expect(low.tokenCap == 1_024)
        #expect(low.byteCap == 4_096)

        let high = OhmHandoffBudget(tokenCap: 200_000)
        #expect(high.tokenCap == 64_000)
        #expect(high.byteCap == 64_000)

        let mid = OhmHandoffBudget(tokenCap: 4_000)
        #expect(mid.tokenCap == 4_000)
        #expect(mid.byteCap == 16_000)

        let fallback = OhmHandoffBudget()
        #expect(fallback.tokenCap == 16_000)
        #expect(fallback.byteCap == 64_000)
    }

    @Test("Prioritizes latest user, latest assistant, first user, latest tool/file, then walks backwards")
    func handoffPrioritySelectionAndRecoveryHint() {
        let filler = String(repeating: "x", count: 2_000)
        let turns: [OhmHandoffTurn] = [
            OhmHandoffTurn(id: "t0", kind: .user, text: "First user goal"),
            OhmHandoffTurn(id: "t1", kind: .assistant, text: "Early reply \(filler)"),
            OhmHandoffTurn(id: "t2", kind: .user, text: "Middle user \(filler)"),
            OhmHandoffTurn(id: "t3", kind: .fileChange, text: "Edited Foo.swift"),
            OhmHandoffTurn(id: "t4", kind: .assistant, text: "Middle assistant \(filler)"),
            OhmHandoffTurn(id: "t5", kind: .user, text: "Latest user instruction"),
            OhmHandoffTurn(id: "t6", kind: .assistant, text: "Latest assistant summary"),
            OhmHandoffTurn(id: "t7", kind: .compaction, text: "Compacted summary"),
        ]

        // 1_024 tokens -> 4_096 bytes: keeps all 4 priority items (t0, t3, t5, t6),
        // then walks backwards fitting t7 and t4, and omits t2 and t1.
        let selection = OhmHandoffBudget.selectHistory(turns, tokenCap: 1_024, threadID: "thr-42")
        let ids = selection.turns.map(\.id)
        #expect(ids == ["t0", "t3", "t4", "t5", "t6", "t7"])
        #expect(selection.byteCount <= selection.byteCap)
        #expect(selection.omittedTurnIDs == ["t1", "t2"])
        #expect(selection.recoveryHint?.contains("thread_read") == true)
        #expect(selection.recoveryHint?.contains("thr-42") == true)
        #expect(selection.recoveryHint?.contains("t1") == true)
        #expect(selection.recoveryHint?.contains("t2") == true)
    }

    @Test("Truncates long command outputs to last 2,000 chars via HarnessEvent.truncateTail")
    func commandOutputTailTruncation() {
        let prefix = String(repeating: "a", count: 3_000)
        let marker = "END_MARKER_999"
        let full = prefix + marker
        let turns = [
            OhmHandoffTurn(id: "cmd1", kind: .commandOutput, text: full)
        ]

        let selection = OhmHandoffBudget.selectHistory(turns, tokenCap: 16_000)
        #expect(selection.turns.count == 1)
        let packed = selection.turns[0].text
        #expect(packed.utf16.count == 2_000)
        #expect(packed.hasSuffix(marker))
        #expect(selection.omittedTurnIDs.isEmpty)
        #expect(selection.recoveryHint == nil)
    }
}
