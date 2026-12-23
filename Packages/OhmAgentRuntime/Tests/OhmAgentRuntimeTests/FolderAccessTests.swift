import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// What each agent may do in its chat's folder. A slip here lets one change files nobody was asked about, without a sign.
@Suite("Working in a chat's folder")
struct FolderAccessTests {
    // MARK: - Variables

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "ohm-folder-\(UUID().uuidString)")

    // MARK: - Actions - Tests

    @Test("Claude Code reads in Read only, and in Ask waits for each change over any rule that would let it through")
    func claudeArguments() {
        let look = arguments(for: .look)
        let ask = arguments(for: .ask)
        #expect(value(of: "--tools", in: look) == "Read,Glob,Grep")
        #expect(!look.contains("--permission-prompt-tool"))
        #expect(value(of: "--tools", in: ask)?.contains("Bash") == true)
        #expect(value(of: "--permission-prompt-tool", in: ask) == "stdio")
        for arguments in [look, ask] {
            #expect(!arguments.contains("bypassPermissions"))
            let settings = value(of: "--settings", in: arguments).flatMap { OhmJSON.parseObject($0) }
            #expect(settings?["disableAllHooks"] as? Bool == true)
            let asked = (settings?["permissions"] as? [String: [String]])?["ask"] ?? []
            #expect(Set(asked) == ["Edit", "Write", "NotebookEdit", "Bash"])
        }
        // Without anyone to answer, nothing changes.
        #expect(request(.ask, handler: nil).effectivePermissionMode == .readFolder)
    }

    @Test("Claude Code's question reaches the person, and it hears their answer", arguments: [true, false])
    func claudeAsks(allows: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try agent(
            """
            for raw in sys.stdin:
                message = json.loads(raw)
                if message["type"] == "user":
                    print(json.dumps({"type": "control_request", "request_id": "q", "request": {"subtype": "can_use_tool", "tool_name": "Write", "input": {"file_path": "/work/notes.md", "content": "hi"}}}), flush=True)
                if message["type"] == "control_response":
                    print(json.dumps({"type": "result", "result": message["response"]["response"]["behavior"]}), flush=True)
            """)
        let asked = Mutex<[AgentApprovalRequest]>([])
        let request = request(.ask) { question in
            asked.withLock { $0.append(question) }
            return allows
        }
        let last = await run(ClaudeCodeHarness(executablePath: script), request)
        #expect(last == .completed(finalText: allows ? "allow" : "deny"))
        let question = try #require(asked.withLock { $0 }.first)
        #expect(question.actionSummary == "Change notes.md" && question.folder == folder.path)
    }

    @Test("Codex names the file it changes, which only the item before its question does")
    func codexFileChange() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try agent(
            """
            def say(value): print(json.dumps(value), flush=True)
            for raw in sys.stdin:
                message = json.loads(raw)
                method = message.get("method")
                if method == "initialize": say({"id": message["id"], "result": {}})
                if method == "thread/start": say({"id": message["id"], "result": {"thread": {"id": "t"}, "sandbox": message["params"]["sandbox"]}})
                if method == "turn/start":
                    say({"id": message["id"], "result": {"turn": {"id": "u"}}})
                    say({"method": "item/started", "params": {"item": {"type": "fileChange", "id": "i", "changes": [{"path": "/work/notes.md", "kind": {"type": "add"}}]}}})
                    say({"id": 90, "method": "item/fileChange/requestApproval", "params": {"itemId": "i", "grantRoot": None}})
                if message.get("id") == 90:
                    say({"method": "item/completed", "params": {"item": {"type": "agentMessage", "id": "m", "text": message["result"]["decision"]}}})
                    say({"method": "turn/completed", "params": {"turn": {"status": "completed"}}})
            """)
        let asked = Mutex<[AgentApprovalRequest]>([])
        let request = request(.ask) { question in
            asked.withLock { $0.append(question) }
            return true
        }
        let last = await run(CodexHarness(executablePath: script, mode: .appServer), request)
        #expect(last == .completed(finalText: "accept"))
        #expect(asked.withLock { $0 }.first?.actionSummary.contains("/work/notes.md") == true)
    }

    @Test("Codex in Read only leaves out the commands the person always allows in it")
    func codexReadOnly() {
        let arguments = CodexHarness.buildArguments(executablePath: "codex", request: request(.look))
        #expect(arguments.contains("--ignore-rules") && value(of: "--sandbox", in: arguments) == "read-only")
    }

    // MARK: - Mutators

    private func request(
        _ mode: TrustDialMode, handler: (@Sendable (AgentApprovalRequest) async -> Bool)? = { _ in false }
    ) -> HarnessRequest {
        HarnessRequest(
            prompt: "go", workingDirectory: folder,
            policyContext: AgentPolicyContext(trustDialMode: mode, approvalHandler: handler),
            permissionMode: .init(AgentPermissions(mode: mode).folder(true, isPrivateSpace: false)),
            persistSession: true)
    }

    private func arguments(for mode: TrustDialMode) -> [String] {
        ClaudeCodeHarness.buildArguments(
            executablePath: "claude", request: request(mode), mcpConfigPath: nil, inputFormatStreamJSON: true)
    }

    private func value(of flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    private func agent(_ body: String) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("agent")
        try "#!/usr/bin/env python3\nimport json, sys\n\(body)".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        return script.path
    }

    private func run(_ harness: any HarnessTransport, _ request: HarnessRequest) async -> HarnessEvent? {
        var last: HarnessEvent?
        for await event in await harness.start(request: request) { last = event }
        await harness.stop()
        return last
    }
}
