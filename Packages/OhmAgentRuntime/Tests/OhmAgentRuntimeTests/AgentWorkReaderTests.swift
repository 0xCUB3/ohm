import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// What each agent's own lines say its calls ran, changed and found.
@Suite("Agent work reader")
struct AgentWorkReaderTests {
    // MARK: - Static Variables

    private static let secret = "hunter2-token"

    // MARK: - Actions

    private func object(_ json: String) -> [String: Any] { OhmJSON.parseObject(json) ?? [:] }

    /// Everything `events` say of call `id`, put together as a chat does.
    private func work(of id: String, in events: [HarnessEvent]) -> AgentStepWork {
        var work = AgentStepWork()
        for event in events {
            switch event {
            case .toolCallWork(id, let newer): work.merge(newer)
            case .toolCallOutput(id, let chunk): work.append(output: chunk)
            default: break
            }
        }
        return work
    }

    @Test("Claude Code's commands, edits and reads")
    func claude() {
        var reader = AgentWorkReader()
        let events = [
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"run","name":"Bash","input":{"command":"python3 calc.py; false","description":"Run it"}},{"type":"tool_use","id":"edit","name":"Edit","input":{"file_path":"/p/calc.py","old_string":"a + b","new_string":"a + b + c"}},{"type":"tool_use","id":"read","name":"Read","input":{"file_path":"/p/calc.py"}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"run","is_error":true,"content":"Exit code 1\n3"}]},"tool_use_result":"Error: Exit code 1\n3"}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"edit","content":"updated"}]},"tool_use_result":{"filePath":"/p/calc.py","structuredPatch":[{"oldStart":1,"oldLines":2,"newStart":1,"newLines":2,"lines":[" def add(a, b):","-    return a + b","+    return a + b + c"]}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"read","content":"1\tx"}]},"tool_use_result":{"type":"text","file":{"filePath":"/p/calc.py","content":"x\ny","startLine":7}}}"#,
        ].flatMap { reader.claude(object($0)) }

        #expect(
            work(of: "run", in: events) == AgentStepWork(command: "python3 calc.py; false", output: "3", exitCode: 1))
        let change = work(of: "edit", in: events).changes.first
        #expect(change?.additions == 1 && change?.deletions == 1)
        #expect(change?.lines.last?.text == "    return a + b + c" && change?.lines.last?.new == 2)
        #expect(work(of: "read", in: events) == AgentStepWork(output: "x\ny", firstLine: 7))
    }

    @Test("Codex's commands as they print, its patches, and its plan as one step")
    func codex() {
        var reader = AgentWorkReader()
        let events: [HarnessEvent] = [
            (
                "item/started",
                #"{"item":{"id":"run","type":"commandExecution","command":"/bin/zsh -lc 'ls -la'","aggregatedOutput":null}}"#
            ),
            ("item/commandExecution/outputDelta", #"{"itemId":"run","delta":"total 8\n"}"#),
            (
                "item/completed",
                #"{"item":{"id":"edit","type":"fileChange","changes":[{"path":"/p/a.py","kind":{"type":"update","move_path":null},"diff":"@@ -1,2 +1,2 @@\n x\n-a\n+b\n"},{"path":"/p/n.txt","kind":{"type":"add"},"diff":"one\ntwo\n"}]}}"#
            ),
            ("turn/plan/updated", #"{"plan":[{"step":"Look","status":"inProgress"}]}"#),
            ("turn/plan/updated", #"{"plan":[{"step":"Look","status":"completed"}]}"#),
        ].flatMap { reader.codex($0, object($1)) }

        #expect(work(of: "run", in: events) == AgentStepWork(command: "ls -la", output: "total 8\n"))
        #expect(work(of: "edit", in: events).changes.map(\.additions) == [1, 2])
        #expect(work(of: "plan", in: events).plan == [.init(text: "Look", state: .done)])
        let starts = events.count { if case .toolCallStarted = $0 { true } else { false } }
        #expect(starts == 1)
    }

    @Test("Codex native subAgentActivity maps to agent timeline steps with short name, status, and model")
    func codexSubAgentActivity() {
        let started = object(
            #"{"id":"sa-1","type":"subAgentActivity","kind":"started","agentPath":"/root/twitter","agentThreadId":"thr-1","model":"gpt-6.3-astra"}"#
        )
        let interacted = object(
            #"{"id":"sa-2","type":"SubAgentActivity","kind":"interacted","agentPath":"/root/forums","agentThreadId":"thr-2"}"#
        )
        let completed = object(
            #"{"id":"sa-3","type":"subAgentActivity","kind":"completed","agentPath":"/root/benchmarks","agentThreadId":"thr-3","model":"gpt-6.3-astra","summary":"Done benchmarking"}"#
        )
        let bare = object(#"{"id":"sa-4","type":"subAgentActivity"}"#)

        let d1 = CodexHarness.codexToolDetail(itemType: "subAgentActivity", item: started)
        #expect(d1?.name == "agent" && d1?.kind == .agent && d1?.target == "twitter · started · gpt-6.3-astra")
        let d2 = CodexHarness.codexToolDetail(itemType: "SubAgentActivity", item: interacted)
        #expect(d2?.name == "agent" && d2?.kind == .agent && d2?.target == "forums · interacted")
        let d3 = CodexHarness.codexToolDetail(itemType: "subAgentActivity", item: completed)
        #expect(
            d3?.name == "agent_wait" && d3?.kind == .agent
                && d3?.target == "benchmarks · completed · gpt-6.3-astra")
        let d4 = CodexHarness.codexToolDetail(itemType: "subAgentActivity", item: bare)
        #expect(d4?.name == "agent" && d4?.kind == .agent && d4?.target == "Subagent")

        var reader = AgentWorkReader()
        let events =
            reader.codex("item/started", ["item": started])
            + reader.codex("item/started", ["item": interacted])
            + reader.codex("item/completed", ["item": completed])
        #expect(work(of: "sa-1", in: events).input == "twitter · started · gpt-6.3-astra (thr-1)")
        #expect(work(of: "sa-2", in: events).input == "forums · interacted (thr-2)")
        #expect(work(of: "sa-3", in: events).output == "Done benchmarking")
    }

    @Test("A file written over shows what changed in it")
    func writtenOver() {
        var reader = AgentWorkReader()
        let events = ["a\\nb\\n", "a\\nc\\n"].enumerated().flatMap { index, content in
            reader.codex(
                "item/started",
                object(
                    #"{"item":{"id":"\#(index)","type":"mcpToolCall","server":"ohm","tool":"workspace_write","arguments":{"path":"n.txt","content":"\#(content)"}}}"#
                ))
        }
        #expect(work(of: "0", in: events).changes.first?.kind == .added)
        let over = work(of: "1", in: events).changes.first
        #expect(over?.kind == .changed && over?.additions == 1 && over?.deletions == 1)
    }

    @Test("Pi's and ACP agents' commands and edits")
    func others() {
        var pi = AgentWorkReader()
        let piEvents = [
            #"{"type":"tool_execution_start","toolCallId":"1","toolName":"bash","args":{"command":"ls"}}"#,
            #"{"type":"tool_execution_update","toolCallId":"1","toolName":"bash","partialResult":{"content":[{"type":"text","text":"a"}]}}"#,
            #"{"type":"tool_execution_end","toolCallId":"1","toolName":"bash","result":{"content":[{"type":"text","text":"a\nb"}]}}"#,
        ].flatMap { pi.pi(object($0)) }
        #expect(work(of: "1", in: piEvents) == AgentStepWork(command: "ls", output: "a\nb"))

        var acp = AgentWorkReader()
        let acpEvents = [
            #"{"params":{"update":{"sessionUpdate":"tool_call","toolCallId":"2","title":"Run tests","kind":"execute","rawInput":{"command":"npm test"}}}}"#,
            #"{"params":{"update":{"sessionUpdate":"tool_call_update","toolCallId":"2","status":"completed","content":[{"type":"content","content":{"type":"text","text":"ok"}}]}}}"#,
            #"{"params":{"update":{"sessionUpdate":"tool_call","toolCallId":"3","title":"Edit","kind":"edit","content":[{"type":"diff","path":"/p/a","oldText":"a\n","newText":"b\n"}]}}}"#,
        ].flatMap { acp.acp(object($0)) }
        #expect(work(of: "2", in: acpEvents) == AgentStepWork(command: "npm test", output: "ok"))
        #expect(work(of: "3", in: acpEvents).changes.first?.deletions == 1)
    }

    @Test("Nothing of a login, a memory or what is typed into a page is kept")
    func privateCalls() {
        var reader = AgentWorkReader()
        let events = ["vault_totp", "memory_read", "computer", "browser_act"].enumerated().flatMap { index, tool in
            [
                #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(index)","name":"mcp__ohm__\#(tool)","input":{"text":"\#(Self.secret)","value":"\#(Self.secret)"}}]}}"#,
                #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(index)","content":[{"type":"text","text":"{\"code\":\"\#(Self.secret)\"}"}]}]}}"#,
            ].flatMap { reader.claude(object($0)) }
        }
        #expect(!String(describing: events).contains(Self.secret))
    }
}
