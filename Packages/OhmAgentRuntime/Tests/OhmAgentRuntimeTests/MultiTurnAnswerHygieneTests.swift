import Darwin
import Foundation
import Synchronization
import Testing
@testable import OhmAgentRuntime

/// Runs `harness` against a fake CLI that prints `lines` (one JSON object per line) and exits.
func runFakeCLI(_ lines: [String], _ makeHarness: (String) -> some HarnessTransport) async throws -> [HarnessEvent] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-hygiene-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let output = dir.appendingPathComponent("out.jsonl")
    try (lines.joined(separator: "\n") + "\n").write(to: output, atomically: true, encoding: .utf8)
    let cli = dir.appendingPathComponent("cli")
    try "#!/bin/sh\ncat '\(output.path)'\n".write(to: cli, atomically: true, encoding: .utf8)
    chmod(cli.path, 0o755)
    let harness = makeHarness(cli.path)  // The stream task holds the harness weakly.
    var events: [HarnessEvent] = []
    for await event in await harness.start(request: HarnessRequest(prompt: "Go")) { events.append(event) }
    return events
}

private func deltas(_ events: [HarnessEvent]) -> [String] {
    events.compactMap { if case .textDelta(let text) = $0 { text } else { nil } }
}

private func claudeDelta(_ text: String) -> String {
    #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(text)"}}}"#
}

private func claudeAssistant(text: String, toolUseID: String? = nil) -> String {
    let tool = toolUseID.map { #",{"type":"tool_use","id":"\#($0)","name":"mcp__ohm__browser_read","input":{}}"# } ?? ""
    return #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(text)"}\#(tool)]}}"#
}

private func claudeToolResult(_ id: String) -> String {
    #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"\#(id)","type":"tool_result","content":"{}","is_error":false}]}}"#
}

private func claudeResult(_ text: String) -> String {
    #"{"type":"result","result":"\#(text)","total_cost_usd":0.01,"usage":{"input_tokens":10,"output_tokens":2}}"#
}

@Suite("Multi-tool turns stream and complete with only the final answer", .serialized)
struct MultiTurnAnswerHygieneTests {
    @Test("Claude Code: pre-tool narration beside a tool_use never becomes the streamed or final answer")
    func claudeNarrationBesideToolUse() async throws {
        let events = try await runFakeCLI([
            claudeAssistant(text: "Refs shifted; check table.", toolUseID: "toolu_1"),
            claudeToolResult("toolu_1"),
            claudeAssistant(text: "Jensen first, Jackson last"),
            claudeResult("Jensen first, Jackson last")
        ]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(deltas(events) == ["Jensen first, Jackson last"])
        #expect(events.contains(.toolCallStarted(name: "mcp__ohm__browser_read", callID: "toolu_1")))
        #expect(events.last == .completed(finalText: "Jensen first, Jackson last"))
    }

    @Test("Claude Code: partial deltas before a tool_use reset, so the final answer streams once and completes clean")
    func claudePartialDeltasBeforeToolUse() async throws {
        let events = try await runFakeCLI([
            claudeDelta("Refs shifted; "), claudeDelta("check table."),
            claudeAssistant(text: "Refs shifted; check table.", toolUseID: "toolu_1"),
            claudeToolResult("toolu_1"),
            claudeDelta("Jensen first, "), claudeDelta("Jackson last"),
            claudeAssistant(text: "Jensen first, Jackson last"),
            claudeResult("Jensen first, Jackson last")
        ]) { ClaudeCodeHarness(executablePath: $0) }
        // Narration already streamed live can't be unsent; the answer after the tool streams exactly once.
        #expect(deltas(events) == ["Refs shifted; ", "check table.", "Jensen first, ", "Jackson last"])
        #expect(events.last == .completed(finalText: "Jensen first, Jackson last"))
    }

    @Test("Claude Code: a tool-free turn streams token by token with no duplicate from assistant or result")
    func claudeSingleTurnStreaming() async throws {
        let events = try await runFakeCLI([
            claudeDelta("Hel"), claudeDelta("lo"),
            claudeAssistant(text: "Hello"),
            claudeResult("Hello")
        ]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(deltas(events) == ["Hel", "lo"])
        #expect(events.last == .completed(finalText: "Hello"))
    }

    @Test("Claude Code: a final turn with no text block still streams the result text")
    func claudeResultOnlyFinalAnswer() async throws {
        let events = try await runFakeCLI([
            claudeAssistant(text: "Looking.", toolUseID: "toolu_1"),
            claudeToolResult("toolu_1"),
            claudeResult("42")
        ]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(deltas(events) == ["42"])
        #expect(events.last == .completed(finalText: "42"))
    }

    @Test("Codex: commentary before a tool call is dropped from the final answer")
    func codexCommentaryBetweenToolCalls() async throws {
        let events = try await runFakeCLI([
            #"{"type":"item.completed","item":{"id":"i0","type":"agent_message","text":"Let me check the table."}}"#,
            #"{"type":"item.started","item":{"id":"i1","type":"mcp_tool_call","tool":"browser_read","status":"in_progress"}}"#,
            #"{"type":"item.completed","item":{"id":"i1","type":"mcp_tool_call","tool":"browser_read","status":"completed"}}"#,
            #"{"type":"item.completed","item":{"id":"i2","type":"agent_message","text":"Jensen first, Jackson last"}}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":2}}"#
        ]) { CodexHarness(executablePath: $0) }
        #expect(deltas(events) == ["Let me check the table.", "Jensen first, Jackson last"])
        #expect(events.last == .completed(finalText: "Jensen first, Jackson last"))
    }

    @Test("SwiftLite: a planning sentence beside tool calls is not glued onto the next iteration's answer")
    func swiftLitePlanningSentence() async throws {
        let anthropicTool = [
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Let me check..."}}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"skills_list","input":{}}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":3}}"#
        ]
        let anthropicAnswer = [#"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"The answer is 42"}}"#]
        let openAITool = [
            #"data: {"choices":[{"delta":{"content":"Let me check..."}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"skills_list","arguments":"{}"}}]}}]}"#,
            "data: [DONE]"
        ]
        let openAIAnswer = [#"data: {"choices":[{"delta":{"content":"The answer is 42"}}]}"#, "data: [DONE]"]
        for (provider, turns) in [(LiteProviderKind.anthropicMessages, [anthropicTool, anthropicAnswer]), (.openAIChatCompletions, [openAITool, openAIAnswer])] {
            let next = Mutex(0)
            let transport = MockHTTPTransport { _ in
                let index = next.withLock { index in
                    defer { index += 1 }
                    return min(index, turns.count - 1)
                }
                return LiteHTTPResponse(statusCode: 200, lines: makeLineStream(turns[index]))
            }
            let harness = SwiftLiteRunnerHarness(
                config: LiteEndpointConfig(provider: provider, baseURL: URL(string: "https://api.example.com")!, model: "m", apiKey: "sk-test"),
                dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()),
                transport: transport
            )
            var events: [HarnessEvent] = []
            for await event in await harness.start(request: HarnessRequest(prompt: "Go")) { events.append(event) }
            #expect(events.contains(.toolCallStarted(name: "skills_list", callID: provider == .anthropicMessages ? "toolu_1" : "call_1")))
            #expect(events.last == .completed(finalText: "The answer is 42"), "\(provider)")
        }
    }
}
