import Darwin
import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

private func collect(_ stream: AsyncStream<HarnessEvent>) async -> [HarnessEvent] {
    var events: [HarnessEvent] = []
    for await event in stream { events.append(event) }
    return events
}

@Suite("Release-safe ordered concurrency")
struct ConcurrentMapTests {
    @Test("concurrentMap returns results in input order when completion order is reversed")
    func preservesOrderUnderReversedCompletion() async {
        let inputs = Array(0..<12)
        let inFlight = Mutex((now: 0, peak: 0))
        let results = await inputs.concurrentMap { value -> String in
            inFlight.withLock {
                $0.now += 1
                $0.peak = max($0.peak, $0.now)
            }
            // Hold until every element is in flight (a serial map never gets there), so overlap is load-proof.
            let deadline = ContinuousClock.now + .seconds(5)
            while inFlight.withLock({ $0.peak }) < inputs.count, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(2))
            }
            // The first element sleeps longest, so tasks finish in reverse; a release build that drops the index
            // in the task-group tuple would scramble or collapse this.
            try? await Task.sleep(for: .milliseconds(5 * (inputs.count - value)))
            inFlight.withLock { $0.now -= 1 }
            return "item-\(value)"
        }
        #expect(results == inputs.map { "item-\($0)" })
        #expect(inFlight.withLock { $0.peak } == inputs.count, "ran concurrently, not serially")
    }

    @Test("concurrentMap preserves indexed tuple payloads without corrupting indices")
    func preservesTuplePayloads() async {
        let inputs = Array(0..<8)
        let results = await inputs.concurrentMap { value -> (Int, String) in
            try? await Task.sleep(for: .milliseconds(3 * (inputs.count - value)))
            return (value, "url-\(value)")
        }
        #expect(results.map(\.0) == inputs)
        #expect(results.map(\.1) == inputs.map { "url-\($0)" })
    }
}

/// A stdio ACP agent with modes: `ok` (echoes its PID, asks permission on prompts containing "permit"),
/// `early` (writes to stderr and exits on initialize), `hang-init` (never answers initialize).
private struct ScriptedACPAgent {
    let directory: URL
    let log: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-acp-latency-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        log = directory.appendingPathComponent("received.jsonl")
        try """
        import json, os, sys, time
        mode, log_path = sys.argv[1], sys.argv[2]
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            with open(log_path, "a") as f:
                f.write(raw + "\\n")
            msg = json.loads(raw)
            method, rid = msg.get("method"), msg.get("id")
            if method == "initialize":
                if mode == "early":
                    sys.stderr.write("fatal: ACP auth token missing\\n"); sys.stderr.flush(); sys.exit(3)
                if mode == "hang-init":
                    time.sleep(60)
                send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}})
            elif method == "session/new":
                send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "latency-sess"}})
            elif method == "session/prompt":
                text = msg["params"]["prompt"][0]["text"]
                outcome = "none"
                if "permit" in text:
                    # Reuse the prompt's own id for the agent->client request to prove responses aren't confused with it.
                    send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission", "params": {
                        "sessionId": "latency-sess", "toolCall": {"toolCallId": "t1", "kind": "execute"},
                        "options": [{"optionId": "yes", "kind": "allow_once"}, {"optionId": "no", "kind": "reject_once"}]}})
                    reply = json.loads(sys.stdin.readline())
                    outcome = reply["result"]["outcome"].get("optionId", "cancelled")
                if mode != "deny-empty":
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {
                        "sessionUpdate": "agent_message_chunk", "content": {"text": f"pid={os.getpid()} id={rid} perm={outcome}"}}}})
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
        """.write(to: directory.appendingPathComponent("agent.py"), atomically: true, encoding: .utf8)
    }

    func harness(_ mode: String, idleTimeout: TimeInterval = 10) -> ACPHarness {
        ACPHarness(
            executablePath: "/usr/bin/python3",
            arguments: [directory.appendingPathComponent("agent.py").path, mode, log.path],
            displayName: "ScriptedACP",
            idleTimeoutSeconds: idleTimeout, guardSetup: ACPGuard())
    }

    var loggedMethods: [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["method"] as? String
        }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// Neither running nor a zombie: `kill(pid, 0)` still succeeds for an unreaped child.
private func isFullyGone(_ pid: pid_t) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
}

private func finalText(_ events: [HarnessEvent]) -> String? {
    events.compactMap { if case .completed(let text) = $0 { text } else { nil } }.last
}

private func pid(in text: String?) -> pid_t? {
    text?.split(separator: " ").first { $0.hasPrefix("pid=") }.flatMap { pid_t($0.dropFirst(4)) }
}

@Suite("ACP warm reuse, permission replies, stderr capture and zero-zombie stop", .serialized)
struct ACPLatencyTests {
    @Test("Turn 1 handshakes once; turn 2 reuses the same process without re-initializing; stop() leaves no zombie")
    func warmReuseAndCleanStop() async throws {
        let agent = try ScriptedACPAgent()
        defer { agent.remove() }
        let harness = agent.harness("ok")

        let first = await collect(
            await harness.start(request: HarnessRequest(prompt: "Turn one", systemPrompt: "Ohm", persistSession: true)))
        let second = await collect(
            await harness.start(request: HarnessRequest(prompt: "Turn two permit", persistSession: true)))

        let firstPID = try #require(pid(in: finalText(first)))
        #expect(pid(in: finalText(second)) == firstPID)
        #expect(finalText(first)?.contains("id=3") == true)
        // The agent's permission request (sharing id 4 with the prompt) was answered from Guard mode: execute is rejected.
        #expect(finalText(second)?.hasSuffix("id=4 perm=no") == true)
        #expect(agent.loggedMethods == ["initialize", "session/new", "session/prompt", "session/prompt"])
        #expect(await harness.spawnCount == 1)
        #expect(await harness.warmSessionReuseCount == 1)
        #expect(kill(firstPID, 0) == 0, "parked warm between turns")

        await harness.stop()
        #expect(isFullyGone(firstPID))
    }

    @Test("Full Access allows permission prompts once")
    func fullAccessAllowsPermission() async {
        let request: [String: Any] = [
            "toolCall": ["kind": "execute"], "options": [["optionId": "go", "kind": "allow_once"]],
        ]
        let reply = await ACPHarness.reply(
            toAgentRequest: "session/request_permission", id: 9, params: request,
            for: HarnessRequest(
                prompt: "", workingDirectory: URL(filePath: "/tmp"),
                policyContext: AgentPolicyContext(trustDialMode: .handsFree), permissionMode: .fullAccess,
                mcpSocketPath: "/x")
        ).payload
        #expect(
            NSDictionary(dictionary: reply["result"] as? [String: Any] ?? [:])
                .isEqual(to: ["outcome": ["outcome": "selected", "optionId": "go"]]))
        let unknown = await ACPHarness.reply(
            toAgentRequest: "fs/read_text_file", id: "x", params: nil,
            for: HarnessRequest(
                prompt: "", workingDirectory: URL(filePath: "/tmp"),
                policyContext: AgentPolicyContext(trustDialMode: .handsFree), permissionMode: .fullAccess,
                mcpSocketPath: "/x")
        ).payload
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test("Guard allows only read-only permission kinds and rejects unknown ones")
    func guardRejectsUnknownPermissionKinds() async {
        func outcome(_ kind: String?, _ mode: HarnessPermissionMode) async -> String? {
            var toolCall: [String: Any] = ["toolCallId": "t"]
            if let kind { toolCall["kind"] = kind }
            let params: [String: Any] = [
                "toolCall": toolCall,
                "options": [["optionId": "yes", "kind": "allow_once"], ["optionId": "no", "kind": "reject_once"]],
            ]
            let reply = await ACPHarness.reply(
                toAgentRequest: "session/request_permission", id: 1, params: params,
                for: HarnessRequest(
                    prompt: "", workingDirectory: URL(filePath: "/tmp"),
                    policyContext: AgentPolicyContext(trustDialMode: mode == .fullAccess ? .handsFree : .ask),
                    permissionMode: mode, mcpSocketPath: "/x")
            ).payload
            return ((reply["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String
        }
        for kind in ["read", "search", "fetch", "think", "Read"] {
            #expect(await outcome(kind, .guardMode) == "yes", "\(kind)")
        }
        for kind in ["edit", "write", "delete", "move", "execute", "other", "switch_mode", "", nil] as [String?] {
            #expect(await outcome(kind, .guardMode) == "no", "\(kind ?? "nil")")
            #expect(await outcome(kind, .fullAccess) == "yes")
        }
    }

    @Test("ACPHarness injects Ohm browser and rich visuals preamble when Ohm MCP is attached")
    func combinedPromptInjectsOhmPreamble() {
        let guardReq = HarnessRequest(
            prompt: "chart 7 day weather",
            permissionMode: .guardMode,
            mcpSocketPath: "/tmp/ohm.sock"
        )
        let guardPrompt = ACPHarness.combinedPromptText(for: guardReq)
        #expect(guardPrompt.contains("ohm-chart"))
        #expect(guardPrompt.contains("browser_search"))
        #expect(guardPrompt.contains(AskPack.current[.guardShell]))
        #expect(guardPrompt.hasSuffix("chart 7 day weather"))

        var fullAccessReq = HarnessRequest(
            prompt: "chart 7 day weather",
            workingDirectory: FileManager.default.temporaryDirectory,
            permissionMode: .fullAccess,
            mcpSocketPath: "/tmp/ohm.sock"
        )
        let withoutHost = ClaudeCodeHarness.buildArguments(
            executablePath: "claude", request: fullAccessReq, mcpConfigPath: "/tmp/mcp.json")
        #expect(withoutHost.contains("WebSearch,WebFetch"))
        #expect(!guardPrompt.contains("delegate_task"))
        #expect(!ACPHarness.combinedPromptText(for: fullAccessReq).contains("delegate_task"))
        var forbidden = HarnessRequest(prompt: "Summarize", mcpSocketPath: "/tmp/ohm.sock", forbidsTools: true)
        forbidden.hasOrchestrationTools = true
        #expect(!ACPHarness.combinedPromptText(for: forbidden).contains("delegate_task"))
        let noTools = ClaudeCodeHarness.buildArguments(
            executablePath: "claude", request: forbidden, mcpConfigPath: "/tmp/mcp.json")
        #expect(!noTools.contains("WebSearch,WebFetch,Agent,Task"))

        fullAccessReq.hasOrchestrationTools = true
        let fullPrompt = ACPHarness.combinedPromptText(for: fullAccessReq)
        #expect(fullPrompt.contains(AskPack.current[.orchestration]))
        #expect(fullPrompt.contains("ohm-chart"))
        #expect(!fullPrompt.contains(AskPack.current[.guardShell]))

        let claudeFullArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "claude", request: fullAccessReq, mcpConfigPath: "/tmp/mcp.json")
        #expect(claudeFullArgs.contains("--append-system-prompt"))
        #expect(claudeFullArgs.contains { $0.contains("ohm-chart") })
        let disallowedIndex = claudeFullArgs.firstIndex(of: "--disallowedTools")
        #expect(disallowedIndex.map { claudeFullArgs[$0 + 1] } == "WebSearch,WebFetch,Agent,Task")
        let standalone = ClaudeCodeHarness.buildArguments(
            executablePath: "claude", request: HarnessRequest(prompt: "Review"), mcpConfigPath: nil)
        #expect(!standalone.contains("--disallowedTools"))

        let codexFullPrompt = CodexHarness.combinedPromptText(for: fullAccessReq)
        #expect(codexFullPrompt.contains("ohm-chart"))
        #expect(!codexFullPrompt.contains("local shell execution is blocked in Guard Mode"))

        for codexArgs in [
            CodexHarness.appServerArguments(executablePath: "codex", request: fullAccessReq),
            CodexHarness.buildArguments(executablePath: "codex", request: fullAccessReq),
            CodexHarness.appServerArguments(executablePath: "codex", request: guardReq),
        ] {
            #expect(codexArgs.filter { $0 == "web_search=\"disabled\"" }.count == 1)
            let approvedTools = Set(
                codexArgs.compactMap { arg -> String? in
                    guard arg.hasPrefix("mcp_servers.ohm.tools."), arg.hasSuffix(".approval_mode=\"approve\"") else {
                        return nil
                    }
                    return String(
                        arg.dropFirst("mcp_servers.ohm.tools.".count).dropLast(".approval_mode=\"approve\"".count))
                })
            #expect(approvedTools == AgentToolCatalog.askMCPToolNames)
        }
    }

    @Test("Guard denial followed by empty end_turn surfaces a failure instead of completing blank")
    func guardDenialWithEmptyReplyFailsExplicitly() async throws {
        let agent = try ScriptedACPAgent()
        defer { agent.remove() }
        let events = await collect(await agent.harness("deny-empty").start(request: HarnessRequest(prompt: "permit")))
        guard case .failed(let message)? = events.last else {
            Issue.record("expected failure on empty reply after Guard denial, got \(events)")
            return
        }
        #expect(message.contains("only in a folder"))
    }

    @Test("An agent that exits during initialize reports its stderr and is reaped")
    func earlyExitSurfacesStderr() async throws {
        let agent = try ScriptedACPAgent()
        defer { agent.remove() }
        let events = await collect(await agent.harness("early").start(request: HarnessRequest(prompt: "Hi")))
        guard case .failed(let message)? = events.last else {
            Issue.record("expected failure, got \(events)")
            return
        }
        #expect(message.contains("ScriptedACP exited before initialize response"))
        #expect(message.contains("fatal: ACP auth token missing"))
    }

    @Test("stop() kills an agent that hangs before answering initialize")
    func stopDuringHandshake() async throws {
        let agent = try ScriptedACPAgent()
        defer { agent.remove() }
        let harness = agent.harness("hang-init", idleTimeout: 30)
        let stream = await harness.start(request: HarnessRequest(prompt: "Hi"))
        let drained = Task { await collect(stream) }
        while !agent.loggedMethods.contains("initialize") { try await Task.sleep(for: .milliseconds(20)) }

        let started = ContinuousClock.now
        await harness.stop()
        let events = await drained.value
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(events.isEmpty, "a stopped turn reports nothing")
        #expect(await harness.spawnCount == 1)
    }

    @Test("A step goes by what a tool of several actions was asked to do")
    func stepNames() {
        for (tool, action, name) in [
            ("mcp__ohm__memory", "remember", "memory_remember"), ("ohm__thread", "launch", "thread_launch"),
            ("watch", "pr_watch", "watch_pull_request"), ("watch", "start", "watch_background"),
            ("device", "tap", "device_act"), ("device", "open", "device_open"),
            ("browser_navigate", "reload", "browser_navigate"),
        ] {
            #expect(HarnessToolKind.stepName(tool, ["action": action]) == name)
        }
        #expect(HarnessToolKind.stepName("memory", ["query": "x"]) == "memory_recall")
        let shown = PiHarness.labelled(["code": "1", "display": #"{name:"Check the folder",description:"Look"}"#])
        #expect(shown?["intent"] as? String == "Check the folder")
        #expect(HarnessToolKind.stepName("memory", ["action": "remember"], server: "notes") == "memory")
    }
}
