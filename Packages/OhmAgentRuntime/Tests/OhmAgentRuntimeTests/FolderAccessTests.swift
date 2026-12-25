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

    @Test("Codex runs directly in an attached folder in Auto without prompting for file changes")
    func codexFileChange() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(request(.ask).effectivePermissionMode == .fullAccess)
        #expect(request(.handsFree).effectivePermissionMode == .fullAccess)
        #expect(request(.look).effectivePermissionMode == .readFolder)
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
