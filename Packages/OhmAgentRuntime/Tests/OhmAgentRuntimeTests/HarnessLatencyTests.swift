import Darwin
import Foundation
import Synchronization
import Testing
@testable import OhmAgentRuntime

private func anthropicRunner(_ transport: MockHTTPTransport, dispatcher: AgentToolDispatcher) -> SwiftLiteRunnerHarness {
    SwiftLiteRunnerHarness(
        config: LiteEndpointConfig(
            provider: .anthropicMessages,
            baseURL: URL(string: "https://api.anthropic.com")!,
            model: "claude-sonnet-5-5",
            apiKey: "sk-test"
        ),
        dispatcher: dispatcher,
        transport: transport
    )
}

private func collect(_ stream: AsyncStream<HarnessEvent>) async -> [HarnessEvent] {
    var events: [HarnessEvent] = []
    for await event in stream { events.append(event) }
    return events
}

private func body(_ request: URLRequest) throws -> [String: Any] {
    let data = try #require(request.httpBody)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// Every `cache_control` marker in a request body, as the JSON paths that hold one.
private func cacheBreakpoints(in value: Any, path: String = "") -> [String] {
    if let dict = value as? [String: Any] {
        return dict.keys.sorted().flatMap { key in
            key == "cache_control" ? [path] : cacheBreakpoints(in: dict[key]!, path: "\(path).\(key)")
        }
    }
    if let array = value as? [Any] {
        return array.enumerated().flatMap { cacheBreakpoints(in: $1, path: "\(path)[\($0)]") }
    }
    return []
}

private func textTurn(_ text: String, usage: String = #"{"input_tokens":10}"#) -> LiteHTTPResponse {
    LiteHTTPResponse(statusCode: 200, lines: makeLineStream([
        #"data: {"type":"message_start","message":{"usage":\#(usage)}}"#,
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(text)"}}"#,
        #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":3}}"#
    ]))
}

private func toolTurn(_ calls: [(id: String, name: String, input: String)]) -> LiteHTTPResponse {
    var lines = [#"data: {"type":"message_start","message":{"usage":{"input_tokens":10}}}"#]
    for (index, call) in calls.enumerated() {
        lines.append(#"data: {"type":"content_block_start","index":\#(index),"content_block":{"type":"tool_use","id":"\#(call.id)","name":"\#(call.name)","input":{}}}"#)
        let escaped = String(data: try! JSONSerialization.data(withJSONObject: [call.input], options: []), encoding: .utf8)!.dropFirst().dropLast()
        lines.append(#"data: {"type":"content_block_delta","index":\#(index),"delta":{"type":"input_json_delta","partial_json":\#(escaped)}}"#)
    }
    lines.append(#"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":5}}"#)
    return LiteHTTPResponse(statusCode: 200, lines: makeLineStream(lines))
}

@Suite("Release-safe ordered concurrency")
struct ConcurrentMapTests {
    @Test("concurrentMap returns results in input order when completion order is reversed")
    func preservesOrderUnderReversedCompletion() async {
        let inputs = Array(0..<12)
        let inFlight = Mutex((now: 0, peak: 0))
        let results = await inputs.concurrentMap { value -> String in
            inFlight.withLock { $0.now += 1; $0.peak = max($0.peak, $0.now) }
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
}

@Suite("SwiftLite latency: parallel order, prompt caching, warm resume")
struct SwiftLiteLatencyTests {
    @Test("Parallel browser_open results stay paired with their calls despite uneven page-load delays")
    func parallelToolOrdering() async throws {
        let bridge = MockBrowserBridge()
        await bridge.setIODelay(.milliseconds(60))
        await bridge.setOverlapBarrier(3)
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let urls = ["https://swift.org/slow", "https://a.example/fast", "https://b.example/fast"]
        let turn = Mutex(0)
        let transport = MockHTTPTransport { _ in
            let n = turn.withLock { $0 += 1; return $0 }
            guard n == 1 else { return textTurn("Opened.") }
            return toolTurn(urls.enumerated().map { index, url in
                ("toolu_\(index)", "browser_open", #"{"url":"\#(url)","background":true,"returnSnapshot":false}"#)
            })
        }
        let events = await collect(await anthropicRunner(transport, dispatcher: dispatcher).start(request: HarnessRequest(prompt: "Open three")))
        #expect(events.last == .completed(finalText: "Opened."))
        #expect(await bridge.peakConcurrentOpens == 3, "the three opens overlapped")

        let lastRequest = try #require(transport.requests.last)
        let messages = try #require(try body(lastRequest)["messages"] as? [[String: Any]])
        let results = try #require(messages.last?["content"] as? [[String: Any]])
        #expect(results.map { $0["tool_use_id"] as? String } == ["toolu_0", "toolu_1", "toolu_2"])
        for (result, url) in zip(results, urls) {
            #expect(result["is_error"] == nil)
            #expect((result["content"] as? String)?.replacingOccurrences(of: "\\/", with: "/").contains(url) == true)
        }
    }

    @Test("Anthropic requests carry at most 4 cache breakpoints that roll forward across tool loops and resumed turns")
    func cacheControlWireFormat() async throws {
        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge())
        let turn = Mutex(0)
        let transport = MockHTTPTransport { _ in
            let n = turn.withLock { $0 += 1; return $0 }
            switch n {
            case 1: return toolTurn([("toolu_1", "skills_list", "{}")])
            case 2: return toolTurn([("toolu_2", "skills_show", #"{"name":"github"}"#), ("toolu_3", "skills_list", #"{"x":1}"#)])
            case 3: return textTurn("First answer.", usage: #"{"input_tokens":7,"cache_creation_input_tokens":2000,"cache_read_input_tokens":0}"#)
            default: return textTurn("Second answer.", usage: #"{"input_tokens":9,"cache_creation_input_tokens":40,"cache_read_input_tokens":2100}"#)
            }
        }
        let runner = anthropicRunner(transport, dispatcher: dispatcher)
        let session = UUID()
        let first = await collect(await runner.start(request: HarnessRequest(
            sessionID: session, prompt: "List then show", systemPrompt: "Be brief.", persistSession: true
        )))
        #expect(first.last == .completed(finalText: "First answer."))
        // Cached prompt tokens count as input, like the Claude Code harness.
        #expect(first.contains(.usage(inputTokens: 10 + 10 + 2007, outputTokens: 13, costMicros: 0)))

        let second = await collect(await runner.start(request: HarnessRequest(
            sessionID: session, prompt: "And again", systemPrompt: "Be brief.", resumeSessionID: session.uuidString, persistSession: true
        )))
        #expect(second.contains(.usage(inputTokens: 2149, outputTokens: 3, costMicros: 0)))

        #expect(transport.requests.count == 4)
        let toolCount = AgentToolCatalog.allTools.count
        var firstToolsSuffix: Data?
        for request in transport.requests {
            let json = try body(request)
            let messages = try #require(json["messages"] as? [[String: Any]])
            let lastIndex = messages.count - 1
            let lastBlockCount = try #require(messages[lastIndex]["content"] as? [[String: Any]]).count
            let breakpoints = cacheBreakpoints(in: json)
            #expect(breakpoints.count <= 4)
            #expect(breakpoints == [
                ".messages[\(lastIndex)].content[\(lastBlockCount - 1)]",
                ".system[0]",
                ".tools[\(toolCount - 1)]"
            ])
            // Sorted keys put `tools` last; its bytes (the largest cached block) are identical on every request.
            let raw = try #require(request.httpBody)
            let toolsSuffix = Data(raw[try #require(raw.range(of: Data(#""tools":["#.utf8))).lowerBound...])
            if let firstToolsSuffix { #expect(toolsSuffix == firstToolsSuffix) }
            firstToolsSuffix = firstToolsSuffix ?? toolsSuffix
        }
    }

    @Test("Warm follow-ups resume in memory by session ID; Private Space, unpersisted turns and stop() keep nothing")
    func warmMultiTurnResume() async throws {
        let dispatcher = AgentToolDispatcher(bridge: MockBrowserBridge())
        let transport = MockHTTPTransport { request in
            let messages = (try? body(request))?["messages"] as? [[String: Any]] ?? []
            return textTurn("Answer \(messages.count)")
        }
        let runner = anthropicRunner(transport, dispatcher: dispatcher)
        let session = UUID()
        _ = await collect(await runner.start(request: HarnessRequest(sessionID: session, prompt: "Who wrote Swift?", persistSession: true)))
        #expect(await runner.keptConversationIDs == [session.uuidString])

        let followUp = await collect(await runner.start(request: HarnessRequest(
            sessionID: session, prompt: "When?", resumeSessionID: session.uuidString, persistSession: true
        )))
        #expect(followUp.last == .completed(finalText: "Answer 3"))
        let lastRequest = try #require(transport.requests.last)
        let resumed = try #require(try body(lastRequest)["messages"] as? [[String: Any]])
        #expect(resumed.map { $0["role"] as? String } == ["user", "assistant", "user"])
        #expect(resumed[0]["content"] as? String == "Who wrote Swift?")
        #expect(resumed[1]["content"] as? String == "Answer 1")

        // Private Space clamps both persist and resume: the same IDs neither read nor write history.
        let privateTurn = await collect(await runner.start(request: HarnessRequest(
            sessionID: UUID(), prompt: "Secret", policyContext: AgentPolicyContext(isPrivateSpace: true),
            resumeSessionID: session.uuidString, persistSession: true
        )))
        #expect(privateTurn.last == .completed(finalText: "Answer 1"))
        #expect(await runner.keptConversationIDs == [session.uuidString])

        // An unpersisted turn (ephemeral window) stores nothing either.
        _ = await collect(await runner.start(request: HarnessRequest(prompt: "Ephemeral")))
        #expect(await runner.keptConversationIDs == [session.uuidString])

        // LRU eviction bounds the number of kept conversations.
        for _ in 0..<SwiftLiteRunnerHarness.maxConversations {
            _ = await collect(await runner.start(request: HarnessRequest(prompt: "Fill", persistSession: true)))
        }
        #expect(await runner.keptConversationIDs.count == SwiftLiteRunnerHarness.maxConversations)
        #expect(await runner.keptConversationIDs.contains(session.uuidString) == false)

        await runner.stop()
        #expect(await runner.keptConversationIDs.isEmpty)
    }
}

/// A stdio ACP agent with modes: `ok` (echoes its PID, asks permission on prompts containing "permit"),
/// `early` (writes to stderr and exits on initialize), `hang-init` (never answers initialize).
private struct ScriptedACPAgent {
    let directory: URL
    let log: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-acp-latency-\(UUID().uuidString)", isDirectory: true)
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
            idleTimeoutSeconds: idleTimeout
        )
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

        let first = await collect(await harness.start(request: HarnessRequest(prompt: "Turn one", systemPrompt: "Ohm", persistSession: true)))
        let second = await collect(await harness.start(request: HarnessRequest(prompt: "Turn two permit", persistSession: true)))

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
    func fullAccessAllowsPermission() {
        let request: [String: Any] = ["toolCall": ["kind": "execute"], "options": [["optionId": "go", "kind": "allow_once"]]]
        let reply = ACPHarness.reply(toAgentRequest: "session/request_permission", id: 9, params: request, permissionMode: .fullAccess)
        #expect(NSDictionary(dictionary: reply["result"] as? [String: Any] ?? [:])
            .isEqual(to: ["outcome": ["outcome": "selected", "optionId": "go"]]))
        let unknown = ACPHarness.reply(toAgentRequest: "fs/read_text_file", id: "x", params: nil, permissionMode: .fullAccess)
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test("Guard allows only read-only permission kinds and rejects unknown ones")
    func guardRejectsUnknownPermissionKinds() {
        func outcome(_ kind: String?, _ mode: HarnessPermissionMode) -> String? {
            var toolCall: [String: Any] = ["toolCallId": "t"]
            if let kind { toolCall["kind"] = kind }
            let params: [String: Any] = [
                "toolCall": toolCall,
                "options": [["optionId": "yes", "kind": "allow_once"], ["optionId": "no", "kind": "reject_once"]],
            ]
            let reply = ACPHarness.reply(
                toAgentRequest: "session/request_permission", id: 1, params: params, permissionMode: mode)
            return ((reply["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String
        }
        for kind in ["read", "search", "fetch", "think", "Read"] {
            #expect(outcome(kind, .guardMode) == "yes", "\(kind)")
        }
        for kind in ["edit", "write", "delete", "move", "execute", "other", "switch_mode", "", nil] as [String?] {
            #expect(outcome(kind, .guardMode) == "no", "\(kind ?? "nil")")
            #expect(outcome(kind, .fullAccess) == "yes")
        }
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
}
