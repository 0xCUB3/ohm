import Darwin
import Foundation
import Synchronization
import Testing
@testable import OhmAgentRuntime

// MARK: - SwiftLite helpers

private let fastRetry = LiteRetryPolicy(maxRetries: 2, baseDelay: 0.001, maxDelay: 0.01)

private func runner(
    _ provider: LiteProviderKind,
    _ transport: MockHTTPTransport,
    apiKey: String = "sk-test",
    retry: LiteRetryPolicy = fastRetry
) -> SwiftLiteRunnerHarness {
    SwiftLiteRunnerHarness(
        config: LiteEndpointConfig(provider: provider, baseURL: URL(string: "https://api.example.com")!, model: "m", apiKey: apiKey),
        dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()),
        transport: transport,
        retryPolicy: retry
    )
}

/// A transport answering the n-th request with `responses[n]` (the last one repeats).
private func sequenced(_ responses: [@Sendable () -> LiteHTTPResponse]) -> MockHTTPTransport {
    let next = Mutex(0)
    return MockHTTPTransport { _ in
        let index = next.withLock { index in
            defer { index += 1 }
            return min(index, responses.count - 1)
        }
        return responses[index]()
    }
}

private func reply(_ status: Int, headers: [String: String] = [:], _ lines: [String]) -> @Sendable () -> LiteHTTPResponse {
    { LiteHTTPResponse(statusCode: status, headers: headers, lines: makeLineStream(lines)) }
}

private func reply(_ lines: [String]) -> @Sendable () -> LiteHTTPResponse { reply(200, lines) }

private func anthropicText(_ text: String) -> @Sendable () -> LiteHTTPResponse {
    reply([
        #"data: {"type":"message_start","message":{"usage":{"input_tokens":4}}}"#,
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(text)"}}"#,
        #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}"#
    ])
}

private func openAIText(_ text: String) -> @Sendable () -> LiteHTTPResponse {
    reply([#"data: {"choices":[{"delta":{"content":"\#(text)"}}]}"#, "data: [DONE]"])
}

private func events(_ harness: SwiftLiteRunnerHarness, _ prompt: String = "Go") async -> [HarnessEvent] {
    var events: [HarnessEvent] = []
    for await event in await harness.start(request: HarnessRequest(prompt: prompt)) { events.append(event) }
    return events
}

private func failure(_ events: [HarnessEvent]) -> String? {
    events.lazy.compactMap { if case .failed(let message) = $0 { message } else { nil } }.first
}

private func body(_ request: URLRequest) throws -> [String: Any] {
    let data = try #require(request.httpBody)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private let overloadedBody = #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#

@Suite("SwiftLite transient retries and stream assembly")
struct SwiftLiteStreamingReliabilityTests {
    @Test("HTTP 429 with Retry-After and Anthropic 529 overloaded each succeed on the second attempt")
    func transientStatusRetries() async throws {
        let openAI = sequenced([reply(429, headers: ["Retry-After": "0"], [#"{"error":{"message":"Rate limit reached","code":"rate_limit_exceeded"}}"#]), openAIText("ok 😀")])
        let openAIEvents = await events(runner(.openAIChatCompletions, openAI))
        #expect(openAI.requests.count == 2)
        #expect(failure(openAIEvents) == nil)
        #expect(openAIEvents.last == .completed(finalText: "ok 😀"))

        let anthropic = sequenced([reply(529, [overloadedBody]), anthropicText("東京 ✅")])
        let anthropicEvents = await events(runner(.anthropicMessages, anthropic))
        #expect(anthropic.requests.count == 2)
        #expect(anthropicEvents.filter { if case .textDelta = $0 { true } else { false } } == [.textDelta("東京 ✅")])
        #expect(anthropicEvents.last == .completed(finalText: "東京 ✅"))
    }

    @Test("Retry-After is honored end to end and clamped to 5 s; backoff is jittered exponential")
    func retryAfterHonored() async throws {
        let transport = sequenced([reply(503, headers: ["retry-after-ms": "150"], ["busy"]), openAIText("ok")])
        let started = ContinuousClock.now
        let result = await events(runner(.openAIChatCompletions, transport, retry: .standard))
        #expect(ContinuousClock.now - started >= .milliseconds(150))
        #expect(result.last == .completed(finalText: "ok"))

        let policy = LiteRetryPolicy.standard
        #expect(policy.delay(attempt: 0, retryAfter: 2) == 2)
        #expect(policy.delay(attempt: 0, retryAfter: 30) == 5)
        #expect((0.5...1.0).contains(policy.delay(attempt: 1, retryAfter: nil)))
        #expect(LiteRetryPolicy.retryAfter(["retry-after-ms": "1500"]) == 1.5)
        #expect(LiteRetryPolicy.retryAfter(["retry-after": " 3 "]) == 3)
        #expect(LiteRetryPolicy.retryAfter(["retry-after": "Wed, 21 Oct 2015 07:28:00 GMT"]) == nil)
    }

    @Test("HTTP 401 fails at once with status and provider message, never retried, key redacted")
    func authFailureNotRetried() async throws {
        let key = "sk-ant-secret-1234567890"
        let transport = sequenced([reply(401, [#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key \#(key)"}}"#])])
        let result = await events(runner(.anthropicMessages, transport, apiKey: key))
        #expect(transport.requests.count == 1)
        #expect(failure(result) == "HTTP 401: authentication_error: invalid x-api-key [redacted]")
    }

    @Test("Persistent 503 gives up after two retries with an actionable message")
    func retriesExhausted() async throws {
        let transport = sequenced([reply(503, ["upstream connect error"])])
        let result = await events(runner(.openAIResponses, transport))
        #expect(transport.requests.count == 3)
        #expect(failure(result) == "HTTP 503: upstream connect error (after 2 retries)")
    }

    @Test("An in-stream overloaded error retries before any text, and fails without retrying after text")
    func inStreamOverloaded() async throws {
        let errorFrame = ["event: error", "data: \(overloadedBody)"]
        let early = sequenced([reply(errorFrame), anthropicText("done")])
        #expect(await events(runner(.anthropicMessages, early)).last == .completed(finalText: "done"))
        #expect(early.requests.count == 2)

        let late = sequenced([reply([#"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"partial"}}"#] + errorFrame)])
        let result = await events(runner(.anthropicMessages, late))
        #expect(late.requests.count == 1)
        #expect(result == [.textDelta("partial"), .failed(message: "anthropicMessages stream error: overloaded_error: Overloaded")])
    }

    @Test("stop() during a Retry-After backoff ends the turn promptly without another request")
    func cancelDuringBackoff() async throws {
        let transport = sequenced([reply(429, headers: ["Retry-After": "5"], ["slow down"])])
        let harness = runner(.openAIChatCompletions, transport, retry: .standard)
        let stream = await harness.start(request: HarnessRequest(prompt: "Go"))
        while transport.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let started = ContinuousClock.now
        await harness.stop()
        var result: [HarnessEvent] = []
        for await event in stream { result.append(event) }
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(result.isEmpty)
        #expect(transport.requests.count == 1)
    }

    @Test("Anthropic: interleaved text and tool_use blocks with empty and CJK/emoji-split partial_json assemble intact")
    func anthropicToolJSONAssembly() async throws {
        let transport = sequenced([
            reply([
                "event: message_start",
                #"data: {"type":"message_start","message":{"usage":{"input_tokens":5}}}"#,
                "",
                #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
                #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Opening 東京 😀"}}"#,
                #"data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_9","name":"browser_open","input":{}}}"#,
                #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":""}}"#,
                #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"url\": \"https://ex"}}"#,
                #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" …"}}"#,
                #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"ample.com/東"}}"#,
                #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"京?q=😀\"}"}}"#,
                #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":9}}"#
            ]),
            anthropicText("done ✅")
        ])
        let result = await events(runner(.anthropicMessages, transport))
        #expect(result.last == .completed(finalText: "done ✅"))
        #expect(result.contains(.toolCallStarted(name: "browser_open", callID: "toolu_9")))

        let messages = try #require(try body(transport.requests[1])["messages"] as? [[String: Any]])
        let assistant = try #require(messages.first { ($0["role"] as? String) == "assistant" }?["content"] as? [[String: Any]])
        let toolUse = try #require(assistant.first { ($0["type"] as? String) == "tool_use" })
        #expect((toolUse["input"] as? [String: String]) == ["url": "https://example.com/東京?q=😀"])
        #expect((assistant.first?["text"] as? String) == "Opening 東京 😀 …")
    }

    @Test("OpenAI: tool_call deltas with null ids, a repeated name and empty arguments assemble into one call")
    func openAIToolJSONAssembly() async throws {
        let transport = sequenced([
            reply([
                #"data: {"choices":[{"delta":{"role":"assistant","content":"Hi 😀"}}]}"#,
                #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"browser_open","arguments":""}}]}}]}"#,
                #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":null,"function":{"name":"browser_open","arguments":"{\"url\":\"https://example.com/例"}}]}}]}"#,
                #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"え\u2028\"}"}}]}}]}"#,
                #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#,
                "data: [DONE]"
            ]),
            openAIText("完了")
        ])
        let result = await events(runner(.openAIChatCompletions, transport))
        #expect(result.last == .completed(finalText: "完了"))

        let messages = try #require(try body(transport.requests[1])["messages"] as? [[String: Any]])
        let call = try #require((messages.first { $0["tool_calls"] != nil }?["tool_calls"] as? [[String: Any]])?.first)
        let function = try #require(call["function"] as? [String: String])
        #expect(call["id"] as? String == "call_1")
        #expect(function["name"] == "browser_open")
        #expect(function["arguments"] == "{\"url\":\"https://example.com/例え\u{2028}\"}")
    }
}

// MARK: - URLSession transport framing

/// Serves one fixed SSE body in chunks that split a 4-byte emoji and a raw U+2028, so the real
/// `EphemeralURLSessionTransport` line framing is exercised without a network.
private final class ChunkedSSEProtocol: URLProtocol {
    static let body = Array("event: x\r\ndata: {\"t\":\"a😀\u{2028}b\"}\r\n\r\ndata: tail".utf8)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "3"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let emoji = Self.body.firstIndex(of: 0xF0)!
        let lineSeparator = Self.body.firstIndex(of: 0xE2)!
        for range in [0..<(emoji + 2), (emoji + 2)..<(lineSeparator + 1), (lineSeparator + 1)..<Self.body.count] {
            client?.urlProtocol(self, didLoad: Data(Self.body[range]))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("SwiftLite URLSession line framing")
struct EphemeralTransportFramingTests {
    @Test("Lines split only at \\n: chunk-split emoji and raw U+2028 stay whole, blank and unterminated lines survive")
    func framing() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedSSEProtocol.self]
        let transport = EphemeralURLSessionTransport(configuration: config)
        let response = try await transport.stream(URLRequest(url: URL(string: "https://stub.invalid/v1")!))
        var lines: [String] = []
        for try await line in response.lines { lines.append(line) }
        #expect(response.statusCode == 429)
        #expect(LiteRetryPolicy.retryAfter(response.headers) == 3)
        #expect(lines == ["event: x\r", "data: {\"t\":\"a😀\u{2028}b\"}\r", "\r", "data: tail"])
    }
}

// MARK: - Subprocess NDJSON

@Suite("NDJSON line buffer")
struct LineBufferTests {
    @Test("Byte-at-a-time feed reassembles split codepoints, empty lines and a >80 KB line; remainder flushes once")
    func byteAtATime() {
        let big = String(repeating: "😀東京🚀", count: 6_000)
        let input = Array("a😀\n\n\(big)\nlast 東".utf8)
        var buffer = LineBuffer()
        var lines: [String] = []
        for byte in input {
            buffer.append(CollectionOfOne(byte))
            while let line = buffer.nextLine() { lines.append(String(decoding: line, as: UTF8.self)) }
        }
        #expect(lines == ["a😀", "", big])
        #expect(buffer.takeRemainder().map { String(decoding: $0, as: UTF8.self) } == "last 東")
        #expect(buffer.takeRemainder() == nil)
    }
}

/// A python emitter shared by the Claude, Codex and ACP fixtures: its final event is a >80 KB line of emoji, CJK and
/// U+2028, written in 4093-byte pieces (so reads split codepoints) with no trailing newline before EOF.
private struct NDJSONFixture {
    static let big = String(repeating: "😀東京🚀\u{2028}", count: 6_000)
    let dir: URL
    let script: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-ndjson-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        script = dir.appendingPathComponent("emit.py")
        try #"""
        import json, sys, time
        BIG = "😀東京🚀\u2028" * 6000

        def emit(*events):
            data = "\n".join(json.dumps(e, ensure_ascii=False) for e in events).encode()
            for i in range(0, len(data), 4093):
                sys.stdout.buffer.write(data[i:i + 4093])
                sys.stdout.buffer.flush()
                time.sleep(0.001)

        mode = sys.argv[1]
        if mode == "claude":
            emit({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": BIG}}},
                 {"type": "result", "result": BIG + "!"})
        elif mode == "codex":
            emit({"type": "thread.started", "thread_id": "t1"},
                 {"type": "item.completed", "item": {"type": "agent_message", "text": BIG}},
                 {"type": "turn.completed", "usage": {"input_tokens": 1, "output_tokens": 2}})
        else:
            for raw in sys.stdin:
                req = json.loads(raw)
                rid, method = req.get("id"), req.get("method")
                if method == "initialize":
                    print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {}}), flush=True)
                elif method == "session/new":
                    print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "s1"}}), flush=True)
                elif method == "session/prompt":
                    emit({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": BIG}}}},
                         {"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn", "note": BIG}})
                    sys.exit(0)
        """#.write(to: script, atomically: true, encoding: .utf8)
    }

    /// A fake CLI binary that runs the emitter in `mode`, ignoring the harness's arguments.
    func wrapper(_ mode: String) throws -> String {
        let url = dir.appendingPathComponent(mode)
        try "#!/bin/sh\nexec /usr/bin/python3 '\(script.path)' \(mode)\n".write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        return url.path
    }

    func remove() { try? FileManager.default.removeItem(at: dir) }
}

private func run(_ harness: some HarnessTransport) async -> [HarnessEvent] {
    var events: [HarnessEvent] = []
    for await event in await harness.start(request: HarnessRequest(prompt: "Go")) { events.append(event) }
    return events
}

@Suite("Subprocess harness NDJSON: large lines, split UTF-8, unterminated final event", .serialized)
struct SubprocessNDJSONTests {
    @Test("Claude Code delivers a >80 KB delta and a final result line with no trailing newline")
    func claude() async throws {
        let fixture = try NDJSONFixture()
        defer { fixture.remove() }
        let events = await run(ClaudeCodeHarness(executablePath: try fixture.wrapper("claude")))
        #expect(events.first == .textDelta(NDJSONFixture.big))
        #expect(events.last == .completed(finalText: NDJSONFixture.big + "!"))
    }

    @Test("Codex delivers a >80 KB agent message and an unterminated turn.completed")
    func codex() async throws {
        let fixture = try NDJSONFixture()
        defer { fixture.remove() }
        let events = await run(CodexHarness(executablePath: try fixture.wrapper("codex")))
        #expect(events.contains(.textDelta(NDJSONFixture.big)))
        // Usage rides only on the unterminated `turn.completed`; exit status 0 alone would still complete.
        #expect(events.contains { if case .usage(1, 2, _) = $0 { true } else { false } })
        #expect(events.last == .completed(finalText: NDJSONFixture.big))
    }

    @Test("ACP delivers a >80 KB session/update and a session/prompt response the agent never newline-terminated")
    func acp() async throws {
        let fixture = try NDJSONFixture()
        defer { fixture.remove() }
        let events = await run(ACPHarness(executablePath: "/usr/bin/python3", arguments: [fixture.script.path, "acp"], idleTimeoutSeconds: 10))
        #expect(events == [.textDelta(NDJSONFixture.big), .completed(finalText: NDJSONFixture.big)])
    }
}
