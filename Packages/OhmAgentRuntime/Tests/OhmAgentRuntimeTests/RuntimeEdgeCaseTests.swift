import Darwin
import Foundation
import JavaScriptCore
import OhmPageProbe
import Synchronization
import Testing

@testable import OhmAgentRuntime

private func terminalEvents(_ events: [HarnessEvent]) -> [HarnessEvent] {
    events.filter {
        switch $0 {
        case .completed, .failed: true
        default: false
        }
    }
}

@Suite("Runtime edge cases: failed turns, process groups, MCP bridge exits", .serialized)
struct RuntimeEdgeCaseTests {
    @Test("Claude: a dead --resume ID fails the turn (verbatim CLI output) so the caller stops resuming it")
    func claudeDeadResumeFails() async throws {
        // `claude -p --output-format stream-json --verbose --resume <unknown>` (2.1.x), trimmed; it exits 1.
        let events = try await runFakeCLI([
            "No conversation found with session ID: 0b0b0b0b-0000-4000-8000-000000000000",
            #"{"type":"result","subtype":"error_during_execution","is_error":true,"num_turns":0,"total_cost_usd":0,"usage":{"input_tokens":0,"output_tokens":0},"errors":["No conversation found with session ID: 0b0b0b0b-0000-4000-8000-000000000000"]}"#,
        ]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(
            terminalEvents(events) == [
                .failed(message: "No conversation found with session ID: 0b0b0b0b-0000-4000-8000-000000000000")
            ])
        #expect(events.contains(.usage([.inputTokens: 0, .outputTokens: 0, .costMicros: 0])))
    }

    @Test("Claude: an is_error result's text is the failure, never streamed as the answer")
    func claudeErrorResultIsNotAnAnswer() async throws {
        let events = try await runFakeCLI([
            #"{"type":"result","subtype":"success","is_error":true,"result":"API Error: 529 overloaded","total_cost_usd":0.001,"usage":{"input_tokens":5,"output_tokens":0}}"#
        ]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(!events.contains { if case .textDelta = $0 { true } else { false } })
        #expect(events.last == .failed(message: "API Error: 529 overloaded"))
        #expect(terminalEvents(events).count == 1)

        let limit = try await runFakeCLI([#"{"type":"result","subtype":"error_max_turns","is_error":true}"#]) {
            ClaudeCodeHarness(executablePath: $0)
        }
        let limitTerminal = terminalEvents(limit)
        #expect(limitTerminal.count == 1)
        if case .failed(let message) = limitTerminal.first {
            #expect(!message.isEmpty)
            #expect(!message.contains("error_max_turns"))
        } else {
            Issue.record("Expected .failed for error_max_turns, got \(limitTerminal)")
        }
    }

    @Test("Claude: exiting without a result fails with the last stderr line instead of completing empty")
    func claudeExitWithoutResultFails() async throws {
        let events = try await runFakeCLI(["Error: connection reset"]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(terminalEvents(events) == [.failed(message: "Error: connection reset")])
    }

    @Test("Claude: auth and /login errors rewrite to a friendly sign-in message")
    func claudeAuthErrorsRewriteCleanly() async throws {
        for raw in [
            "Invalid API key · Please run /login",
            "Not logged in · Please run /login",
            "Error: Invalid API key",
            #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#,
            "invalid x-api-key",
        ] {
            let formatted = ClaudeCodeHarness.formatErrorMessage(raw)
            #expect(formatted.contains("claude auth login"))
            #expect(formatted.contains("Settings → Providers"))
            #expect(!formatted.contains("/login"))
        }
        #expect(ClaudeCodeHarness.formatErrorMessage("API Error: 529 overloaded") == "API Error: 529 overloaded")

        let events = try await runFakeCLI(["Not logged in · Please run /login"]) {
            ClaudeCodeHarness(executablePath: $0)
        }
        #expect(
            terminalEvents(events) == [
                .failed(message: "Sign in to Claude Code with `claude auth login` or check Settings → Providers.")
            ])
    }

    @Test("Codex: app-server handshake error surfaces directly instead of falling back to exec")
    func codexAppServerHandshakeFailureDoesNotFallback() async throws {
        let dir = try MockAgentScript.tempDirectory(prefix: "ohm-codex-handshake")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("calls.log")
        let script = try MockAgentScript.writePython(
            "mock-codex-auth-fail.py", in: dir,
            body: """
                with open(\(String(reflecting: logURL.path)), "a") as f:
                    f.write(" ".join(sys.argv[1:]) + "\\n")
                if "features" in sys.argv:
                    sys.exit(1)
                if "exec" in sys.argv:
                    sys.stdout.write(json.dumps({"type": "item.completed", "item": {"id": "i1", "type": "agent_message", "text": "unexpected exec fallback"}}) + "\\n")
                    sys.stdout.write(json.dumps({"type": "turn.completed"}) + "\\n")
                    sys.stdout.flush()
                    sys.exit(0)
                for raw in sys.stdin:
                    msg = json.loads(raw)
                    if msg.get("method") == "initialize":
                        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "error": {"code": -32000, "message": "Not logged in"}}) + "\\n")
                        sys.stdout.flush()
                        sys.exit(1)
                """)

        let policy = AgentPolicyContext(
            isPrivateSpace: false,
            trustDialMode: .ask,
            approvalHandler: { @Sendable _ in false }
        )
        let harness = CodexHarness(executablePath: script.path, mode: .appServer, idleTimeoutSeconds: 10.0)
        var events: [HarnessEvent] = []
        for await event in await harness.start(request: HarnessRequest(prompt: "hi", policyContext: policy)) {
            events.append(event)
        }
        await harness.stop()

        #expect(
            terminalEvents(events) == [
                .failed(message: "Sign in to Codex with `codex login` or check Settings → Providers.")
            ])
        let logged = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        #expect(!logged.contains("exec"))

        let mcp401 =
            "codex app-server exited before initialize response. stderr: MCP server 'linear' returned 401 Unauthorized"
        #expect(!CodexHarness.isAuthError(mcp401))
        #expect(CodexHarness.formatAppServerFailureMessage(mcp401) == mcp401)
        #expect(CodexHarness.isAuthError("Unauthorized"))
        #expect(
            CodexHarness.isAuthError("codex app-server exited before initialize response. stderr: Run `codex login`"))
    }

    @Test("Codex: unsupported app-server blocks approval-required turns and falls back when approvals are off")
    func codexUnsupportedAppServerRespectsApprovalPolicy() async throws {
        let dir = try MockAgentScript.tempDirectory(prefix: "ohm-codex-legacy")
        defer { try? FileManager.default.removeItem(at: dir) }

        let script = try MockAgentScript.writePython(
            "mock-codex-legacy.py", in: dir,
            body: """
                if "features" in sys.argv:
                    sys.exit(1)
                if "app-server" in sys.argv:
                    sys.stderr.write("error: unrecognized subcommand 'app-server'\\n")
                    sys.stderr.flush()
                    sys.exit(2)
                if "exec" in sys.argv:
                    sys.stdout.write(json.dumps({"type": "item.completed", "item": {"id": "i1", "type": "agent_message", "text": "legacy ok"}}) + "\\n")
                    sys.stdout.write(json.dumps({"type": "turn.completed"}) + "\\n")
                    sys.stdout.flush()
                    sys.exit(0)
                """)

        let harness = CodexHarness(executablePath: script.path, mode: .appServer, idleTimeoutSeconds: 10.0)
        let askPolicy = AgentPolicyContext(
            isPrivateSpace: false,
            trustDialMode: .ask,
            approvalHandler: { @Sendable _ in false }
        )
        var askEvents: [HarnessEvent] = []
        for await event in await harness.start(request: HarnessRequest(prompt: "hi", policyContext: askPolicy)) {
            askEvents.append(event)
        }
        #expect(terminalEvents(askEvents) == [.failed(message: CodexHarness.unsupportedApprovalsMessage)])

        let lookPolicy = AgentPolicyContext(isPrivateSpace: false, trustDialMode: .look, approvalHandler: nil)
        var lookEvents: [HarnessEvent] = []
        for await event in await harness.start(request: HarnessRequest(prompt: "hi", policyContext: lookPolicy)) {
            lookEvents.append(event)
        }
        await harness.stop()
        #expect(terminalEvents(lookEvents) == [.completed(finalText: "legacy ok")])

        // Older builds with `app-server` but no `--listen` flag also fall back when approvals are off.
        let listenScript = try MockAgentScript.writePython(
            "mock-codex-no-listen.py", in: dir,
            body: """
                if "features" in sys.argv:
                    sys.exit(1)
                if "app-server" in sys.argv:
                    sys.stderr.write("error: unexpected argument '--listen' found\\n")
                    sys.stderr.flush()
                    sys.exit(2)
                if "exec" in sys.argv:
                    sys.stdout.write(json.dumps({"type": "item.completed", "item": {"id": "i1", "type": "agent_message", "text": "no-listen ok"}}) + "\\n")
                    sys.stdout.write(json.dumps({"type": "turn.completed"}) + "\\n")
                    sys.stdout.flush()
                    sys.exit(0)
                """)

        let listenHarness = CodexHarness(executablePath: listenScript.path, mode: .appServer, idleTimeoutSeconds: 10.0)
        var listenEvents: [HarnessEvent] = []
        for await event in await listenHarness.start(request: HarnessRequest(prompt: "hi", policyContext: lookPolicy)) {
            listenEvents.append(event)
        }
        await listenHarness.stop()
        #expect(terminalEvents(listenEvents) == [.completed(finalText: "no-listen ok")])
    }

    @Test("Warm transport LRU selects oldest idle threads while sparing active and protected ones")
    func warmTransportLRUEvictionOrder() {
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let d = UUID()
        let e = UUID()
        let lastUsed: [UUID: UInt64] = [a: 1, b: 2, c: 3, d: 4, e: 5]

        #expect(
            SubprocessLifecycle.idleIDsToHibernate(
                lastUsed: lastUsed, activeIDs: [a], protectedIDs: [b], maxIdle: 2
            ) == [c]
        )
        #expect(
            SubprocessLifecycle.idleIDsToHibernate(
                lastUsed: lastUsed, activeIDs: [a, b], protectedIDs: [c], maxIdle: 2
            ).isEmpty
        )
        #expect(
            SubprocessLifecycle.idleIDsToHibernate(
                lastUsed: lastUsed, activeIDs: [], protectedIDs: [e], maxIdle: 2
            ) == [a, b]
        )
        #expect(
            SubprocessLifecycle.idleIDsToHibernate(
                lastUsed: lastUsed, activeIDs: [d], protectedIDs: [e], maxIdle: 0
            ) == [a, b, c]
        )
    }

    @Test("Codex: turn.failed after partial text ends the turn once, with no trailing completion")
    func codexTurnFailedIsTerminal() async throws {
        let events = try await runFakeCLI([
            #"{"type":"thread.started","thread_id":"t1"}"#,
            #"{"type":"item.completed","item":{"id":"i0","type":"agent_message","text":"Partial"}}"#,
            #"{"type":"turn.failed","error":{"message":"stream disconnected before completion"}}"#,
        ]) { CodexHarness(executablePath: $0) }
        #expect(terminalEvents(events) == [.failed(message: "stream disconnected before completion")])
    }

    @Test("A program started from a thread that blocks signals still hears that its own children ended")
    func spawnedProgramsHearTheirChildrenEnd() throws {
        // Swift's worker threads block SIGCHLD. A program that inherited that would wait forever on what it ran.
        var childEnded = sigset_t()
        var before = sigset_t()
        sigemptyset(&childEnded)
        sigaddset(&childEnded, SIGCHLD)
        pthread_sigmask(SIG_BLOCK, &childEnded, &before)
        defer { pthread_sigmask(SIG_SETMASK, &before, nil) }
        let child = try SubprocessLifecycle.spawnChild(
            arguments: [
                "/usr/bin/perl", "-MPOSIX", "-e",
                "my $now = POSIX::SigSet->new; sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $now);"
                    + "print $now->ismember(SIGCHLD) ? qq(blocked\n) : qq(open\n)",
            ],
            environment: [:],
            workingDirectory: nil
        ).get()
        defer {
            close(child.stdout)
            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
        }
        let output = try FileHandle(fileDescriptor: child.stdout, closeOnDealloc: false).readToEnd()
        #expect(output == Data("open\n".utf8))
    }

    @Test("Codex plugins that stand in for Ohm's own tools are off in its chats, and the others stay")
    func rivalCodexPluginsAreOff() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let served = home.appendingPathComponent("plugins/cache/shop/mailer/1.0")
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: served.appendingPathComponent(".mcp.json"))
        try """
        [plugins."unified-computer-use@openai-bundled"]
        enabled = true

        [plugins."browser@openai-bundled"]
        enabled = true
        [plugins."pdf@openai-primary-runtime"]
        enabled = true
        [plugins."mailer@shop"]
        [plugins."mailer@shop".mcp_servers.mail]
        """.write(to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

        #expect(
            CodexHarness.rivalPlugins(codexHome: home)
                == ["unified-computer-use@openai-bundled", "browser@openai-bundled", "mailer@shop"])
    }

    @Test("isRunning after leader exit leaves the zombie unreaped so terminateProcessGroup kills grandchildren")
    func isRunningPreservesProcessGroupCleanupAfterLeaderExit() async throws {
        let child = try SubprocessLifecycle.spawnChild(
            arguments: ["/bin/sh", "-c", "(trap '' TERM; exec sleep 30) & echo $!"],
            environment: [:],
            workingDirectory: nil
        ).get()
        defer { close(child.stdout) }
        var lines = LineBuffer()
        let first = await lines.next(from: child.stdout, clock: ActivityClock())
        let line = try #require(first)
        let grandchild = try #require(pid_t(String(decoding: line, as: UTF8.self)))
        defer { kill(grandchild, SIGKILL) }
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(child.pid), &info, WEXITED | WNOWAIT) == 0, "leader exited, not yet reaped")

        #expect(!SubprocessLifecycle.isRunning(child.pid))
        SubprocessLifecycle.terminateProcessGroup(pid: child.pid)

        let deadline = ContinuousClock.now + .seconds(5)
        while kill(grandchild, 0) == 0, ContinuousClock.now < deadline { usleep(10_000) }
        #expect(kill(grandchild, 0) != 0, "grandchild \(grandchild) survived after isRunning probed exited leader")
        #expect(waitpid(child.pid, nil, WNOHANG) == -1, "leader was reaped")
    }

    @Test("ohm mcp outlives Ohm hanging up: the call gets a tool error, and the next call reconnects")
    func bridgeSurvivesOhmRestart() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-hup-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let socket = dir.appendingPathComponent("mcp.sock")
        let server = OhmUnixMCPServer(socketURL: socket, dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()))
        try await server.start()
        let nonce = await server.sessionNonce
        let bridge = StdioHarness(options: .init(socketPath: socket.path, nonce: nonce))
        func call(_ id: Int) async throws -> [String: Any] {
            let reply = try await bridge.request(
                id, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
            #expect(reply["id"] as? Int == id)
            return try #require(reply["result"] as? [String: Any])
        }

        #expect(try await call(1)["isError"] as? Bool == false)
        await server.stop()  // stdin stays open: the MCP client is still mid-session.
        let down = try await call(2)
        #expect(down["isError"] as? Bool == true)
        let text = ((down["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        // Either the reconnect finds no socket or the reply notices the hang-up first; both say what happened.
        #expect(text == OhmSocketClientError.notRunning.description || text.hasPrefix("Ohm closed the connection"))

        let restarted = OhmUnixMCPServer(
            socketURL: socket, dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), sessionNonce: nonce)
        try await restarted.start()
        defer { Task { await restarted.stop() } }
        #expect(try await call(3)["isError"] as? Bool == false)
        #expect(await bridge.finish() == 0)
    }

    @Test("ohm mcp answers a tool error when the socket closes before the auth reply, and keeps serving")
    func bridgeReportsMissingAuthReply() async throws {
        let path = "/tmp/ohm-noauth-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(path) }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(listener) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, byte) in path.utf8.enumerated() { buf[i] = byte }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bound == 0 && listen(listener, 1) == 0)
        Thread.detachNewThread {  // Reads the auth request, then hangs up without answering.
            let client = accept(listener, nil, nil)
            var request = [UInt8](repeating: 0, count: 4096)
            _ = read(client, &request, request.count)
            close(client)
        }

        let bridge = StdioHarness(options: .init(socketPath: path, nonce: "stale"))
        let reply = try await bridge.request(4, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        #expect(
            ((result["content"] as? [[String: Any]])?.first?["text"] as? String)
                == OhmSocketClientError.noResponse.description)

        // Still alive: setup requests keep working locally.
        #expect(try await bridge.request(5, "ping")["result"] != nil)
        #expect(await bridge.finish() == 0)
    }
}

@Suite("OhmJSREPL locator text and timeout diagnostics")
struct OhmJSREPLTextAndTimeoutTests {
    @Test("locator(ref).textContent()/innerText() return the element's clean text, never raw snapshot markup")
    func locatorTextIsClean() async throws {
        let bridge = MockBrowserBridge()
        /// Reads `locator(ref).textContent()` when the scoped snapshot comes back as `tree`. A fresh REPL per read
        /// keeps identical snapshot calls clear of the dispatcher's loop breaker.
        func text(_ tree: String?, _ ref: String = "e3", method: String = "textContent") async throws -> String {
            await bridge.setSnapshotTree(tree)
            let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
            let value = try await repl.evaluate(
                "await attachActiveBrowserTab(); await page.locator('\(ref)').\(method)()"
            ).valueJSON
            return try #require(
                try JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed) as? String)
        }

        // A live `ref` scope returns only the element's subtree.
        #expect(try await text(#"[e1] button "Submit order""#) == "Submit order")
        #expect(try await text(#"[e1] button "Say \"hi\"" required"#) == #"Say "hi""#)
        #expect(try await text("[e1] textbox \"Notes\" required") == "Notes")
        #expect(try await text("[e1] textbox value=\"line one\nline two\" richtext") == "line one\nline two")
        #expect(try await text(#"[e1] checkbox unchecked value="opt-in" href="x""#) == "opt-in")
        #expect(try await text("[e1] link Learn more expanded") == "Learn more")
        #expect(try await text("[e1] checkbox unchecked required") == "")
        // A container reads as all of its text; hints and the truncation footer drop out.
        let container =
            "# summary\nstatus \"Saved\"\n[e1] heading \"Order\"\n[e2] button \"Pay now\" disabled\n"
            + "paragraph#total \"Total: $5\"\n# busy div: still loading\n... [truncated; narrow with rootRef or use browser_read]"
        #expect(try await text(container) == "Saved\nOrder\nPay now\nTotal: $5")
        #expect(try await text("") == "")
        // The mock scopes a full tree to the `[ref]` line, like the probe (the default tree has e1 and e2).
        #expect(try await text("[e2] button \"Other\"\n[e3] button \"Pick me\"\nparagraph \"Below\"") == "Pick me")
        #expect(try await text(nil, "e2", method: "innerText") == "Checkout")
        #expect(await bridge.lastSnapshotRootRef == "e2")
    }

    @Test("A timeout keeps the logs so far, names the tool call it was stuck on, and never cuts off an approval")
    func timeoutKeepsLogsAndPendingContext() async throws {
        let bridge = MockBrowserBridge()
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 0.5)
        // Long enough for a busy Mac to reach the approval, which then outlasts it.
        let patient = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 2)
        let slowAnswer = AgentPolicyContext(
            trustDialMode: .ask,
            approvalHandler: { _ in
                try? await Task.sleep(for: .seconds(3))
                return false
            })
        let error = await #expect(throws: OhmJSREPLError.self) {
            _ = try await patient.evaluate(
                """
                await attachActiveBrowserTab();
                console.log('step 1: attached');
                console.log('step 2: opening checkout');
                await navigate('https://shop.example/checkout');
                console.log('never printed');
                """, context: slowAnswer)
        }
        let message = "\(try #require(error))"
        #expect(!message.contains("Timed out"), "\(message)")
        #expect(message.contains("declined"), "\(message)")
        #expect(message.contains("step 1: attached\nstep 2: opening checkout"), "\(message)")
        #expect(!message.contains("never printed"))

        // A slow tool call is named; a flood of logs keeps only the latest ones.
        await bridge.setIODelay(.seconds(3))
        let slow = await #expect(throws: OhmJSREPLError.self) {
            _ = try await repl.evaluate(
                """
                for (let i = 0; i < 5000; i++) console.log('line ' + i + ' ' + 'x'.repeat(40));
                await openBackgroundTab('https://slow.example.com/');
                """)
        }
        let slowMessage = "\(try #require(slow))"
        #expect(slowMessage.contains("browser_open"), "\(slowMessage)")
        #expect(!slowMessage.contains("waiting for approval"), "\(slowMessage)")
        #expect(slowMessage.contains("line 4999 "), "\(slowMessage)")
        #expect(!slowMessage.contains("line 0 "), "\(slowMessage)")
        #expect(slowMessage.count < 3_000, "\(slowMessage.count)")

        // A synchronous runaway loop still reports its logs.
        let loop = await #expect(throws: OhmJSREPLError.self) {
            _ = try await repl.evaluate("console.log('before loop'); while (true) {}")
        }
        #expect("\(try #require(loop))".contains("before loop"))
    }
}

@Suite("OhmJSREPL error text and context-layer snapshot cut")
struct ReplErrorTextAndContextCutTests {
    @Test(
        "Script errors keep console output, a thrown 'terminated' is not a timeout, and labeled cases keep their name")
    func errorsKeepLogsAndNames() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        let thrown = await #expect(throws: OhmJSREPLError.self) {
            _ = try await repl.evaluate("console.log('parsed 3 rows'); throw new Error('Upload terminated by server')")
        }
        #expect(
            "\(try #require(thrown))"
                == "Error: Upload terminated by server\nconsole output before the error:\nparsed 3 rows")
        let rejected = await #expect(throws: OhmJSREPLError.self) {
            _ = try await repl.evaluate("console.log('before'); await Promise.reject(new Error('nope'))")
        }
        #expect("\(try #require(rejected))".hasSuffix("console output before the error:\nbefore"))

        #expect(
            OhmSocketClient.plainMessage(#"loopBreakerTripped(tool: "browser_snapshot", consecutiveCount: 3)"#)
                == #"loopBreakerTripped(tool: "browser_snapshot", consecutiveCount: 3)"#)
        #expect(OhmSocketClient.plainMessage(#"outer(invalidArguments("Say \"hi\""))"#) == #"Say "hi""#)
        #expect(OhmSocketClient.plainMessage("privateSpaceReadBlocked") == "privateSpaceReadBlocked")
    }
}

@Suite("OhmJSREPL top-level await preparation")
struct OhmJSREPLTopLevelAwaitTests {
    @Test("Executes await (async () => ...)(), await (async function() ...)(), and mixed top-level await forms")
    func executesAsyncIIFEAndMixedForms() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)

        let arrow = try await repl.evaluate(
            """
            await (async () => {
              const a = await Promise.resolve(20);
              return a + 22;
            })()
            """)
        #expect(arrow.valueJSON == "42")

        let fnExpr = try await repl.evaluate(
            """
            await (async function() {
              const label = await Promise.resolve('ok');
              return { label, n: 7 };
            })();
            """)
        #expect(fnExpr.valueJSON == #"{"label":"ok","n":7}"#)

        let bound = try await repl.evaluate(
            """
            const total = await (async () => 10)() + await (Promise.resolve(5));
            total
            """)
        #expect(bound.valueJSON == "15")
        #expect(try await repl.evaluate("total").valueJSON == "15")

        let withReturn = try await repl.evaluate(
            """
            const doubled = await (async () => total * 2)();
            return doubled;
            """)
        #expect(withReturn.valueJSON == "30")

        let templated = try await repl.evaluate("`sum=${await (async () => 3 + 4)()}`")
        #expect(templated.valueJSON == #""sum=7""#)

        let afterSyncArrow = try await repl.evaluate(
            """
            const helper = async () => await (Promise.resolve(9))
            await (helper())
            """)
        #expect(afterSyncArrow.valueJSON == "9")
    }

    @Test("An async script returns the entire last expression when its closing delimiter follows a line or statement")
    func returnsCompleteExpression() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        let mapped = try await repl.evaluate(
            """
            const r = await Promise.resolve([3, 4])
            r.map(
              (x) => x + 1
            )
            """)
        #expect(mapped.valueJSON == "[4,5]")
        let object = try await repl.evaluate(
            """
            const n = await Promise.resolve(5)
            const obj = {
              value: n
            }
            """)
        #expect(object.valueJSON == #"{"value":5}"#)
        let arrow = try await repl.evaluate("await Promise.resolve(1); const h = () => { return 1; }")
        let saved = try await repl.evaluate("h")
        #expect(arrow.valueJSON == saved.valueJSON)
        #expect(try await repl.evaluate("h()").valueJSON == "1")
    }

    @Test("A regex after a function declaration leaves the next binding available to later scripts")
    func regexAfterDeclaration() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        _ = try await repl.evaluate(
            #"""
            function q(s) { return s }
            /["]/.test('"')
            const z = 5
            z
            """#)
        #expect(try await repl.evaluate("globalThis.z").valueJSON == "5")
    }

    @Test("A block on the line after a call can await at top level")
    func awaitsInsideStandaloneBlock() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        let answer = try await repl.evaluate(
            """
            const f = () => 0
            const g = async (x) => x + 1
            f()
            { await (g(1)) }
            42
            """)
        #expect(answer.valueJSON == "42")
    }

    @Test("Only outer declarations persist across regex, template, and comment boundaries")
    func preservesNestedLexicalBoundaries() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        let answer = try await repl.evaluate(
            #"""
            /* comment; */ const pattern = /[;\/)]/g;
            const label = `🌐 ${`inner; ${await (Promise.resolve("ok"))}`}
            const hidden = 0;`;
            const helper = async () => { let secret = 2; return await (secret); };
            // const ignored = 1;
            await (helper()) + 12 / 3 + pattern.test(";")
            """#)
        #expect(answer.valueJSON == "7")
        let state = try await repl.evaluate(
            "[label.includes('inner; ok'), typeof hidden, typeof secret, typeof ignored]")
        #expect(state.valueJSON == #"[true,"undefined","undefined","undefined"]"#)
    }

    @Test("Does not wrap strings, comments, regexes, property names, or nested async functions mentioning await")
    func doesNotMisfireOnNonAwaitUses() async throws {
        let ctx = JSContext()!
        let syncScripts = [
            #"const s = "await (async () => 1)()"; s"#,
            "const s = 'await (async function() { return 1; })()'; s",
            "const s = `await (async () => 1)()`; s",
            "// await (async () => 1)()\n42",
            "/* await (async () => 1)() */ 42",
            "const re = /await \\(/; re.test('await (')",
            #"if (true) {} /await (1)/.test("x"); 42"#,
            "const obj = { await: (n) => n + 1 }; obj.await(4)",
            "const obj = { await(n) { return n + 2; } }; obj.await(4)",
            "const fn = async () => await (Promise.resolve(1)); typeof fn",
            "const fn = async function() { return await (Promise.resolve(1)); }; typeof fn",
            "async function foo()\n{ return await (1); }\ntypeof foo",
            "const obj = { async m() { return await (Promise.resolve(1)); } }; typeof obj.m",
            #"const obj = { await(n = /[;)]/.test(")")) { return n; } }; obj.await()"#,
            "const nested = `${(async () => await (1))()}`; nested",
            "({ a: 1 })",
        ]
        for script in syncScripts {
            #expect(!REPLScript(script).hasTopLevelAwait, "\(script)")
            let prepared = OhmJSREPL.prepareScript(script, in: ctx)
            #expect(!prepared.hasPrefix("(async () => {"), "\(script) -> \(prepared)")
        }

        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        #expect(try await repl.evaluate("const obj = { await: (n) => n + 1 }; obj.await(4)").valueJSON == "5")
        #expect(try await repl.evaluate("const obj2 = { await(n) { return n + 2; } }; obj2.await(4)").valueJSON == "6")
        let fnType = try await repl.evaluate("const fn = async () => await (Promise.resolve(1)); typeof fn")
        #expect(fnType.valueJSON == #""function""#)
        #expect(try await repl.evaluate("const a = { a: 1 }; a").valueJSON == #"{"a":1}"#)
        #expect(try await repl.evaluate("{ a: 1 }").valueJSON == "1")
        #expect(try await repl.evaluate("// await (async () => 1)()\n42").valueJSON == "42")
        #expect(try await repl.evaluate(#"const awaitFn = (x) => x + 1; awaitFn(10)"#).valueJSON == "11")
        #expect(try await repl.evaluate("const await = (x) => x + 1; await(10)").valueJSON == "11")
    }

    @Test("prepareScript preserves unbraced loops, multi-line expressions, identifier prefixes, and bound await")
    func prepareScriptHandlesControlFlowAndMultilineExpressions() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)

        // Unbraced for-of loop with awaited body must not inject `return` into the loop body.
        _ = try await repl.evaluate(
            "globalThis.seen = []; for (const v of [1, 2, 3])\nawait (async () => seen.push(v))()")
        #expect(try await repl.evaluate("seen.join(',')").valueJSON == #""1,2,3""#)

        // Unbraced while and if/else with awaited bodies.
        _ = try await repl.evaluate(
            "globalThis.w = []; let i = 0; while (i < 3)\nawait (async () => w.push(i++))()")
        #expect(try await repl.evaluate("w.join(',')").valueJSON == #""0,1,2""#)
        _ = try await repl.evaluate(
            "globalThis.branch = ''; if (false)\nawait (async () => { branch = 'if'; })()\nelse\nawait (async () => { branch = 'else'; })()"
        )
        #expect(try await repl.evaluate("branch").valueJSON == #""else""#)

        // Braced loops followed by a trailing expression still return that expression.
        #expect(
            try await repl.evaluate(
                "globalThis.b = []; for (const v of [1, 2, 3]) { await (async () => b.push(v))(); }\nb.join(',')"
            ).valueJSON == #""1,2,3""#)
        #expect(
            try await repl.evaluate(
                "globalThis.b2 = []; for (const v of [4, 5]) { await (async () => b2.push(v))(); } b2.join(',')"
            ).valueJSON == #""4,5""#)

        // Multi-line call and binary expressions stay intact instead of splitting onto the continuation line.
        #expect(
            try await repl.evaluate(
                "globalThis.foo = x => x + 1; const q = await (async () => 41)()\nfoo\n(q)"
            ).valueJSON == "42")
        #expect(
            try await repl.evaluate("const base = await (async () => 41)()\nbase\n+ 1").valueJSON == "42")
        #expect(try await repl.evaluate("await (0)\n10\n- 3").valueJSON == "7")

        // Identifiers prefixed with `function` or `class` are returned as expressions, while declarations are not.
        #expect(
            try await repl.evaluate("const functionResult = 42; await (async () => 1)(); functionResult").valueJSON
                == "42")
        #expect(
            try await repl.evaluate("const classes = [1, 2]; await (async () => 1)(); classes.length").valueJSON
                == "2")
        #expect(
            try await repl.evaluate("await (async () => 1)();\nfunction declaredFn() { return 9; }").valueJSON
                == "null")

        // A previously bound synchronous `await` function stays synchronous on `await(1)`, while true `await` still works.
        let boundREPL = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        _ = try await boundREPL.evaluate("let await = x => x + 1")
        #expect(try await boundREPL.evaluate("await(1)").valueJSON == "2")
        let slept = try await boundREPL.evaluate("await sleep(1)")
        #expect(slept.valueJSON.contains("sleptMs"))

        // 1. Unclosed block comments must raise SyntaxError without executing or mutating state.
        let syntaxCtx = JSContext()!
        syntaxCtx.evaluateScript("globalThis.marker = 0")
        let badScript = OhmJSREPL.prepareScript("globalThis.marker = 1; await 1; 42 /*", in: syntaxCtx)
        syntaxCtx.exception = nil
        _ = syntaxCtx.evaluateScript(badScript)
        #expect(syntaxCtx.exception != nil)
        #expect(syntaxCtx.objectForKeyedSubscript("marker")?.toInt32() == 0)

        let simpleBad = OhmJSREPL.prepareScript("await 1; 42 /*", in: syntaxCtx)
        syntaxCtx.exception = nil
        _ = syntaxCtx.evaluateScript(simpleBad)
        #expect(syntaxCtx.exception != nil)

        // 2. Preparing `await(41)` must not invoke an `await` getter on globalThis; evaluating invokes it once.
        let getterCtx = JSContext()!
        getterCtx.evaluateScript(
            "globalThis.hits = 0; Object.defineProperty(globalThis, 'await', { get() { ++hits; return x => 1 + x; } });"
        )
        let getterPrepared = OhmJSREPL.prepareScript("await(41)", in: getterCtx)
        #expect(getterCtx.objectForKeyedSubscript("hits")?.toInt32() == 0)
        #expect(!getterPrepared.hasPrefix("(async () => {"))
        let getterResult = getterCtx.evaluateScript(getterPrepared)
        #expect(getterResult?.toInt32() == 42)
        #expect(getterCtx.objectForKeyedSubscript("hits")?.toInt32() == 1)

        // 3. Uninitialized lexical `let await; await = ...` stays synchronous in the next cell.
        let lexicalREPL = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()), timeoutSeconds: 5)
        _ = try await lexicalREPL.evaluate("let await; await = x => x + 1")
        #expect(try await lexicalREPL.evaluate("await(42)").valueJSON == "43")

        // 4. U+2028 (Line Separator) and U+2029 (Paragraph Separator) terminate `//` line comments.
        #expect(try await repl.evaluate("await 1; 2 // hi\u{2028}3").valueJSON == "3")
        #expect(try await repl.evaluate("await 1; 2 // hi\u{2029}3").valueJSON == "3")

        // 5. `typeof await + 1` binds `typeof await` first and stays synchronous, while `typeof await(x)` stays async.
        let typeofCtx = JSContext()!
        let typeofPrepared = OhmJSREPL.prepareScript("typeof await + 1", in: typeofCtx)
        #expect(!typeofPrepared.hasPrefix("(async () => {"))
        #expect(try await repl.evaluate("typeof await + 1").valueJSON == #""undefined1""#)
        #expect(try await repl.evaluate("typeof await (async () => 1)()").valueJSON == #""number""#)
    }
}

/// Answers like the live probe: a full snapshot mints generation 1, and a `rootRef` read stays in that generation
/// and returns only the scoped element's ref, under its original number.
private actor ScopedReadBridge: OhmBrowserBridge {
    let base = MockBrowserBridge()
    private let refs: [PageRef] = [
        (1, "textbox", "Name", false), (2, "textbox", "Email", false),
        (3, "button", "Apply Coupon", false), (5, "button", "Place order", true),
    ].map { index, role, name, submit in
        .test(
            index: index, role: role, name: name, tag: role == "button" ? "button" : "input",
            rect: CGRect(x: 10, y: 40 * Double(index), width: 120, height: 30),
            origin: "https://shop.example.com", isSubmitLike: submit)
    }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        await base.listTabs(includePrivate: includePrivate)
    }
    func activeTabID() async -> UUID? { await base.activeTabID() }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        try await base.openTab(url: url, background: background)
    }
    func closeTab(id: UUID) async -> Bool { await base.closeTab(id: id) }
    func focusTab(id: UUID) async -> Bool { await base.focusTab(id: id) }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool {
        await base.switchEngine(tabID: tabID, compatibility: compatibility)
    }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        let shown = rootRef.map { root in refs.filter { "e\($0.elementIndex)" == root } } ?? refs
        let tree = shown.map { "[e\($0.elementIndex)] \($0.role) \"\($0.name)\"" }.joined(separator: "\n")
        return AgentSnapshotResult(
            tree: tree, diff: "", generation: 1, url: "https://shop.example.com/cart", title: "Cart",
            refsCount: shown.count, refs: shown)
    }
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        try await base.readPage(tabID: tabID, options: options)
    }
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        try await base.act(
            tabID: tabID, ref: ref, action: action, text: text, clearFirst: clearFirst,
            expectedGeneration: expectedGeneration, place: place)
    }
    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        try await base.screenshot(tabID: tabID, annotated: annotated, fullPage: fullPage)
    }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        try await base.evaluateReadOnly(tabID: tabID, expression: expression)
    }
}

@Suite("Ref-scoped reads keep page refs; account buttons speak for themselves")
struct ScopedReadAndApprovalWordTests {
    @Test("locator('e3').textContent() then locator('e1').click() clicks the real e1, and Place order still asks")
    func textContentKeepsRefs() async throws {
        let bridge = ScopedReadBridge()
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
        let handsFree = AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: nil)
        let text = try await repl.evaluate(
            """
            await attachActiveBrowserTab();
            await snapshot();
            await page.locator('e3').textContent()
            """, context: handsFree)
        #expect(text.valueJSON == #""Apply Coupon""#)

        // The scoped read merged into the known refs instead of replacing them, so the checkout gate still sees
        // e5's "Place order" name (no action ran in between to refresh them).
        let error = await #expect(throws: OhmJSREPLError.self) {
            _ = try await repl.evaluate("await page.locator('e5').click()", context: handsFree)
        }
        if case .jsException(let message, _) = error {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected jsException for unapproved checkout action, got \(String(describing: error))")
        }
        #expect(await bridge.base.recordedActions.isEmpty)

        _ = try await repl.evaluate("await page.locator('e1').click()", context: handsFree)
        #expect(await bridge.base.recordedActions.map(\.ref) == ["g1-f0-e1"])
    }

    @Test("A button that grants access or deletes an account says so itself")
    func accountButtons() {
        for name in ["Authorize app", "Delete account", "deleteAccount", "Allow access", "Yes, delete my account"] {
            #expect(AgentToolDispatcher.grantsAccessOrDeletesAccount(targetName: name), "\(name)")
        }
        for name in ["Don't want a purchase", "Next step", "Email", "Confirm", "Display settings", "Order history"] {
            #expect(!AgentToolDispatcher.grantsAccessOrDeletesAccount(targetName: name), "\(name)")
        }
    }

    @Test("REPL setTimeout survives user sleep shadowing and clearTimeout cancels pending timers")
    func replSetTimeoutAndClearTimeout() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: ScopedReadBridge()), timeoutSeconds: 5)
        let context = AgentPolicyContext(trustDialMode: .handsFree, approvalHandler: nil)
        let first = try await repl.evaluate(
            """
            clearTimeout(999);
            const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
            let fired = [];
            const cancelled = setTimeout(() => fired.push('cancelled'), 40);
            clearTimeout(cancelled);
            setTimeout((label) => fired.push(label), 25, 'kept');
            await sleep(60);
            fired
            """, context: context)
        #expect(first.valueJSON == #"["kept"]"#)

        let second = try await repl.evaluate(
            """
            await new Promise((resolve) => setTimeout(() => resolve('ok'), 20))
            """, context: context)
        #expect(second.valueJSON == #""ok""#)
    }
}
