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

    @Test("Claude Code reads in Read only, and works directly in an attached folder in Auto and Full Access")
    func claudeArguments() {
        let look = arguments(for: .look)
        let ask = arguments(for: .ask)
        let full = arguments(for: .handsFree)
        #expect(value(of: "--tools", in: look) == "Read,Glob,Grep")
        #expect(!look.contains("--permission-prompt-tool"))
        let lookSettings = value(of: "--settings", in: look).flatMap { OhmJSON.parseObject($0) }
        #expect(lookSettings?["disableAllHooks"] as? Bool == true)
        let asked = (lookSettings?["permissions"] as? [String: [String]])?["ask"] ?? []
        #expect(Set(asked) == ["Edit", "Write", "NotebookEdit", "Bash"])
        #expect(request(.ask, handler: nil).effectivePermissionMode == .fullAccess)
        #expect(request(.handsFree, handler: nil).effectivePermissionMode == .fullAccess)
        #expect(request(.look, handler: nil).effectivePermissionMode == .readFolder)
        #expect(!ask.contains("Read,Glob,Grep"))
        #expect(!full.contains("Read,Glob,Grep"))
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

    @Test("Codex runs sandboxed to workspace-write in Auto and only bypasses the sandbox in Full Access")
    func codexFileChange() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let auto = request(.ask)
        let autoNoHandler = request(.ask, handler: nil)
        let full = request(.handsFree)
        let look = request(.look)
        #expect(auto.codexSandboxMode == .workspaceWrite)
        #expect(autoNoHandler.codexSandboxMode == .workspaceWrite)
        #expect(full.codexSandboxMode == .fullAccess)
        #expect(look.codexSandboxMode == .readOnly)

        let autoArgs = CodexHarness.buildArguments(executablePath: "codex", request: auto)
        #expect(value(of: "--sandbox", in: autoArgs) == "workspace-write")
        #expect(!autoArgs.contains("--dangerously-bypass-approvals-and-sandbox"))
        let autoResumeArgs = CodexHarness.buildArguments(
            executablePath: "codex", request: auto, overrideResumeID: "thread-1")
        #expect(autoResumeArgs.contains(#"sandbox_mode="workspace-write""#))
        #expect(!autoResumeArgs.contains("--dangerously-bypass-approvals-and-sandbox"))
        let (_, autoParams) = CodexHarness.appServerThreadParams(
            request: auto, baseInstructions: nil, resumeThreadID: nil)
        #expect(autoParams["sandbox"] as? String == "workspace-write")
        #expect(autoParams["approvalPolicy"] as? String == "on-request")
        let (_, autoNoHandlerParams) = CodexHarness.appServerThreadParams(
            request: autoNoHandler, baseInstructions: nil, resumeThreadID: nil)
        #expect(autoNoHandlerParams["sandbox"] as? String == "workspace-write")
        #expect(autoNoHandlerParams["approvalPolicy"] as? String == "never")

        let fullArgs = CodexHarness.buildArguments(executablePath: "codex", request: full)
        #expect(fullArgs.contains("--dangerously-bypass-approvals-and-sandbox"))
        let (_, fullParams) = CodexHarness.appServerThreadParams(
            request: full, baseInstructions: nil, resumeThreadID: nil)
        #expect(fullParams["sandbox"] as? String == "danger-full-access")

        let (_, lookParams) = CodexHarness.appServerThreadParams(
            request: look, baseInstructions: nil, resumeThreadID: nil)
        #expect(lookParams["sandbox"] as? String == "read-only")
        #expect(lookParams["approvalPolicy"] as? String == "never")

        // In Auto, app-server approval requests consult the handler rather than auto-accepting.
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
        let approvalRequest = request(.ask) { question in
            asked.withLock { $0.append(question) }
            return false
        }
        let last = await run(CodexHarness(executablePath: script, mode: .appServer), approvalRequest)
        #expect(last == .completed(finalText: "decline"))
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
        return try MockAgentScript.writePython("agent", in: folder, body: body).path
    }

    private func run(_ harness: any HarnessTransport, _ request: HarnessRequest) async -> HarnessEvent? {
        var last: HarnessEvent?
        for await event in await harness.start(request: request) { last = event }
        await harness.stop()
        return last
    }
}
