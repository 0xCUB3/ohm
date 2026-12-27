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
    @Test("Claude Code: narration that didn't stream is told before its tool, and stays out of the final answer")
    func claudeNarrationBesideToolUse() async throws {
        let events = try await runFakeCLI([
            claudeAssistant(text: "Refs shifted; check table.", toolUseID: "toolu_1"),
            claudeToolResult("toolu_1"),
            claudeAssistant(text: "Jensen first, Jackson last"),
            claudeResult("Jensen first, Jackson last"),
        ]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(deltas(events) == ["Refs shifted; check table.", "Jensen first, Jackson last"])
        let told = try #require(events.firstIndex(of: .textDelta("Refs shifted; check table.")))
        let started = try #require(
            events.firstIndex(of: .toolCallStarted(name: "browser_read", callID: "toolu_1")))
        #expect(told < started)
        #expect(events.last == .completed(finalText: "Jensen first, Jackson last"))
    }

    @Test("Claude Code: partial deltas before a tool_use reset, so the final answer streams once and completes clean")
    func claudePartialDeltasBeforeToolUse() async throws {
        let events = try await runFakeCLI([
            claudeDelta("Refs shifted; "),
            claudeAssistant(text: "Refs shifted; check table.", toolUseID: "toolu_1"),
            claudeToolResult("toolu_1"),
            claudeDelta("Jensen first, "), claudeDelta("Jackson last"),
            claudeAssistant(text: "Jensen first, Jackson last"),
            claudeResult("Jensen first, Jackson last"),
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
            claudeResult("Hello"),
        ]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(deltas(events) == ["Hel", "lo"])
        #expect(events.last == .completed(finalText: "Hello"))
    }

    @Test("Claude Code: a final turn with no text block still streams the result text")
    func claudeResultOnlyFinalAnswer() async throws {
        let events = try await runFakeCLI([
            claudeAssistant(text: "Looking.", toolUseID: "toolu_1"),
            claudeToolResult("toolu_1"),
            claudeResult("42"),
        ]) { ClaudeCodeHarness(executablePath: $0) }
        #expect(deltas(events) == ["Looking.", "42"])
        #expect(events.last == .completed(finalText: "42"))
    }

    @Test("Pi streams partial messages and finishes each one before the next tool")
    func piPartialMessages() {
        var turn = PiHarness.TurnOutput()
        let partial = turn.events(from: [
            "type": "message_update", "assistantMessageEvent": ["type": "text_delta", "delta": "First"],
        ])
        #expect(partial == [.textDelta("First")])
        func end(_ text: String) -> [HarnessEvent] {
            turn.events(from: [
                "type": "message_end",
                "message": ["role": "assistant", "content": [["type": "text", "text": text]]],
            ])
        }
        #expect(end("First check.") == [.textDelta(" check.")])
        _ = turn.events(from: ["type": "tool_execution_start", "toolCallId": "a", "toolName": "read"])
        #expect(end("Done.") == [.textDelta("Done.")])
        #expect(turn.outcome == .completed(finalText: "Done."))
    }

    @Test("Codex: commentary before a tool call is dropped from the final answer")
    func codexCommentaryBetweenToolCalls() async throws {
        let events = try await runFakeCLI([
            #"{"type":"item.updated","item":{"id":"i0","type":"agent_message","phase":"commentary","text":"Let me "}}"#,
            #"{"type":"item.completed","item":{"id":"i0","type":"agent_message","phase":"commentary","text":"Let me check the table."}}"#,
            #"{"type":"item.started","item":{"id":"i1","type":"mcp_tool_call","tool":"browser_read","status":"in_progress"}}"#,
            #"{"type":"item.completed","item":{"id":"i1","type":"mcp_tool_call","tool":"browser_read","status":"completed"}}"#,
            #"{"type":"item.completed","item":{"id":"i2","type":"agent_message","text":"Jensen first, Jackson last"}}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":2}}"#,
        ]) { CodexHarness(executablePath: $0) }
        #expect(deltas(events) == ["Let me ", "check the table.", "Jensen first, Jackson last"])
        #expect(events.last == .completed(finalText: "Jensen first, Jackson last"))
    }

    @Test("Codex app-server: commentary streams as prose and stays out of the final answer")
    func codexAppServerCommentaryStreamsAsProse() {
        var state = CodexHarness.AppServerTurnState()
        let started = state.processNotification(
            method: "item/started",
            params: ["item": ["id": "c1", "type": "agentMessage", "phase": "commentary"]])
        #expect(started.isEmpty)

        let delta = state.processNotification(
            method: "item/agentMessage/delta",
            params: ["itemId": "c1", "delta": "Checking the table first."])
        #expect(delta == [.textDelta("Checking the table first.")])

        let completed = state.processNotification(
            method: "item/completed",
            params: [
                "item": [
                    "id": "c1", "type": "agentMessage", "phase": "commentary", "text": "Checking the table first.",
                ]
            ])
        #expect(completed.isEmpty)
        #expect(state.finalText.isEmpty)

        _ = state.processNotification(
            method: "item/started", params: ["item": ["type": "commandExecution", "id": "tool", "command": "ls"]])
        let finalCompleted = state.processNotification(
            method: "item/completed",
            params: ["item": ["id": "f1", "type": "agentMessage", "phase": "final_answer", "text": "42"]])
        #expect(finalCompleted == [.textDelta("42")])
        #expect(state.finalText == "42")
    }

    @Test("Codex app-server: a picture comes whole however large its line is, and is part of the answer")
    func codexAppServerPictureIsPartOfTheAnswer() throws {
        let item: [String: Any] = [
            "id": "p1", "type": "imageGeneration", "status": "completed", "revisedPrompt": "A [small] robot",
            "savedPath": "/tmp/made pictures/p1.png", "result": String(repeating: "A", count: 6_000_000),
        ]
        var lines = LineBuffer()
        lines.append(try JSONSerialization.data(withJSONObject: item) + Data([0x0A]))
        let next = lines.nextLine()
        let line = try #require(next)
        let read = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])

        var state = CodexHarness.AppServerTurnState()
        let shown = state.processNotification(method: "item/completed", params: ["item": read])
        let picture = "![A small robot](/tmp/made%20pictures/p1.png)"
        #expect(shown.last == .textDelta(picture))
        #expect(state.answer == picture)
        _ = state.processNotification(
            method: "item/started", params: ["item": ["id": "c1", "type": "commandExecution", "command": "ls"]])
        _ = state.processNotification(
            method: "item/completed",
            params: ["item": ["id": "f1", "type": "agentMessage", "phase": "final_answer", "text": "Here it is."]])
        #expect(state.answer == picture + "\n\nHere it is.")
    }

    @Test("Codex app-server: commentary separates from prior reasoning and emits only unseen completion suffix")
    func codexAppServerCommentarySeparatorAndSuffix() {
        var state = CodexHarness.AppServerTurnState()
        let reasoning = state.processNotification(
            method: "item/reasoning/summaryTextDelta",
            params: ["itemId": "r1", "delta": "Planning next step."])
        #expect(reasoning == [.reasoningDelta("Planning next step.")])

        _ = state.processNotification(
            method: "item/started",
            params: ["item": ["id": "c1", "type": "agentMessage", "phase": "commentary"]])

        let partial = state.processNotification(
            method: "item/agentMessage/delta",
            params: ["itemId": "c1", "delta": "Checking "])
        #expect(partial == [.textDelta("Checking ")])

        let completed = state.processNotification(
            method: "item/completed",
            params: [
                "item": ["id": "c1", "type": "agentMessage", "phase": "commentary", "text": "Checking the table."]
            ])
        #expect(completed == [.textDelta("the table.")])
        #expect(state.finalText.isEmpty)
    }

    @Test(
        "Codex app-server: commentary completion after missing start phase emits unseen suffix once without duplicating"
    )
    func codexAppServerCommentaryMissingStartPhaseNoDuplicate() {
        var state = CodexHarness.AppServerTurnState()
        let streamed = state.processNotification(
            method: "item/agentMessage/delta",
            params: ["itemId": "c2", "delta": "Checking "])
        #expect(streamed == [.textDelta("Checking ")])
        #expect(state.finalText == "Checking ")

        let completed = state.processNotification(
            method: "item/completed",
            params: [
                "item": ["id": "c2", "type": "agentMessage", "phase": "commentary", "text": "Checking the table."]
            ])
        #expect(completed == [.textDelta("the table.")])
        #expect(state.finalText.isEmpty)

        // Re-sending completion emits nothing further.
        let repeatCompleted = state.processNotification(
            method: "item/completed",
            params: [
                "item": ["id": "c2", "type": "agentMessage", "phase": "commentary", "text": "Checking the table."]
            ])
        #expect(repeatCompleted.isEmpty)
        #expect(state.finalText.isEmpty)
    }

    @Test("ACP: trailing tool call preserves answer on end_turn without masking denials or refusals")
    func acpTrailingToolCallPreservesAnswerWithoutMaskingFailures() {
        var updates = ACPHarness.SessionUpdates()
        _ = updates.events(from: [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "agent_message_chunk",
                    "content": ["type": "text", "text": "  Here is the answer.\n"],
                ]
            ],
        ])
        _ = updates.events(from: [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "cleanup-1",
                    "title": "browser_close",
                    "status": "in_progress",
                ]
            ],
        ])
        _ = updates.events(from: [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "cleanup-1",
                    "status": "completed",
                ]
            ],
        ])
        #expect(updates.finalText.isEmpty)
        #expect(updates.lastAnswerText == "  Here is the answer.\n")

        #expect(
            ACPHarness.outcome(
                finalText: updates.finalText, fallbackText: updates.lastAnswerText,
                stopReason: "end_turn", agentName: "Antigravity",
                deniedPermission: false, hasWorkingDirectory: false)
                == .completed(finalText: "  Here is the answer.\n"))

        if case .failed(let message) = ACPHarness.outcome(
            finalText: updates.finalText, fallbackText: updates.lastAnswerText,
            stopReason: "end_turn", agentName: "Antigravity",
            deniedPermission: true, hasWorkingDirectory: false)
        {
            #expect(message.contains("Choose one for this chat"))
        } else {
            Issue.record("Expected permission denial failure instead of completed fallback")
        }

        if case .failed = ACPHarness.outcome(
            finalText: updates.finalText, fallbackText: updates.lastAnswerText,
            stopReason: "refusal", agentName: "Antigravity",
            deniedPermission: false, hasWorkingDirectory: true)
        {
            // Expected failure
        } else {
            Issue.record("Expected refusal failure instead of completed fallback")
        }
    }
}

/// A Claude (python) that prints what a real one was recorded to around the turns it takes unasked.
private struct UnaskedTurnsClaude {
    let directory: URL
    let harness: ClaudeCodeHarness

    /// `body` runs once for each prompt, whose words are `text`.
    init(resuming: String = "", _ body: String) throws {
        directory = try MockAgentScript.tempDirectory(prefix: "ohm-unasked")
        let handler = body.split(separator: "\n", omittingEmptySubsequences: false).map { "        " + $0 }
        let script = try MockAgentScript.writePython(
            "claude", in: directory,
            body: """
                JOB = {"origin": {"kind": "task-notification"}}
                def send(type, **fields): print(json.dumps({"type": type, **fields}), flush=True)
                def words(text): send("assistant", message={"content": [{"type": "text", "text": text}]})
                def unasked(text, **fields):
                    if text: words(text)
                    send("result", result=text, **fields)
                def echo(): send("user", uuid=prompt, isReplay=True, message=message["message"])
                def answer(text, **fields):
                    words(text)
                    send("result", result=text, user_message_uuids=[prompt], **fields)
                \(resuming)
                for line in sys.stdin:
                    message = json.loads(line)
                    if message["type"] == "user":
                        prompt, text = message["uuid"], message["message"]["content"]
                \(handler.joined(separator: "\n"))
                """)
        harness = ClaudeCodeHarness(executablePath: script.path, idleTimeoutSeconds: 10)
    }

    func run(_ prompt: String, in session: UUID) async -> [HarnessEvent] {
        var events: [HarnessEvent] = []
        let request = HarnessRequest(sessionID: session, prompt: prompt, persistSession: true)
        for await event in await harness.start(request: request) { events.append(event) }
        return events
    }

    func end() async {
        await harness.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite("Turns Claude takes unasked never answer a prompt")
struct UnaskedClaudeTurnTests {
    @Test("Each prompt gets its own answer, whatever turns came before it or took it up")
    func promptsKeepTheirAnswers() async throws {
        let claude = try UnaskedTurnsClaude(
            resuming: #"unasked("", **JOB)"#,
            """
            if text == "within":
                words("Looking at the job.")
                echo()
                answer("Answer to within", **JOB)
            else:
                echo()
                answer("Answer to " + text)
            unasked("A job ended.", **JOB)
            send("command_lifecycle", command_uuid="scheduled", state="started")
            unasked("A scheduled turn ran.")
            """)
        let session = UUID()
        for prompt in ["first", "second", "within", "last"] {
            let events = await claude.run(prompt, in: session)
            #expect(events.last == .completed(finalText: "Answer to \(prompt)"))
            let told = deltas(events).joined()
            #expect(!told.contains("A job ended.") && !told.contains("A scheduled turn ran."))
        }
        #expect(await claude.harness.spawnCount == 1)
        await claude.end()
    }

    @Test("Claude ending after an unasked turn, before it took up the prompt, is a failure and no empty answer")
    func exitBeforePromptFails() async throws {
        let claude = try UnaskedTurnsClaude(
            """
            unasked("", **JOB)
            sys.exit(1)
            """)
        let last = await claude.run("first", in: UUID()).last
        #expect(last == .failed(message: "claude exited without a result"))
        await claude.end()
    }

    @Test("Stopping reaches the prompt when Claude was still in an unasked turn")
    func interruptReachesPrompt() async throws {
        let claude = try UnaskedTurnsClaude(
            """
            open(sys.argv[0] + ".ready", "w").close()
            for line in sys.stdin:  # This interrupt ends the turn under way, and only another ends the prompt's.
                if json.loads(line)["type"] == "control_request": break
            send("result", is_error=True, **JOB)
            echo()
            for line in sys.stdin:
                if json.loads(line)["type"] == "control_request": break
            send("result", is_error=True, user_message_uuids=[prompt])
            """)
        let session = UUID()
        let turn = Task { await claude.run("first", in: session) }
        let ready = claude.directory.appendingPathComponent("claude.ready").path
        for _ in 0..<500 where !FileManager.default.fileExists(atPath: ready) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await claude.harness.interrupt())
        _ = await turn.value
        #expect(await claude.harness.hasWarmSession)
        await claude.end()
    }
}
