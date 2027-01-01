import Darwin
import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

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
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-ndjson-\(UUID().uuidString)", isDirectory: true)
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
        try "#!/bin/sh\nexec /usr/bin/python3 '\(script.path)' \(mode)\n".write(
            to: url, atomically: true, encoding: .utf8)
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
        #expect(
            events.contains {
                if case .usage(let used) = $0 { used[.inputTokens] == 1 && used[.outputTokens] == 2 } else { false }
            })
        #expect(events.last == .completed(finalText: NDJSONFixture.big))
    }

    @Test("ACP delivers a >80 KB session/update and a session/prompt response the agent never newline-terminated")
    func acp() async throws {
        let fixture = try NDJSONFixture()
        defer { fixture.remove() }
        let events = await run(
            ACPHarness(
                executablePath: "/usr/bin/python3", arguments: [fixture.script.path, "acp"], idleTimeoutSeconds: 10,
                guardSetup: ACPGuard()))
        #expect(events == [.textDelta(NDJSONFixture.big), .completed(finalText: NDJSONFixture.big)])
    }
}
