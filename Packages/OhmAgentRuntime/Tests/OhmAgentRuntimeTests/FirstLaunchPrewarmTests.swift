import Darwin
import Foundation
import Synchronization
import Testing
@testable import OhmAgentRuntime

private func collectEvents(_ stream: AsyncStream<HarnessEvent>) async -> [HarnessEvent] {
    var events: [HarnessEvent] = []
    for await event in stream { events.append(event) }
    return events
}

private func processIsGone(_ pid: pid_t) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
}

/// Scripted persistent Claude `--input-format stream-json --output-format stream-json` CLI for warm-reuse tests.
private struct ScriptedPersistentClaude {
    let directory: URL
    let script: URL
    let log: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-claude-warm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        script = directory.appendingPathComponent("claude")
        log = directory.appendingPathComponent("argv.json")
        try """
        #!/usr/bin/env python3
        import json, os, sys
        with open(\(String(reflecting: log.path)), "w") as f:
            json.dump(sys.argv[1:], f)
        if "--input-format" not in sys.argv:
            prompt = sys.argv[-1]
            print(json.dumps({"type": "system", "subtype": "init", "session_id": "cold-1"}), flush=True)
            print(json.dumps({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": f"cold:{os.getpid()}:{prompt}"}}}), flush=True)
            print(json.dumps({"type": "result", "result": f"cold:{os.getpid()}:{prompt}", "total_cost_usd": 0.001, "usage": {"input_tokens": 5, "output_tokens": 2}}), flush=True)
            sys.exit(0)
        turn = 0
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            turn += 1
            msg = json.loads(raw)
            content = msg["message"]["content"]
            print(json.dumps({"type": "system", "subtype": "init", "session_id": "warm-1"}), flush=True)
            reply = f"pid={os.getpid()} turn={turn} content={content}"
            print(json.dumps({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": reply}}}), flush=True)
            print(json.dumps({"type": "result", "result": reply, "total_cost_usd": 0.002 * turn, "usage": {"input_tokens": 10, "output_tokens": 4}}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// Scripted `codex app-server` / `exec` CLI verifying `initialize` -> `thread/start` -> `turn/start`,
/// commentary suppression, `mcpToolCall` lifecycle, and delta token usage.
private struct ScriptedCodexAppServer {
    let directory: URL
    let script: URL
    let log: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-codex-appserver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        script = directory.appendingPathComponent("codex")
        log = directory.appendingPathComponent("rpc.jsonl")
        try """
        #!/usr/bin/env python3
        import json, os, sys
        if len(sys.argv) > 1 and sys.argv[1] == "exec":
            print(json.dumps({"type": "thread.started", "thread_id": "exec-fallback-1"}), flush=True)
            print(json.dumps({"type": "item.completed", "item": {"id": "m1", "type": "agent_message", "text": f"exec-fallback:{os.getpid()}"}}), flush=True)
            print(json.dumps({"type": "turn.completed", "usage": {"input_tokens": 3, "output_tokens": 1}}), flush=True)
            sys.exit(0)
        turn = 0
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            with open(\(String(reflecting: log.path)), "a") as f:
                f.write(raw + "\\n")
            msg = json.loads(raw)
            rid = msg.get("id")
            method = msg.get("method")
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"userAgent": "mock"}}), flush=True)
            elif method in ("thread/start", "thread/resume"):
                tid = msg["params"].get("threadId", f"thr-{os.getpid()}")
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": tid}}}), flush=True)
            elif method == "turn/start":
                turn += 1
                effort = msg["params"].get("effort", "")
                text = msg["params"]["input"][0]["text"]
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": f"turn-{turn}"}}}), flush=True)
                # Pre-tool commentary must be suppressed.
                print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": f"c{turn}", "type": "agentMessage", "phase": "commentary"}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "item/agentMessage/delta", "params": {"itemId": f"c{turn}", "delta": "Checking page..."}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": f"t{turn}", "type": "mcpToolCall", "tool": "browser_read", "status": "inProgress"}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": f"t{turn}", "type": "mcpToolCall", "tool": "browser_read", "status": "completed"}}}), flush=True)
                ans = f"pid={os.getpid()} turn={turn} effort={effort} text={text}"
                print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": f"a{turn}", "type": "agentMessage", "phase": "final_answer"}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "item/agentMessage/delta", "params": {"itemId": f"a{turn}", "delta": ans}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": f"a{turn}", "type": "agentMessage", "phase": "final_answer", "text": ans}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"total": {"inputTokens": 100 * turn, "outputTokens": 10 * turn}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": f"turn-{turn}", "status": "completed"}}}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
    }

    var loggedMethods: [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "")
            .split(separator: "\n")
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["method"] as? String }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private func extractPID(_ text: String) -> pid_t? {
    text.split(separator: " ").first { $0.hasPrefix("pid=") }.flatMap { pid_t($0.dropFirst(4)) }
}

@Suite("First-launch prewarm, warm reuse, and teardown invariants", .serialized)
struct FirstLaunchPrewarmTests {
    @Test("ClaudeCodeHarness prewarms persistent stream-json, reuses across turns, respects Private Space, and reaps cleanly")
    func claudePrewarmReuseAndTeardown() async throws {
        let mock = try ScriptedPersistentClaude()
        defer { mock.remove() }
        let harness = ClaudeCodeHarness(executablePath: mock.script.path, idleTimeoutSeconds: 15)

        // Private Space prewarm is a strict no-op.
        await harness.prewarm(request: HarnessRequest(
            prompt: "",
            policyContext: AgentPolicyContext(isPrivateSpace: true),
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        ))
        #expect(await harness.spawnCount == 0)
        #expect(await harness.hasWarmSession == false)

        // Normal Space prewarm spawns once.
        let sessionID = UUID()
        let baseReq = HarnessRequest(
            sessionID: sessionID,
            prompt: "",
            systemPrompt: "Static Ohm Guidance",
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        )
        await harness.prewarm(request: baseReq)
        #expect(await harness.spawnCount == 1)
        #expect(await harness.hasWarmSession == true)

        // Turn 1 reuses the prewarmed PID and receives dynamicContextPrompt.
        let turn1Events = await collectEvents(await harness.start(request: HarnessRequest(
            sessionID: sessionID,
            prompt: "What is on the page?",
            systemPrompt: "Static Ohm Guidance",
            dynamicContextPrompt: "## Browser Context\n- Active tab URL: https://example.com",
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        )))
        guard case .completed(let final1)? = turn1Events.last else {
            Issue.record("Expected Turn 1 completion, got \(turn1Events)")
            return
        }
        let pid1 = try #require(extractPID(final1))
        #expect(final1.contains("turn=1"))
        #expect(final1.contains("https://example.com"))
        #expect(await harness.spawnCount == 1)
        #expect(await harness.warmSessionReuseCount == 1)

        // Turn 2 reuses the exact same parked persistent process without spawning --resume.
        let turn2Events = await collectEvents(await harness.start(request: HarnessRequest(
            sessionID: sessionID,
            prompt: "Follow up",
            systemPrompt: "Static Ohm Guidance",
            dynamicContextPrompt: "## Browser Context\n- Active tab URL: https://example.com/2",
            mcpSocketPath: "/tmp/ohm.sock",
            resumeSessionID: sessionID.uuidString,
            persistSession: true
        )))
        guard case .completed(let final2)? = turn2Events.last else {
            Issue.record("Expected Turn 2 completion, got \(turn2Events)")
            return
        }
        #expect(extractPID(final2) == pid1)
        #expect(final2.contains("turn=2"))
        #expect(turn2Events.contains(.usage(inputTokens: 10, outputTokens: 4, costMicros: 2_000)))
        #expect(await harness.spawnCount == 1)
        #expect(await harness.warmSessionReuseCount == 2)

        // Closing Ask (teardownIdleWarmSession) kills and reaps the child completely.
        await harness.teardownIdleWarmSession()
        #expect(await harness.hasWarmSession == false)
        #expect(processIsGone(pid1))
    }

    @Test("CodexHarness appServer prewarms thread/start, suppresses commentary, handles effort changes, and reaps cleanly")
    func codexAppServerPrewarmAndReuse() async throws {
        let mock = try ScriptedCodexAppServer()
        defer { mock.remove() }
        let harness = CodexHarness(executablePath: mock.script.path, mode: .appServer, idleTimeoutSeconds: 15)

        // Private Space prewarm is a strict no-op.
        await harness.prewarm(request: HarnessRequest(
            prompt: "",
            policyContext: AgentPolicyContext(isPrivateSpace: true),
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        ))
        #expect(await harness.spawnCount == 0)
        #expect(await harness.hasWarmSession == false)

        await harness.prewarm(request: HarnessRequest(
            prompt: "",
            systemPrompt: "Static Codex Guidance",
            reasoningEffort: .low,
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        ))
        #expect(await harness.spawnCount == 1)
        #expect(await harness.hasWarmSession == true)

        // Turn 1 changes effort to .high and STILL reuses the prewarmed app-server!
        let turn1Events = await collectEvents(await harness.start(request: HarnessRequest(
            prompt: "Summarize",
            systemPrompt: "Static Codex Guidance",
            dynamicContextPrompt: "## Browser Context\n- Price: $42",
            reasoningEffort: .high,
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        )))
        #expect(!turn1Events.contains(where: { if case .textDelta(let t) = $0 { t.contains("Checking page") } else { false } }))
        #expect(turn1Events.contains(.toolCallStarted(name: "browser_read", callID: "t1")))
        #expect(turn1Events.contains(.toolCallFinished(name: "browser_read", callID: "t1", isError: false)))
        #expect(turn1Events.contains(.usage(inputTokens: 100, outputTokens: 10, costMicros: 0)))
        guard case .completed(let final1)? = turn1Events.last else {
            Issue.record("Expected Turn 1 completion, got \(turn1Events)")
            return
        }
        let pid1 = try #require(extractPID(final1))
        #expect(final1.contains("turn=1"))
        #expect(final1.contains("effort=high"))
        #expect(final1.contains("Price: $42"))
        #expect(await harness.warmSessionReuseCount == 1)
        let threadID = try #require(await harness.lastThreadID)

        // Turn 2 reuses the exact same app-server and reports delta token usage (200-100 = 100).
        let turn2Events = await collectEvents(await harness.start(request: HarnessRequest(
            prompt: "Double it",
            systemPrompt: "Static Codex Guidance",
            reasoningEffort: .low,
            mcpSocketPath: "/tmp/ohm.sock",
            resumeSessionID: threadID,
            persistSession: true
        )))
        #expect(turn2Events.contains(.usage(inputTokens: 100, outputTokens: 10, costMicros: 0)))
        guard case .completed(let final2)? = turn2Events.last else {
            Issue.record("Expected Turn 2 completion, got \(turn2Events)")
            return
        }
        #expect(extractPID(final2) == pid1)
        #expect(final2.contains("turn=2"))
        #expect(await harness.spawnCount == 1)
        #expect(await harness.warmSessionReuseCount == 2)
        #expect(mock.loggedMethods == ["initialize", "initialized", "thread/start", "turn/start", "turn/start"])

        await harness.teardownIdleWarmSession()
        #expect(await harness.hasWarmSession == false)
        #expect(processIsGone(pid1))
    }

    @Test("ACPHarness prewarm runs initialize + session/new and reuses without respawning")
    func acpPrewarmReuseAndTeardown() async throws {
        let mock = try MockACPAgent()
        defer { mock.remove() }
        let harness = mock.makeHarness()

        await harness.prewarm(request: HarnessRequest(prompt: "", persistSession: true))
        #expect(await harness.spawnCount == 1)
        #expect(await harness.hasWarmSession == true)

        let events = await collectEvents(await harness.start(request: HarnessRequest(
            prompt: "Check price",
            dynamicContextPrompt: "Active tab: Example",
            persistSession: true
        )))
        guard case .completed(let text)? = events.last else {
            Issue.record("Expected ACP completion, got \(events)")
            return
        }
        #expect(text.contains("Active tab: Example"))
        #expect(await harness.spawnCount == 1)
        #expect(await harness.warmSessionReuseCount == 1)

        await harness.teardownIdleWarmSession()
        #expect(await harness.hasWarmSession == false)
    }

    @Test("DevSetupScanner cache speeds up repeat scans and invalidateCache refreshes cleanly")
    func devSetupScannerCacheAndInvalidation() {
        DevSetupScanner.invalidateCache()
        let first = DevSetupScanner.scan(checkAuth: true, useCache: true)
        let t0 = DispatchTime.now().uptimeNanoseconds
        let second = DevSetupScanner.scan(checkAuth: true, useCache: true)
        let cachedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0

        #expect(first == second)
        if !first.harnesses.contains(where: { $0.authStatus == .unauthenticated || $0.authStatus == .unavailable }) {
            #expect(cachedMs < 10.0)
        }
        DevSetupScanner.invalidateCache()
    }

    @Test("OhmContextLayer static/dynamic split and recordPrewarmedSnapshot enforce Private Space isolation")
    func contextSplitAndPrewarmedSnapshot() async {
        let tab = AgentTabSummary(id: UUID(), title: "Shop", urlString: "https://shop.example/item", isActive: true)
        let snap = AgentSnapshotResult(tree: "[e1] button \"Buy\"", diff: "", generation: 2, url: tab.urlString, title: tab.title, refsCount: 1)

        let normal = await OhmContextLayer.build(
            prompt: "Buy",
            activeTab: tab,
            attachedTabs: [tab],
            isPrivateSpace: false,
            initialSnapshot: snap
        )
        #expect(!normal.staticSystemPrompt.contains("shop.example"))
        #expect(normal.staticSystemPrompt.contains("## Ohm MCP Tools"))
        #expect(normal.dynamicContextPrompt.contains("shop.example"))
        #expect(normal.dynamicContextPrompt.contains("Active Tab Live Snapshot"))

        let priv = await OhmContextLayer.build(
            prompt: "Buy",
            activeTab: tab,
            attachedTabs: [tab],
            isPrivateSpace: true,
            initialSnapshot: snap
        )
        #expect(priv.dynamicContextPrompt.isEmpty)
        #expect(!priv.systemPrompt.contains("shop.example"))

        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge())
        await dispatcher.recordPrewarmedSnapshot(snap, tabID: tab.id, context: AgentPolicyContext(isPrivateSpace: true))
        #expect(await dispatcher.scopeTaintGate.readUntrusted == false)

        await dispatcher.recordPrewarmedSnapshot(snap, tabID: tab.id, context: AgentPolicyContext(isPrivateSpace: false))
        #expect(await dispatcher.scopeTaintGate.readUntrusted == true)
    }

    // MARK: - Review & Benchmark Regression Tests

    @Test("C1: WrappedSessionBook prewarm reserves same Claude session for Turn 1 and Turn 2, and ClaudeCodeHarness rejects mismatched sessionID")
    func c1ClaudePrewarmBookTwoTurnAndMismatchGuard() async throws {
        var book = WrappedSessionBook()
        let key = WrappedSessionBook.scopeKey(
            spaceID: UUID(),
            harness: .claudeCode,
            permissionMode: .guardMode,
            workingDirectory: nil
        )
        let reserved = book.peekOrReserveClaudeSession(forKey: key, allowReuse: true)
        #expect(reserved.resumeID == nil)

        // Turn 1 must receive the exact same reserved UUID (never minting a second UUID B).
        let turn1 = book.claudeTurn(key: key, allowReuse: true)
        #expect(turn1.sessionID == reserved.sessionID)
        #expect(turn1.resumeID == nil)

        // Simulate a persistent-session Claude CLI that tracks created sessions on disk and rejects unknown --resume IDs.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-c1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateFile = dir.appendingPathComponent("sessions.txt")
        let cli = dir.appendingPathComponent("claude")
        try """
        #!/usr/bin/env python3
        import json, os, sys
        state_path = \(String(reflecting: stateFile.path))
        def load_sessions():
            if not os.path.exists(state_path): return set()
            return set(open(state_path).read().splitlines())
        def save_session(sid):
            s = load_sessions(); s.add(sid)
            with open(state_path, "w") as f: f.write("\\n".join(sorted(s)) + "\\n")

        if "--input-format" in sys.argv:
            is_resume = "--resume" in sys.argv
            if is_resume:
                sid = sys.argv[sys.argv.index("--resume") + 1]
                if sid not in load_sessions():
                    print(f"No conversation found with session ID: {sid}", flush=True)
                    sys.exit(1)
            else:
                sid = sys.argv[sys.argv.index("--session-id") + 1]
            for raw in sys.stdin:
                raw = raw.strip()
                if not raw: continue
                save_session(sid)
                msg = json.loads(raw)["message"]["content"]
                prefix = "resumed" if is_resume else "warm"
                print(json.dumps({"type": "result", "result": f"{prefix}:{sid}:{msg}", "total_cost_usd": 0.001, "usage": {"input_tokens": 2, "output_tokens": 1}}), flush=True)
            sys.exit(0)

        if "--resume" in sys.argv:
            rid = sys.argv[sys.argv.index("--resume") + 1]
            if rid not in load_sessions():
                print(f"No conversation found with session ID: {rid}", flush=True)
                sys.exit(1)
            prompt = sys.argv[-1]
            print(json.dumps({"type": "result", "result": f"resumed:{rid}:{prompt}", "total_cost_usd": 0.001, "usage": {"input_tokens": 2, "output_tokens": 1}}), flush=True)
            sys.exit(0)

        sid = sys.argv[sys.argv.index("--session-id") + 1]
        save_session(sid)
        prompt = sys.argv[-1]
        print(json.dumps({"type": "result", "result": f"cold:{sid}:{prompt}", "total_cost_usd": 0.001, "usage": {"input_tokens": 2, "output_tokens": 1}}), flush=True)
        """.write(to: cli, atomically: true, encoding: .utf8)
        chmod(cli.path, 0o755)

        let harness = ClaudeCodeHarness(executablePath: cli.path, idleTimeoutSeconds: 15)
        await harness.prewarm(request: HarnessRequest(
            sessionID: reserved.sessionID,
            prompt: "",
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        ))
        #expect(await harness.hasWarmSession == true)

        // Mismatched sessionID must NOT silently reuse the warm session reserved for A; it spawns a fresh persistent session for B.
        let mismatchedID = UUID()
        let mismatchEvents = await collectEvents(await harness.start(request: HarnessRequest(
            sessionID: mismatchedID,
            prompt: "Wrong session",
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        )))
        #expect(mismatchEvents.contains(.completed(finalText: "warm:\(mismatchedID.uuidString):Wrong session")))
        #expect(await harness.warmSessionReuseCount == 0)
        #expect(await harness.hasWarmSession == true)
        await harness.teardownIdleWarmSession()

        // Proper prewarm -> Turn 1 -> idle reap -> Turn 2 cold --resume uses exact session A with zero error.
        let harness2 = ClaudeCodeHarness(executablePath: cli.path, idleTimeoutSeconds: 15)
        await harness2.prewarm(request: HarnessRequest(
            sessionID: reserved.sessionID,
            prompt: "",
            mcpSocketPath: "/tmp/ohm.sock",
            persistSession: true
        ))
        let t1Events = await collectEvents(await harness2.start(request: HarnessRequest(
            sessionID: turn1.sessionID,
            prompt: "Hello",
            mcpSocketPath: "/tmp/ohm.sock",
            resumeSessionID: turn1.resumeID,
            persistSession: true
        )))
        #expect(t1Events.last == .completed(finalText: "warm:\(reserved.sessionID.uuidString):Hello"))
        book.recordSuccess(key: key, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: book.generation)

        // Simulate idle reap before Turn 2 so Turn 2 exercises cold `--resume`.
        await harness2.teardownIdleWarmSession()
        let turn2 = book.claudeTurn(key: key, allowReuse: true)
        #expect(turn2.sessionID == reserved.sessionID)
        #expect(turn2.resumeID == reserved.sessionID.uuidString)

        let t2Events = await collectEvents(await harness2.start(request: HarnessRequest(
            sessionID: turn2.sessionID,
            prompt: "Follow up",
            mcpSocketPath: "/tmp/ohm.sock",
            resumeSessionID: turn2.resumeID,
            persistSession: true
        )))
        #expect(!t2Events.contains(where: { if case .failed = $0 { true } else { false } }))
        #expect(t2Events.last == .completed(finalText: "resumed:\(reserved.sessionID.uuidString):Follow up"))
        #expect(await harness2.hasWarmSession == true)
        await harness2.teardownIdleWarmSession()
    }

    @Test("C2: Codex app-server stop() unblocks immediately mid-turn without deadlocking behind read()")
    func c2CodexAppServerStopMidTurnUnblocked() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-c2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("pid.txt")
        let startedFile = dir.appendingPathComponent("started.txt")
        let script = dir.appendingPathComponent("codex")
        try """
        #!/usr/bin/env python3
        import json, os, sys, time
        with open(\(String(reflecting: pidFile.path)), "w") as f:
            f.write(str(os.getpid()))
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw: continue
            msg = json.loads(raw)
            rid, method = msg.get("id"), msg.get("method")
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {}}), flush=True)
            elif method == "thread/start":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-hang"}}}), flush=True)
            elif method == "turn/start":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": "t1"}}}), flush=True)
                with open(\(String(reflecting: startedFile.path)), "w") as f:
                    f.write("1")
                time.sleep(30)
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)

        let harness = CodexHarness(executablePath: script.path, mode: .appServer, idleTimeoutSeconds: 30)
        let stream = await harness.start(request: HarnessRequest(prompt: "Hang mid turn", persistSession: true))
        let readerTask = Task { await collectEvents(stream) }

        let deadline = Date().addingTimeInterval(5.0)
        while !FileManager.default.fileExists(atPath: startedFile.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(FileManager.default.fileExists(atPath: startedFile.path))

        let t0 = ContinuousClock.now
        await harness.stop()
        let stopElapsed = t0.duration(to: .now)
        #expect(stopElapsed < .seconds(2), "stop() must not block behind read()")

        _ = await readerTask.value
        let pid = try #require(pid_t(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(processIsGone(pid))
    }

    @Test("H4 & exited flag: SubprocessLifecycle tracks spawned PIDs and socket dirs, terminates synchronously, and guards recycled PGIDs")
    func h4SubprocessLifecycleSyncTeardownAndExitedFlag() throws {
        let sockDir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-sock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sockDir, withIntermediateDirectories: true)
        SubprocessLifecycle.trackSocketDirectory(sockDir)
        let privateTempDir = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-claude-mcp")

        let child = try SubprocessLifecycle.spawnChild(
            arguments: ["/bin/sleep", "30"],
            environment: [:],
            workingDirectory: nil
        ).get()
        defer {
            close(child.stdout)
        }
        #expect(SubprocessLifecycle.isTrackedPID(child.pid))
        #expect(SubprocessLifecycle.isRunning(child.pid))

        SubprocessLifecycle.terminateAllTrackedProcessGroupsSynchronously()
        #expect(!SubprocessLifecycle.isTrackedPID(child.pid))
        #expect(processIsGone(child.pid))
        #expect(!FileManager.default.fileExists(atPath: sockDir.path))
        #expect(!FileManager.default.fileExists(atPath: privateTempDir.path))
        #expect(SubprocessLifecycle.hasExited(child.pid))

        // Calling isRunning/terminateProcessGroup after reap must not touch a potentially recycled PGID.
        let quick = try SubprocessLifecycle.spawnChild(
            arguments: ["/usr/bin/true"],
            environment: [:],
            workingDirectory: nil
        ).get()
        defer { close(quick.stdout) }
        let deadline = Date().addingTimeInterval(2.0)
        while SubprocessLifecycle.isRunning(quick.pid), Date() < deadline {
            usleep(10_000)
        }
        #expect(!SubprocessLifecycle.isRunning(quick.pid))
        #expect(SubprocessLifecycle.hasExited(quick.pid))
        #expect(!SubprocessLifecycle.isTrackedPID(quick.pid))
        SubprocessLifecycle.terminateProcessGroup(pid: quick.pid)
    }

    @Test("H5: Prewarmed ACP delivers static system prompt on Turn 1 and omits it on Turn 2")
    func h5ACPPrewarmDeliversSystemPromptOnFirstTurn() async throws {
        let mock = try MockACPAgent()
        defer { mock.remove() }
        let harness = mock.makeHarness()

        await harness.prewarm(request: HarnessRequest(
            prompt: "",
            systemPrompt: "STATIC_SAFETY_RULES",
            persistSession: true
        ))
        #expect(await harness.hasWarmSession == true)
        #expect(await harness.hasDeliveredSystemPrompt == false)

        let turn1 = await collectEvents(await harness.start(request: HarnessRequest(
            prompt: "First question",
            systemPrompt: "STATIC_SAFETY_RULES",
            dynamicContextPrompt: "TAB_CONTEXT_1",
            persistSession: true
        )))
        guard case .completed(let out1)? = turn1.last else {
            Issue.record("Expected Turn 1 completion, got \(turn1)")
            return
        }
        #expect(out1.contains("STATIC_SAFETY_RULES"))
        #expect(out1.contains("TAB_CONTEXT_1"))
        #expect(out1.contains("First question"))
        #expect(await harness.hasDeliveredSystemPrompt == true)

        let turn2 = await collectEvents(await harness.start(request: HarnessRequest(
            prompt: "Second question",
            systemPrompt: "STATIC_SAFETY_RULES",
            dynamicContextPrompt: "TAB_CONTEXT_2",
            persistSession: true
        )))
        guard case .completed(let out2)? = turn2.last else {
            Issue.record("Expected Turn 2 completion, got \(turn2)")
            return
        }
        #expect(!out2.contains("STATIC_SAFETY_RULES"))
        #expect(out2.contains("TAB_CONTEXT_2"))
        #expect(out2.contains("Second question"))
        await harness.stop()
    }

    @Test("M1: stop() kills Codex and ACP children immediately mid-handshake without waiting 15s")
    func m1HandshakeStopKillsImmediately() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-m1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let codexPIDFile = dir.appendingPathComponent("codex.pid")
        let codexScript = dir.appendingPathComponent("codex")
        try """
        #!/usr/bin/env python3
        import os, time
        with open(\(String(reflecting: codexPIDFile.path)), "w") as f:
            f.write(str(os.getpid()))
        time.sleep(30)
        """.write(to: codexScript, atomically: true, encoding: .utf8)
        chmod(codexScript.path, 0o755)
        CodexHarness.resetAppServerFailureCache()
        defer { CodexHarness.resetAppServerFailureCache() }

        let codex = CodexHarness(executablePath: codexScript.path, mode: .appServer, idleTimeoutSeconds: 15)
        let prewarmTask = Task {
            await codex.prewarm(request: HarnessRequest(prompt: "", persistSession: true))
        }
        let deadline = Date().addingTimeInterval(3.0)
        while !FileManager.default.fileExists(atPath: codexPIDFile.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(FileManager.default.fileExists(atPath: codexPIDFile.path))

        let t0 = ContinuousClock.now
        await codex.stop()
        await prewarmTask.value
        #expect(t0.duration(to: .now) < .seconds(2))
        let pid = try #require(pid_t(try String(contentsOf: codexPIDFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(processIsGone(pid))
    }

    @Test("M2, L2 & Cleanups: Codex app-server streams nil-phase items, suppresses commentary, derives turn baseline, and flags interrupted turns")
    func m2TokenUsageLastPhaseBufferingAndInterrupted() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-m2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("codex")
        try """
        #!/usr/bin/env python3
        import json, sys
        turn = 0
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw: continue
            msg = json.loads(raw)
            rid, method = msg.get("id"), msg.get("method")
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {}}), flush=True)
            elif method == "thread/start":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-m2"}}}), flush=True)
            elif method == "turn/start":
                turn += 1
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": f"t-{turn}"}}}), flush=True)
                if turn == 1:
                    # Explicit commentary and un-started commentary items must never leak.
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": "c1", "type": "agentMessage", "phase": "commentary"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/agentMessage/delta", "params": {"itemId": "c1", "delta": "Secret narration"}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "c1", "type": "agentMessage", "phase": "commentary", "text": "Secret narration"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/agentMessage/delta", "params": {"itemId": "unk1", "delta": "Secret unstarted"}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "unk1", "type": "agentMessage", "phase": "commentary", "text": "Secret unstarted"}}}), flush=True)
                    # L2: builds that omit phase (phase == nil) stream live without buffering until item/completed.
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": "nilp", "type": "agentMessage"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/agentMessage/delta", "params": {"itemId": "nilp", "delta": "Part 0"}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "nilp", "type": "agentMessage", "text": "Part 0"}}}), flush=True)
                    # Consecutive non-commentary messages join cleanly.
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": "a1", "type": "agentMessage", "phase": "partial_answer"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/agentMessage/delta", "params": {"itemId": "a1", "delta": "Part 1"}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "a1", "type": "agentMessage", "phase": "partial_answer", "text": "Part 1"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": "a2", "type": "agentMessage", "phase": "final_answer"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/agentMessage/delta", "params": {"itemId": "a2", "delta": "Part 2"}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "a2", "type": "agentMessage", "phase": "final_answer", "text": "Part 2"}}}), flush=True)
                    # Total is 900 (cumulative), last is 45 (this turn). Baseline derives as 855 -> emits 45.
                    print(json.dumps({"jsonrpc": "2.0", "method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"last": {"inputTokens": 45, "outputTokens": 7}, "total": {"inputTokens": 900, "outputTokens": 70}}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "t-1", "status": "completed"}}}), flush=True)
                else:
                    print(json.dumps({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "t-2", "status": "interrupted", "error": {"message": "Turn interrupted by limit"}}}}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)

        let harness = CodexHarness(executablePath: script.path, mode: .appServer, idleTimeoutSeconds: 15)
        let t1 = await collectEvents(await harness.start(request: HarnessRequest(prompt: "Turn 1", persistSession: true)))
        #expect(!t1.contains(where: { if case .textDelta(let s) = $0 { s.contains("Secret") } else { false } }))
        #expect(t1.contains(.textDelta("Part 0")))
        #expect(t1.contains(.usage(inputTokens: 45, outputTokens: 7, costMicros: 0)))
        #expect(t1.last == .completed(finalText: "Part 0\n\nPart 1\n\nPart 2"))

        let t2 = await collectEvents(await harness.start(request: HarnessRequest(prompt: "Turn 2", persistSession: true)))
        #expect(t2.contains(.failed(message: "Turn interrupted by limit")))
        #expect(!t2.contains(where: { if case .completed = $0 { true } else { false } }))
        await harness.stop()
    }

    @Test("M-A: Codex app-server sums multi-tool-call turn token usage via total minus turnBaseline")
    func maCodexAppServerMultiToolTurnUsageAccounting() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-ma-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("codex")
        try """
        #!/usr/bin/env python3
        import json, sys
        turn = 0
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw: continue
            msg = json.loads(raw)
            rid, method = msg.get("id"), msg.get("method")
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {}}), flush=True)
            elif method == "thread/start":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-ma"}}}), flush=True)
            elif method == "turn/start":
                turn += 1
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": f"t-{turn}"}}}), flush=True)
                if turn == 1:
                    # Step 1: tool call (100 in, 20 out)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": "tc1", "type": "mcpToolCall", "tool": "browser_open"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "tc1", "type": "mcpToolCall", "tool": "browser_open", "status": "completed"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"last": {"inputTokens": 100, "outputTokens": 20}, "total": {"inputTokens": 100, "outputTokens": 20}}}}), flush=True)
                    # Step 2: final answer (150 in, 30 out -> cumulative 250 in, 50 out)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": "a1", "type": "agentMessage", "phase": "final_answer"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "a1", "type": "agentMessage", "phase": "final_answer", "text": "Done 1"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"last": {"inputTokens": 150, "outputTokens": 30}, "total": {"inputTokens": 250, "outputTokens": 50}}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "t-1", "status": "completed"}}}), flush=True)
                else:
                    # Turn 2 starts from warm baseline (250, 50) across 2 model round-trips: +200/+10, then +300/+15 -> total (750, 75), delta (500, 25).
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": "tc2", "type": "mcpToolCall", "tool": "browser_read"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "tc2", "type": "mcpToolCall", "tool": "browser_read", "status": "completed"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"last": {"inputTokens": 200, "outputTokens": 10}, "total": {"inputTokens": 450, "outputTokens": 60}}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/started", "params": {"item": {"id": "a2", "type": "agentMessage", "phase": "final_answer"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "a2", "type": "agentMessage", "phase": "final_answer", "text": "Done 2"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"last": {"inputTokens": 300, "outputTokens": 15}, "total": {"inputTokens": 750, "outputTokens": 75}}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "t-2", "status": "completed"}}}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)

        let harness = CodexHarness(executablePath: script.path, mode: .appServer, idleTimeoutSeconds: 15)
        let e1 = await collectEvents(await harness.start(request: HarnessRequest(prompt: "Turn 1", persistSession: true)))
        #expect(e1.contains(.usage(inputTokens: 250, outputTokens: 50, costMicros: 0)))
        #expect(e1.last == .completed(finalText: "Done 1"))

        let e2 = await collectEvents(await harness.start(request: HarnessRequest(prompt: "Turn 2", persistSession: true)))
        #expect(e2.contains(.usage(inputTokens: 500, outputTokens: 25, costMicros: 0)))
        #expect(e2.last == .completed(finalText: "Done 2"))
        await harness.stop()
    }

    @Test("M8 & M-C: Codex app-server failure is cached with a 5-min TTL so immediate turns skip and expiry allows retry")
    func m8CodexAppServerFailureCachedPerExecutable() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-m8-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let appServerTries = dir.appendingPathComponent("appserver_tries.txt")
        let allowAppServer = dir.appendingPathComponent("allow_appserver")
        let script = dir.appendingPathComponent("codex")
        try """
        #!/usr/bin/env python3
        import json, os, sys
        if len(sys.argv) > 1 and sys.argv[1] == "app-server":
            with open(\(String(reflecting: appServerTries.path)), "a") as f:
                f.write("1\\n")
            if not os.path.exists(\(String(reflecting: allowAppServer.path))):
                sys.exit(2)
            for raw in sys.stdin:
                raw = raw.strip()
                if not raw: continue
                msg = json.loads(raw)
                rid, method = msg.get("id"), msg.get("method")
                if method == "initialize":
                    print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {}}), flush=True)
                elif method == "thread/start":
                    print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-recovered"}}}), flush=True)
                elif method == "turn/start":
                    print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": "t-rec"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "m1", "type": "agentMessage", "phase": "final_answer", "text": "appserver-ok"}}}), flush=True)
                    print(json.dumps({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "t-rec", "status": "completed"}}}), flush=True)
            sys.exit(0)
        print(json.dumps({"type": "thread.started", "thread_id": "exec-1"}), flush=True)
        print(json.dumps({"type": "item.completed", "item": {"id": "m1", "type": "agent_message", "text": "exec-ok"}}), flush=True)
        print(json.dumps({"type": "turn.completed", "usage": {"input_tokens": 1, "output_tokens": 1}}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)

        CodexHarness.resetAppServerFailureCache()
        defer { CodexHarness.resetAppServerFailureCache() }

        let harness = CodexHarness(executablePath: script.path, mode: .appServer, idleTimeoutSeconds: 15)
        let e1 = await collectEvents(await harness.start(request: HarnessRequest(prompt: "First", persistSession: true)))
        #expect(e1.last == .completed(finalText: "exec-ok"))
        #expect(CodexHarness.isAppServerUnavailable(forExecutable: script.path))

        // Prewarm and Turn 2 must skip app-server entirely while inside the TTL window.
        await harness.prewarm(request: HarnessRequest(prompt: "", persistSession: true))
        let e2 = await collectEvents(await harness.start(request: HarnessRequest(prompt: "Second", persistSession: true)))
        #expect(e2.last == .completed(finalText: "exec-ok"))

        let attempts = (try String(contentsOf: appServerTries, encoding: .utf8))
            .split(separator: "\n")
            .count
        #expect(attempts == 1)

        // M-C: Default TTL is 300s (unavailable at +299s, expired at +300s).
        let t0 = Date()
        CodexHarness.markAppServerUnavailable(forExecutable: script.path, now: t0)
        #expect(CodexHarness.isAppServerUnavailable(forExecutable: script.path, now: t0.addingTimeInterval(299)))
        #expect(!CodexHarness.isAppServerUnavailable(forExecutable: script.path, now: t0.addingTimeInterval(300)))

        // Short TTL expiry lets subsequent turn retry app-server and recover.
        try Data("ok".utf8).write(to: allowAppServer)
        CodexHarness.markAppServerUnavailable(forExecutable: script.path, ttl: 0.05)
        try await Task.sleep(for: .milliseconds(80))
        let e3 = await collectEvents(await harness.start(request: HarnessRequest(prompt: "Third", persistSession: true)))
        #expect(e3.last == .completed(finalText: "appserver-ok"))
        await harness.stop()
    }

    @Test("M9: DevSetupScanner never caches unauthenticated scan results")
    func m9DevSetupScannerSkipsCacheWhenUnauthenticated() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-m9-\(UUID().uuidString)", isDirectory: true)
        let binDir = dir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let authFlag = dir.appendingPathComponent("authed")
        let fakeClaude = binDir.appendingPathComponent("claude")
        try """
        #!/bin/sh
        if [ -f "\(authFlag.path)" ]; then exit 0; fi
        exit 1
        """.write(to: fakeClaude, atomically: true, encoding: .utf8)
        chmod(fakeClaude.path, 0o755)

        DevSetupScanner.invalidateCache()
        defer { DevSetupScanner.invalidateCache() }

        let first = DevSetupScanner.scan(
            homeDirectory: dir,
            pathEntriesOverride: [binDir.path],
            checkAuth: true,
            useCache: true
        )
        #expect(first.harnesses.first?.authStatus == .unauthenticated)

        // Flip auth to logged-in without calling invalidateCache(); M9 ensures immediate pickup.
        try Data("ok".utf8).write(to: authFlag)
        let second = DevSetupScanner.scan(
            homeDirectory: dir,
            pathEntriesOverride: [binDir.path],
            checkAuth: true,
            useCache: true
        )
        #expect(second.harnesses.first?.authStatus == .authenticated)
    }

    @Test("H-A, L3, L5, M3 & Gaps #2/#5/#6/#8/#9: compact Turn 2+ context, benchmark guidance, bridge background cap, batch cap, and pageSummary")
    func m3AndBenchmarkGapRegressions() async throws {
        let tab = AgentTabSummary(id: UUID(), title: "Docs", urlString: "https://docs.example.com/guide", isActive: true)
        let snap = AgentSnapshotResult(tree: "[e1] button \"Next\"", diff: "", generation: 1, url: tab.urlString, title: tab.title, refsCount: 1)

        // M3: compactContext on Turn 2+ omits initialSnapshot and keeps Browser Context header.
        let compact = await OhmContextLayer.build(
            prompt: "Follow up",
            activeTab: tab,
            attachedTabs: [tab],
            initialSnapshot: snap,
            compactContext: true
        )
        #expect(compact.dynamicContextPrompt.contains("https://docs.example.com/guide"))
        #expect(!compact.dynamicContextPrompt.contains("Active Tab Live Snapshot"))

        // Gaps #2, #6, #8: guidance instructs live-page verification, direct URLs, browser_read, and challenge fast-stop.
        let req = HarnessRequest(prompt: "Check", systemPrompt: compact.staticSystemPrompt, mcpSocketPath: "/tmp/ohm.sock")
        #expect(req.leanBrowserInstructions.contains("training memory"))
        #expect(req.leanBrowserInstructions.contains("browser_challenge"))
        #expect(req.leanBrowserInstructions.contains("browser_read"))
        #expect(compact.staticSystemPrompt.contains("training memory"))
        #expect(compact.staticSystemPrompt.contains("browser_challenge"))

        // H-A & L5: bridge enforces background tab cap <= 3 without evicting promoted tabs, and returns `pageSummary`.
        let bridge = MockBrowserBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        var openedIDs: [String] = []
        for idx in 1...3 {
            let res = await dispatcher.dispatch(AgentToolCall(
                name: "browser_open",
                argumentsJSON: #"{"url":"https://site\#(idx).example/","background":true}"#
            ))
            #expect(!res.isError)
            let obj = try #require(try JSONSerialization.jsonObject(with: Data(res.contentJSON.utf8)) as? [String: Any])
            openedIDs.append(try #require(obj["id"] as? String))
            #expect(obj["summary"] == nil)
            #expect((obj["pageSummary"] as? String)?.isEmpty == false)
        }
        // Promote tab 1 to foreground, then open tab 4: tab 1 must stay open while tab 2 (oldest background tab) is evicted.
        let promote = await dispatcher.dispatch(AgentToolCall(
            name: "browser_bring_to_front",
            argumentsJSON: #"{"tabID":"\#(openedIDs[0])"}"#
        ))
        #expect(!promote.isError)
        for idx in 4...(AgentToolDispatcher.maxConcurrentBackgroundTabs + 2) {
            let extra = await dispatcher.dispatch(AgentToolCall(
                name: "browser_open",
                argumentsJSON: #"{"url":"https://site\#(idx).example/","background":true}"#
            ))
            #expect(!extra.isError)
        }
        let allTabsAfter = await bridge.listTabs(includePrivate: false)
        let bgTabsAfter = allTabsAfter.filter(\.isBackground)
        #expect(bgTabsAfter.count == AgentToolDispatcher.maxConcurrentBackgroundTabs)
        #expect(allTabsAfter.contains(where: { $0.id.uuidString == openedIDs[0] && !$0.isBackground }))
        #expect(!allTabsAfter.contains(where: { $0.id.uuidString == openedIDs[1] }))

        // L3: multi-URL browser_open caps batch background opens at maxConcurrentBackgroundTabs and reports overflow as skipped.
        let batchURLs = (1...(AgentToolDispatcher.maxConcurrentBackgroundTabs + 1)).map { "\"https://b\($0).example/\"" }.joined(separator: ",")
        let batchRes = await dispatcher.dispatch(AgentToolCall(
            name: "browser_open",
            argumentsJSON: "{\"urls\":[\(batchURLs)]}"
        ))
        #expect(!batchRes.isError)
        let batchItems = try #require(try JSONSerialization.jsonObject(with: Data(batchRes.contentJSON.utf8)) as? [[String: Any]])
        #expect(batchItems.count == AgentToolDispatcher.maxConcurrentBackgroundTabs + 1)
        for idx in 0..<AgentToolDispatcher.maxConcurrentBackgroundTabs {
            #expect(batchItems[idx]["id"] as? String != nil)
            #expect(batchItems[idx]["skipped"] == nil)
        }
        #expect(batchItems[AgentToolDispatcher.maxConcurrentBackgroundTabs]["id"] == nil)
        #expect(batchItems[AgentToolDispatcher.maxConcurrentBackgroundTabs]["skipped"] as? Bool == true)

        // Gap #9 & L5: compactPageSummary caps tightly at 250 chars with title + headings + snippet.
        let longSummary = AgentToolDispatcher.compactPageSummary(
            title: "Example Page",
            headings: ["Main Heading", "Subheading", "Third"],
            snippet: String(repeating: "word ", count: 80),
            maxChars: 250
        )
        #expect(longSummary.count <= 250)
        #expect(longSummary.hasPrefix("Example Page — Main Heading | Subheading | Third"))
        #expect(longSummary.hasSuffix("…"))
    }
}
