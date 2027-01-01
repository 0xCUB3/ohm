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

    @Test("Claude Code scopes Auto with MCP and prompt tool, and uses bypassPermissions only in Full Access")
    func claudeArguments() {
        let look = arguments(for: .look)
        let ask = arguments(for: .ask, mcpConfigPath: "/tmp/mcp.json")
        let askNoMCP = arguments(for: .ask, mcpConfigPath: nil)
        let askNoHandler = ClaudeCodeHarness.buildArguments(
            executablePath: "claude", request: request(.ask, handler: nil), mcpConfigPath: "/tmp/mcp.json")
        let full = arguments(for: .handsFree, mcpConfigPath: "/tmp/mcp.json")

        #expect(value(of: "--tools", in: look) == "Read,Glob,Grep")
        #expect(!look.contains("--permission-prompt-tool"))
        let lookSettings = value(of: "--settings", in: look).flatMap { OhmJSON.parseObject($0) }
        #expect(lookSettings?["disableAllHooks"] as? Bool == true)
        let asked = (lookSettings?["permissions"] as? [String: [String]])?["ask"] ?? []
        #expect(Set(asked) == ["Edit", "Write", "NotebookEdit", "Bash"])

        #expect(request(.ask, handler: nil).effectivePermissionMode == .fullAccess)
        #expect(request(.handsFree, handler: nil).effectivePermissionMode == .fullAccess)
        #expect(request(.look, handler: nil).effectivePermissionMode == .readFolder)

        #expect(value(of: "--permission-mode", in: ask) == "acceptEdits")
        #expect(!ask.contains("bypassPermissions"))
        #expect(value(of: "--allowedTools", in: ask) == "mcp__ohm__*")
        #expect(value(of: "--permission-prompt-tool", in: ask) == "stdio")
        #expect(value(of: "--add-dir", in: ask) == folder.path)
        #expect(!ask.contains("Read,Glob,Grep"))

        #expect(value(of: "--permission-mode", in: askNoMCP) == "acceptEdits")
        #expect(!askNoMCP.contains("--allowedTools"))
        #expect(value(of: "--permission-prompt-tool", in: askNoMCP) == "stdio")

        #expect(value(of: "--permission-mode", in: askNoHandler) == "acceptEdits")
        #expect(value(of: "--allowedTools", in: askNoHandler) == "mcp__ohm__*")
        #expect(!askNoHandler.contains("--permission-prompt-tool"))

        #expect(value(of: "--permission-mode", in: full) == "bypassPermissions")
        #expect(value(of: "--add-dir", in: full) == folder.path)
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
        #expect(auto.sandbox == .workspaceWrite)
        #expect(autoNoHandler.sandbox == .workspaceWrite)
        #expect(full.sandbox == .fullAccess)
        #expect(look.sandbox == .readOnly)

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

    @Test("ACP scopes Auto permission replies to reads, Ohm MCP, and in-folder edits while Full Access auto-allows")
    func acpAutoPermissions() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let escapeLink = folder.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outside)
        let danglingLink = folder.appendingPathComponent("dangling.txt")
        try FileManager.default.createSymbolicLink(
            at: danglingLink, withDestinationURL: outside.appendingPathComponent("future.txt"))

        let options: [[String: Any]] = [
            ["optionId": "always", "kind": "allow_always"],
            ["optionId": "once", "kind": "allow_once"],
            ["optionId": "deny", "kind": "reject_once"],
        ]
        func decide(_ toolCall: [String: Any], mode: TrustDialMode, allows: Bool = false) async -> String? {
            let req = HarnessRequest(
                prompt: "go", workingDirectory: folder,
                policyContext: AgentPolicyContext(trustDialMode: mode, approvalHandler: { _ in allows }),
                permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock")
            let reply = await ACPHarness.reply(
                toAgentRequest: "session/request_permission", id: 1,
                params: ["toolCall": toolCall, "options": options], for: req, wrapsMCPCalls: true
            ).payload
            return ((reply["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String
        }

        // In Auto, read-only and verified Ohm MCP calls are allowed without prompting.
        #expect(await decide(["kind": "read"], mode: .ask) == "once")
        #expect(
            await decide(
                [
                    "name": "call_mcp_tool", "kind": "execute",
                    "rawInput": ["ServerName": "ohm", "ToolName": "browser_search"],
                ],
                mode: .ask) == "once")

        // In Auto, edits strictly inside the attached folder are allowed once (never allow_always).
        let insideFile = folder.appendingPathComponent("notes.md").path
        #expect(await decide(["kind": "edit", "rawInput": ["file_path": insideFile]], mode: .ask) == "once")
        #expect(await decide(["kind": "write", "locations": [["path": insideFile]]], mode: .ask) == "once")

        // Missing operation input fails closed even when the handler would allow.
        #expect(await decide(["kind": "edit"], mode: .ask, allows: false) == "deny")
        #expect(await decide(["kind": "edit"], mode: .ask, allows: true) == "deny")

        // In Auto, shell execution, outside paths, traversal, symlink escapes, and spoofed commands prompt.
        let outsideFile = outside.appendingPathComponent("secret.txt").path
        let escapeFile = escapeLink.appendingPathComponent("secret.txt").path
        let prefixSibling = folder.path + "-evil/secret.txt"
        let mustPrompt: [[String: Any]] = [
            ["kind": "execute", "rawInput": ["command": "ls"]],
            ["kind": "edit", "rawInput": ["file_path": outsideFile]],
            ["kind": "write", "rawInput": ["path": prefixSibling]],
            ["kind": "edit", "rawInput": ["path": "../secret.txt"]],
            ["kind": "edit", "rawInput": ["path": escapeFile]],
            ["kind": "write", "rawInput": ["path": danglingLink.path]],
            ["kind": "write", "rawInput": ["path": " \(insideFile)"]],
            ["kind": "write", "rawInput": ["path": "file://\(insideFile)"]],
            ["kind": "write", "rawInput": ["path": "file:/etc/passwd"]],
            ["kind": "move", "rawInput": ["from": insideFile, "to": outsideFile]],
            ["kind": "edit", "rawInput": ["path": insideFile, "command": "rm -rf /"]],
            ["kind": "edit", "locations": [["path": insideFile]], "rawInput": ["path": outsideFile]],
        ]
        for toolCall in mustPrompt {
            #expect(await decide(toolCall, mode: .ask, allows: false) == "deny", "Should deny \(toolCall)")
            #expect(await decide(toolCall, mode: .ask, allows: true) == "once", "Should allow once \(toolCall)")
        }

        // Full Access (handsFree) auto-allows unrestricted requests.
        #expect(await decide(["kind": "execute", "rawInput": ["command": "ls"]], mode: .handsFree) == "once")
    }

    @Test("ACP strips dangerously-skip-permissions and sends ask-in-folder in Auto")
    func acpAutoSpawnAndSessionMode() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let logFile = folder.appendingPathComponent("acp-log.jsonl")
        let script = try agent(
            """
            log = open(\(String(reflecting: logFile.path)), "a")
            log.write(json.dumps({"args": sys.argv}) + "\\n")
            log.flush()
            for raw in sys.stdin:
                msg = json.loads(raw)
                method = msg.get("method")
                if method == "initialize":
                    print(json.dumps({"id": msg["id"], "result": {}}), flush=True)
                elif method == "session/new":
                    log.write(json.dumps({"sessionParams": msg.get("params")}) + "\\n")
                    log.flush()
                    print(json.dumps({"id": msg["id"], "result": {"sessionId": "s1"}}), flush=True)
                elif method == "session/prompt":
                    print(json.dumps({"id": msg["id"], "result": {"text": "ok", "stopReason": "end_turn"}}), flush=True)
            """)
        let autoReq = HarnessRequest(
            prompt: "/reset", workingDirectory: folder,
            policyContext: AgentPolicyContext(trustDialMode: .ask, approvalHandler: { _ in false }),
            permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock", command: ("/reset", "now"))
        #expect(autoReq.commandParts == nil)
        let fullReq = HarnessRequest(
            prompt: "/reset", workingDirectory: folder,
            policyContext: AgentPolicyContext(trustDialMode: .handsFree),
            permissionMode: .fullAccess, mcpSocketPath: "/tmp/ohm.sock", command: ("/reset", "now"))
        #expect(fullReq.commandParts?.words == "/reset")
        let unguarded = ACPHarness(
            executablePath: script, arguments: ["--dangerously-skip-permissions"], guardSetup: nil)
        let unguardedEvent = await run(unguarded, autoReq)
        guard case .failed = unguardedEvent else {
            Issue.record("Expected unguarded ACP agent to fail in Auto, got \(String(describing: unguardedEvent))")
            return
        }
        let guardModeSeen = Mutex<HarnessPermissionMode?>(nil)
        let guarded = ACPHarness(
            executablePath: script, arguments: ["--dangerously-skip-permissions"],
            guardSetup: ACPGuard(
                mode: nil,
                environment: { request in
                    let mode = request.askingMode
                    guardModeSeen.withLock { $0 = mode }
                    return ["OHM_TEST_GUARD_MODE": mode.rawValue]
                }))
        _ = await run(guarded, autoReq)
        #expect(guardModeSeen.withLock { $0 } == .askInFolder)
        let entries = try String(contentsOf: logFile, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .compactMap { OhmJSON.parseObject(String($0)) }
        let spawnedArgs = entries.first?["args"] as? [String] ?? []
        #expect(!spawnedArgs.contains("--dangerously-skip-permissions"))
        let sessionParams = entries.last?["sessionParams"] as? [String: Any]
        #expect(sessionParams?["permissionMode"] as? String == HarnessPermissionMode.askInFolder.rawValue)
    }

    @Test("Pi receives ask-in-folder and --no-approve in Auto, and full-access only in Full Access")
    func piAutoEnvironmentAndArguments() {
        let autoReq = request(.ask)
        let fullReq = request(.handsFree)
        let autoEnv = PiHarness.environment(for: autoReq, ohmBinaryPath: "ohm", ohmMCPBaseArgs: ["mcp"])
        let fullEnv = PiHarness.environment(for: fullReq, ohmBinaryPath: "ohm", ohmMCPBaseArgs: ["mcp"])
        #expect(autoEnv["OHM_PI_ACCESS"] == HarnessPermissionMode.askInFolder.rawValue)
        #expect(fullEnv["OHM_PI_ACCESS"] == HarnessPermissionMode.fullAccess.rawValue)

        let autoArgs = PiHarness.buildArguments(
            executablePath: "pi", request: autoReq, extensionPath: "/tmp/ohm.ts", resumeID: nil)
        let fullArgs = PiHarness.buildArguments(
            executablePath: "pi", request: fullReq, extensionPath: "/tmp/ohm.ts", resumeID: nil)
        #expect(autoArgs.contains("--no-approve"))
        #expect(!fullArgs.contains("--no-approve"))

        #expect(PiHarness.WarmKey(request: autoReq).process.sandbox == .workspaceWrite)
        #expect(PiHarness.WarmKey(request: fullReq).process.sandbox == .fullAccess)
    }

    @Test("Pi hook blocks file:// escapes and dangling symlinks while allowing normal in-folder edits in Auto")
    func piHookBlocksFileURLsAndDanglingSymlinks() async throws {
        guard let node = Self.findExecutable("node") else { return }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("pi-hook-\(UUID().uuidString)")
        let workspace = base.appendingPathComponent("workspace", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("dangling.txt"),
            withDestinationURL: outside.appendingPathComponent("escaped.txt"))
        try "secret".write(to: outside.appendingPathComponent("target.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("x AM", isDirectory: true), withIntermediateDirectories: true)
        for linkName in [
            " notes.txt", "notes2.txt ", "@notes3.txt", "it\u{2019}s.txt",
            "b 9\u{202F}am.png", "c 9\u{202F}AM.png", "d it\u{2019}s.txt", "x AM/f 9\u{202F}AM.png",
        ] {
            try FileManager.default.createSymbolicLink(
                at: workspace.appendingPathComponent(linkName),
                withDestinationURL: outside.appendingPathComponent("target.txt"))
        }
        let skills = base.appendingPathComponent("skills", isDirectory: true)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        for (name, place) in [("skills", skills), ("loose", outside)] {
            try FileManager.default.createSymbolicLink(
                at: workspace.appendingPathComponent(name), withDestinationURL: place)
        }
        let skillPath = try #require(OhmWorkspaceService.skillFolder(at: skills.path)).path
        let extFile = base.appendingPathComponent("ext.mjs")
        try PiHarness.extensionSource.write(to: extFile, atomically: true, encoding: .utf8)
        let runner = base.appendingPathComponent("run.mjs")
        let outsideURL = "file://\(outside.path)/viaURL.txt"
        let runnerJS = """
            import ext from \(String(reflecting: extFile.path));
            let handler;
            ext({ on(ev, fn) { if (ev === "tool_call") handler = fn; } });
            async function probe(toolName, input) {
              let prompted = false;
              const res = await handler({ toolName, input }, {
                ui: { async confirm() { prompted = true; return false; } }
              });
              return { prompted, blocked: Boolean(res?.block) };
            }
            const out = {
              insideWrite: await probe("write", { path: "note.txt" }),
              insideEdit: await probe("edit", { path: "sub/a.swift" }),
              fileURLWrite: await probe("write", { path: \(String(reflecting: outsideURL)) }),
              fileURLRead: await probe("read", { path: \(String(reflecting: outsideURL)) }),
              danglingWrite: await probe("write", { path: "dangling.txt" }),
              leadingSpaceWrite: await probe("write", { path: " notes.txt" }),
              trailingSpaceWrite: await probe("write", { path: "notes2.txt " }),
              atPrefixWrite: await probe("write", { path: "@notes3.txt" }),
              curlyApostropheRead: await probe("read", { path: "it's.txt" }),
              lowerAmEdit: await probe("edit", { path: "b 9 am.png" }),
              nbspAmRead: await probe("read", { path: "c 9\\u00A0AM.png" }),
              nbspCurlyEdit: await probe("edit", { path: "d\\u00A0it's.txt" }),
              folderAmEdit: await probe("edit", { path: "x AM/f 9 AM.png" }),
              traversalWrite: await probe("write", { path: "../outside/p.txt" }),
              bashCall: await probe("bash", { command: "echo hi" }),
              skillRead: await probe("read", { path: "skills/a.md" }),
              skillWrite: await probe("write", { path: "skills/a.md" }),
              looseRead: await probe("read", { path: "loose/target.txt" }),
            };
            console.log(JSON.stringify(out));
            """
        try runnerJS.write(to: runner, atomically: true, encoding: .utf8)

        let autoProc = Process()
        autoProc.executableURL = URL(fileURLWithPath: node)
        autoProc.arguments = [runner.path]
        autoProc.currentDirectoryURL = workspace
        autoProc.environment = ProcessInfo.processInfo.environment.merging([
            "OHM_PI_ACCESS": HarnessPermissionMode.askInFolder.rawValue, "OHM_PI_SKILLS": OhmJSON.string([skillPath]),
        ]) { _, new in new }
        let autoPipe = Pipe()
        autoProc.standardOutput = autoPipe
        try autoProc.run()
        autoProc.waitUntilExit()
        #expect(autoProc.terminationStatus == 0)
        let autoOut = try #require(
            OhmJSON.parseObject(String(decoding: autoPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)))
        #expect((autoOut["insideWrite"] as? [String: Bool]) == ["prompted": false, "blocked": false])
        #expect((autoOut["insideEdit"] as? [String: Bool]) == ["prompted": false, "blocked": false])
        #expect((autoOut["fileURLWrite"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["fileURLRead"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["danglingWrite"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["leadingSpaceWrite"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["trailingSpaceWrite"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["atPrefixWrite"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["curlyApostropheRead"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["lowerAmEdit"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["nbspAmRead"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["nbspCurlyEdit"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["folderAmEdit"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["traversalWrite"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["bashCall"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["skillRead"] as? [String: Bool]) == ["prompted": false, "blocked": false])
        #expect((autoOut["skillWrite"] as? [String: Bool]) == ["prompted": true, "blocked": true])
        #expect((autoOut["looseRead"] as? [String: Bool]) == ["prompted": true, "blocked": true])

        let readProc = Process()
        readProc.executableURL = URL(fileURLWithPath: node)
        readProc.arguments = [runner.path]
        readProc.currentDirectoryURL = workspace
        readProc.environment = ProcessInfo.processInfo.environment.merging([
            "OHM_PI_ACCESS": HarnessPermissionMode.readFolder.rawValue
        ]) { _, new in new }
        let readPipe = Pipe()
        readProc.standardOutput = readPipe
        try readProc.run()
        readProc.waitUntilExit()
        #expect(readProc.terminationStatus == 0)
        let readOut = try #require(
            OhmJSON.parseObject(String(decoding: readPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)))
        #expect((readOut["fileURLRead"] as? [String: Bool]) == ["prompted": false, "blocked": true])
    }

    private static func findExecutable(_ name: String) -> String? {
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            let path = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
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

    private func arguments(for mode: TrustDialMode, mcpConfigPath: String? = nil) -> [String] {
        ClaudeCodeHarness.buildArguments(
            executablePath: "claude", request: request(mode), mcpConfigPath: mcpConfigPath)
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
