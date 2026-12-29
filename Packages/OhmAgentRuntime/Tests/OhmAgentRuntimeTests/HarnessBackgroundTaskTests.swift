import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// A Claude (python) that runs background jobs and tells of them as a real one (2.1.358) was recorded to.
private struct JobRunningClaude {
    let directory: URL
    let harness: ClaudeCodeHarness

    /// `body` runs once for each prompt, whose words are `text`. A job ends once a file named after it appears.
    init(warmIdle: TimeInterval = 600, _ body: String) throws {
        directory = try MockAgentScript.tempDirectory(prefix: "ohm-jobs")
        let handler = body.split(separator: "\n", omittingEmptySubsequences: false).map { "        " + $0 }
        let script = try MockAgentScript.writePython(
            "claude", in: directory, imports: "json, os, sys, threading, time",
            body: """
                here = os.path.dirname(os.path.abspath(__file__))
                log = open(here + "/log", "a")
                jobs = {}
                def send(type, **fields): print(json.dumps({"type": type, **fields}), flush=True)
                def system(subtype, **fields): send("system", subtype=subtype, **fields)
                def changed(): system("background_tasks_changed", tasks=list(jobs.values()))
                def begin(id, title, **fields):
                    jobs[id] = {"task_id": id, "task_type": "local_bash", "description": title, "start_time": 1798388326521}
                    changed()
                    system("task_started", **{**jobs[id], "is_backgrounded": True, **fields})
                def finish(id, status="completed"):
                    title = jobs.pop(id)["description"]
                    system("task_updated", task_id=id, patch={"status": status})
                    system("task_notification", task_id=id, status=status, summary='Background command "%s" %s (exit code 0)' % (title, status))
                    changed()
                def unasked():
                    system("init", model="m")
                    send("assistant", message={"content": [{"type": "text", "text": "Nobody asked."}]})
                def cut(): send("result", subtype="error_during_execution", is_error=True, origin={"kind": "task-notification"})
                def wait(name):
                    while not os.path.exists(here + "/" + name): time.sleep(0.01)
                def later(name, action): threading.Thread(target=lambda: (wait(name), action()), daemon=True).start()
                def begin_turn():
                    system("init", model="m", user_message_uuids=[prompt])
                    send("user", uuid=prompt, isReplay=True, message=message["message"])
                def answer(text):
                    send("assistant", message={"content": [{"type": "text", "text": text}]})
                    send("result", result=text, user_message_uuids=[prompt])
                for line in sys.stdin:
                    message = json.loads(line)
                    log.write(line); log.flush()
                    request = message.get("request", {})
                    if request.get("subtype") == "stop_task": finish(request["task_id"], "stopped")
                    if request.get("subtype") == "interrupt": cut()
                    if message["type"] == "user":
                        prompt, text = message["uuid"], message["message"]["content"]
                \(handler.joined(separator: "\n"))
                """)
        harness = ClaudeCodeHarness(
            executablePath: script.path, idleTimeoutSeconds: 10, warmIdleTimeoutSeconds: warmIdle)
    }

    func run(_ prompt: String, in session: UUID) async -> [HarnessEvent] {
        var events: [HarnessEvent] = []
        let request = HarnessRequest(sessionID: session, prompt: prompt, persistSession: true)
        for await event in await harness.start(request: request) { events.append(event) }
        return events
    }

    func signal(_ name: String) throws { try Data().write(to: directory.appendingPathComponent(name)) }

    /// The control requests Claude got after the first, which only asks for its commands.
    var requests: [[String: String]] {
        MockAgentScript.readJSONLines(at: directory.appendingPathComponent("log"), as: [String: Any].self)
            .compactMap { $0["request"] as? [String: Any] }.filter { $0["subtype"] as? String != "initialize" }
            .map { $0.compactMapValues { $0 as? String } }
    }

    func end() async {
        await harness.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// An agent that never says a call went to the background, as real ones (Codex 0.180, Antigravity, Pi 1.11) speak.
private enum CallingAgent: String, CaseIterable, CustomTestStringConvertible {
    case codex, acp, pi

    var testDescription: String { rawValue }

    /// What this agent is told to end job `id`, and an answer it gives unasked.
    func stop(_ id: String) -> [String] {
        switch self {
        case .codex: ["thread/backgroundTerminals/terminate p-\(id)"]
        case .acp: ["session/cancel"]
        case .pi: ["abort"]
        }
    }
    var interrupt: String {
        switch self {
        case .codex: "turn/interrupt unasked"
        case .acp: "session/cancel"
        case .pi: "abort"
        }
    }

    /// `begin`, `finish`, `answer`, `unasked` and the loop that calls `run(text)` for each prompt.
    fileprivate var script: String {
        switch self {
        case .codex:
            """
            if "features" in sys.argv: sys.exit(1)
            turn = 0
            def notify(method, **params): say(method=method, params={"threadId": "t", **params})
            def item(id, status, **fields):
                return {"type": "commandExecution", "id": id, "command": "/bin/zsh -lc 'make " + id + "'", "processId": "p-" + id, "status": status, **fields}
            def begin(id):
                live.append(id)
                notify("item/started", turnId=str(turn), item=item(id, "inProgress"))
            def finish(id):
                live.remove(id)
                notify("item/completed", turnId=str(turn), item=item(id, "completed", exitCode=0, aggregatedOutput="Built " + id))
            def text(id, words): notify("item/completed", item={"type": "agentMessage", "id": id, "text": words})
            def unasked():
                notify("turn/started", turn={"id": "unasked"})
                text("m", "Nobody asked.")
            for line in sys.stdin:
                message = json.loads(line); method, params, id = message.get("method"), message.get("params", {}), message.get("id")
                if method == "initialize": say(id=id, result={})
                if method == "thread/start": say(id=id, result={"thread": {"id": "t"}})
                if method == "thread/backgroundTerminals/list":
                    say(id=id, result={"data": [{"itemId": i, "processId": "p-" + i} for i in live if i != "lost"], "nextCursor": None})
                if method == "thread/backgroundTerminals/terminate":
                    note(method + " " + params["processId"]); finish(params["processId"][2:]); say(id=id, result={"terminated": True})
                if method == "turn/interrupt":
                    note(method + " " + params["turnId"]); say(id=id, result={})
                    notify("turn/completed", threadId=params["threadId"], turn={"id": params["turnId"], "status": "interrupted"})
                if method == "turn/start":
                    turn += 1
                    say(id=id, result={"turn": {"id": str(turn)}})
                    notify("turn/started", turn={"id": str(turn)})
                    prompt = params["input"][-1]["text"].split()[-1]
                    run(prompt)
                    text("a" + str(turn), "Answer to " + prompt)
                    notify("turn/completed", turn={"id": str(turn), "status": "completed"})
            """
        case .acp:
            """
            def update(**fields): say(method="session/update", params={"sessionId": "s", "update": fields})
            def begin(id, kind="execute", **input):
                live.append(id)
                update(sessionUpdate="tool_call", toolCallId=id, title="make " + id, kind=kind, status="in_progress", rawInput={"CommandLine": "make " + id, **input})
            def finish(id, status="completed"):
                live.remove(id)
                update(sessionUpdate="tool_call_update", toolCallId=id, title="make " + id, kind="execute", status=status, rawOutput={"output": "Built " + id, "exit_code": 0})
            def text(words): update(sessionUpdate="agent_message_chunk", content={"type": "text", "text": words})
            def unasked(): text("Nobody asked.")
            for line in sys.stdin:
                message = json.loads(line); method, id = message.get("method"), message.get("id")
                if method == "initialize": say(id=id, result={"agentCapabilities": {}})
                if method == "session/new":
                    begin("past")
                    say(id=id, result={"sessionId": "s"})
                    live.clear()
                if method == "session/cancel":
                    note(method)
                    for job in list(live): finish(job, "failed")
                if method == "session/prompt":
                    prompt = message["params"]["prompt"][-1]["text"].split()[-1]
                    run(prompt)
                    text("Answer to " + prompt)
                    say(id=id, result={"stopReason": "end_turn"})
            """
        case .pi:
            """
            def begin(id):
                live.append(id)
                say(type="tool_execution_start", toolCallId=id, toolName="bash", args={"command": "make " + id})
            def finish(id, failed=False):
                live.remove(id)
                say(type="tool_execution_end", toolCallId=id, toolName="bash", result={"content": [{"type": "text", "text": "Built " + id}]}, isError=failed)
            def text(words):
                say(type="message_start", message={"role": "assistant", "content": []})
                say(type="message_end", message={"role": "assistant", "content": [{"type": "text", "text": words}], "stopReason": "stop"})
            def unasked():
                say(type="agent_start")
                text("Nobody asked.")
            for line in sys.stdin:
                message = json.loads(line); kind, id = message["type"], message.get("id")
                if kind == "abort":
                    note(kind)
                    for job in list(live): finish(job, True)
                    say(type="agent_settled", aborted=True)
                    continue
                data = {"sessionId": "s", "messageCount": 0} if kind == "get_state" else {"disposition": "started"}
                say(type="response", id=id, command=kind, success=True, data=data)
                if kind == "prompt":
                    prompt = message["message"].split()[-1]
                    say(type="agent_start")
                    run(prompt)
                    text("Answer to " + prompt)
                    say(type="agent_settled", aborted=False)
            """
        }
    }

    fileprivate func harness(at path: String, idle: TimeInterval, warmIdle: TimeInterval) -> any WarmSessionHarness {
        switch self {
        case .codex:
            CodexHarness(
                executablePath: path, mode: .appServer, idleTimeoutSeconds: idle, warmIdleTimeoutSeconds: warmIdle)
        case .acp:
            ACPHarness(
                executablePath: path, idleTimeoutSeconds: idle, warmIdleTimeoutSeconds: warmIdle,
                guardSetup: ACPGuard())
        case .pi: PiHarness(executablePath: path, idleTimeoutSeconds: idle, warmIdleTimeoutSeconds: warmIdle)
        }
    }
}

/// A (python) `CallingAgent`. A job ends once a file named after it appears.
private struct FakeAgent {
    let directory: URL
    let harness: any WarmSessionHarness

    /// `run` is what a turn does for the prompt `text` before it answers.
    init(_ agent: CallingAgent, idle: TimeInterval = 10, warmIdle: TimeInterval = 600, _ run: String) throws {
        directory = try MockAgentScript.tempDirectory(prefix: "ohm-jobs")
        let body = run.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }
        let script = try MockAgentScript.writePython(
            agent.rawValue, in: directory, imports: "json, os, sys, threading, time",
            body: """
                here = os.path.dirname(os.path.abspath(__file__))
                live = []
                def say(**fields): sys.stdout.write(json.dumps(fields) + "\\n"); sys.stdout.flush()
                def note(words):
                    with open(here + "/log", "a") as log: log.write(words + "\\n")
                def wait(name):
                    while not os.path.exists(here + "/" + name): time.sleep(0.01)
                def later(name, action): threading.Thread(target=lambda: (wait(name), action()), daemon=True).start()
                def run(text):
                \(body.joined(separator: "\n"))
                \(agent.script)
                """)
        harness = agent.harness(at: script.path, idle: idle, warmIdle: warmIdle)
    }

    @discardableResult
    func run(_ prompt: String, in session: UUID) async -> [HarnessEvent] {
        var events: [HarnessEvent] = []
        let request = HarnessRequest(sessionID: session, prompt: prompt, persistSession: true)
        for await event in await harness.start(request: request) { events.append(event) }
        return events
    }

    func signal(_ name: String) throws { try Data().write(to: directory.appendingPathComponent(name)) }

    /// What it was told to stop.
    var stops: [String] {
        ((try? String(contentsOf: directory.appendingPathComponent("log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func end() async {
        await harness.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// What a harness told of its jobs so far.
private final class JobNews: Sendable {
    private let state = Mutex((changes: 0, completions: [HarnessBackgroundTaskCompletion]()))

    init(_ harness: any HarnessTransport) {
        harness.setBackgroundTaskObserver(
            HarnessBackgroundTaskObserver(
                onChanged: { [self] in state.withLock { $0.changes += 1 } },
                onCompletedWhileIdle: { [self] completion in state.withLock { $0.completions.append(completion) } }))
    }

    var changes: Int { state.withLock(\.changes) }
    var completions: [HarnessBackgroundTaskCompletion] { state.withLock(\.completions) }
}

private func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<250 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

@Suite("Calls of Codex, ACP agents and Pi that outlive their turns")
struct HarnessOutlivingCallTests {
    @Test(
        "A call still out as its turn ends holds the chat, and its end wakes it once, in place of a turn unasked",
        arguments: CallingAgent.allCases)
    fileprivate func endsWhileIdle(_ agent: CallingAgent) async throws {
        let fake = try FakeAgent(
            agent, warmIdle: 1,
            """
            if text == "build":
                begin("quick"); finish("quick")
                begin("b1")
                later("b1", lambda: (finish("b1"), unasked()))
            """)
        let news = JobNews(fake.harness)
        let session = UUID()
        #expect(await fake.run("build", in: session).last == .completed(finalText: "Answer to build"))
        #expect(fake.harness.pendingBackgroundTasks.map(\.id) == ["b1"])
        #expect(fake.harness.pendingBackgroundTasks.first?.title == "make b1")
        #expect(news.changes == 1)

        // Neither the idle limit nor a different setup for the next turn ends it.
        try await Task.sleep(for: .seconds(1.4))
        await fake.harness.prewarm(
            request: HarnessRequest(
                sessionID: session, prompt: "", mcpSocketPath: "/x/other.sock", persistSession: true))
        #expect(await fake.harness.hasWarmSession)
        #expect(fake.harness.pendingBackgroundTasks.map(\.id) == ["b1"])

        try fake.signal("b1")
        #expect(await eventually { !news.completions.isEmpty && !fake.stops.isEmpty })
        #expect(fake.harness.pendingBackgroundTasks.isEmpty && news.changes == 2)
        #expect(fake.stops == [agent.interrupt])
        let completion = try #require(news.completions.first)
        #expect(completion.taskID == "b1" && completion.title == "make b1" && completion.outcome == "completed")
        #expect(completion.summary.hasPrefix("make b1 ") && completion.summary.hasSuffix("Built b1"))

        let events = await fake.run("wake", in: session)
        #expect(events.last == .completed(finalText: "Answer to wake"))
        #expect(!events.contains(.textDelta("Nobody asked.")))
        #expect(news.completions.count == 1)
        #expect(await fake.harness.spawnCount == 1)
        #expect(await eventually { await !fake.harness.hasWarmSession })
        await fake.end()
    }

    @Test("A job that ends during a later turn wakes the chat after it", arguments: CallingAgent.allCases)
    fileprivate func endsDuringLaterTurn(_ agent: CallingAgent) async throws {
        let fake = try FakeAgent(
            agent,
            """
            if text == "build": begin("b1")
            if text == "ask": finish("b1")
            """)
        let news = JobNews(fake.harness)
        let session = UUID()
        await fake.run("build", in: session)
        let events = await fake.run("ask", in: session)
        #expect(events.last == .completed(finalText: "Answer to ask"))
        #expect(!events.contains { if case .toolCallFinished = $0 { true } else { false } })
        #expect(await eventually { !news.completions.isEmpty })
        await fake.run("more", in: session)
        #expect(news.completions.map(\.taskID) == ["b1"])
        #expect(fake.harness.pendingBackgroundTasks.isEmpty)
        await fake.end()
    }

    @Test("Stopping a job tells the agent and wakes nobody", arguments: CallingAgent.allCases)
    fileprivate func stop(_ agent: CallingAgent) async throws {
        let fake = try FakeAgent(agent, #"for id in ["b1", "b2", "b3"]: begin(id)"#)
        let news = JobNews(fake.harness)
        await fake.run("start", in: UUID())
        #expect(fake.harness.pendingBackgroundTasks.map(\.id) == ["b1", "b2", "b3"])
        #expect(fake.harness.stopBackgroundTask(id: "b2"))
        #expect(!fake.harness.stopBackgroundTask(id: "b2"))
        #expect(await eventually { fake.stops == agent.stop("b2") })
        // Only Codex can end one and leave the others.
        #expect(fake.harness.pendingBackgroundTasks.map(\.id) == (agent == .codex ? ["b1", "b3"] : []))

        fake.harness.stopAllBackgroundTasks()
        #expect(fake.harness.pendingBackgroundTasks.isEmpty)
        let all = agent == .codex ? Set(["b1", "b2", "b3"].flatMap(agent.stop)) : Set(agent.stop(""))
        #expect(await eventually { Set(fake.stops) == all })
        try await Task.sleep(for: .milliseconds(200))
        #expect(fake.harness.pendingBackgroundTasks.isEmpty && news.completions.isEmpty)
        #expect(await fake.harness.hasWarmSession)
        await fake.end()
    }

    @Test(
        "An agent quitting between turns leaves no job behind, and what it said last still counts",
        arguments: CallingAgent.allCases)
    fileprivate func exitWhileIdle(_ agent: CallingAgent) async throws {
        let fake = try FakeAgent(
            agent,
            """
            begin("b1")
            begin("b2")
            later("quit", lambda: (finish("b1"), os._exit(1)))
            """)
        let news = JobNews(fake.harness)
        await fake.run("start", in: UUID())
        #expect(fake.harness.pendingBackgroundTasks.count == 2)
        try fake.signal("quit")
        #expect(await eventually { fake.harness.pendingBackgroundTasks.isEmpty })
        #expect(news.completions.map(\.taskID) == ["b1"])
        #expect(await !fake.harness.hasWarmSession)
        await fake.end()
    }

    @Test("Codex's subagent outlives the turn that began it, whose answer is its own, and a lost command is let go")
    func codexSubagent() async throws {
        let fake = try FakeAgent(
            .codex,
            """
            if text in ["delegate", "again"]:
                if text == "delegate": begin("lost")
                notify("item/started", item={"type": "subAgentActivity", "id": "c", "kind": "started", "agentThreadId": "child", "agentPath": "/root/review"})
                for name in ["child", "other"]: notify("turn/started", threadId=name, turn={"id": name + "-turn"})
                notify("item/completed", threadId="child", item={"type": "agentMessage", "id": "m", "text": "Not the answer."})
                notify("turn/completed", threadId="other", turn={"id": "other-turn", "status": "completed"})
                if text == "delegate": later("child", lambda: notify("turn/completed", threadId="child", turn={"id": "child-turn", "status": "completed", "items": [{"type": "agentMessage", "text": "Looks good."}]}))
            """)
        let news = JobNews(fake.harness)
        let session = UUID()
        let events = await fake.run("delegate", in: session)
        #expect(events.last == .completed(finalText: "Answer to delegate"))
        #expect(!events.contains(.textDelta("Not the answer.")))
        #expect(await eventually { fake.harness.pendingBackgroundTasks.map(\.id) == ["child"] })
        #expect(fake.harness.pendingBackgroundTasks.first?.title == "review")
        try fake.signal("child")
        #expect(await eventually { !news.completions.isEmpty })
        #expect(
            news.completions == [
                HarnessBackgroundTaskCompletion(
                    taskID: "child", title: "review", outcome: "completed", summary: "Looks good.")
            ])

        await fake.run("again", in: session)
        #expect(await eventually { fake.harness.pendingBackgroundTasks.map(\.id) == ["child"] })
        #expect(fake.harness.stopBackgroundTask(id: "child"))
        #expect(await eventually { fake.stops == ["turn/interrupt child-turn"] })
        #expect(news.completions.count == 1)
        await fake.end()
    }

    @Test("Codex subagents ending interrupted or cancelled never trigger a stale wake turn")
    func codexInterruptedSubagentDoesNotWake() async throws {
        let fake = try FakeAgent(
            .codex,
            """
            if text == "delegate":
                notify("item/started", item={"type": "subAgentActivity", "id": "s1", "kind": "started", "agentThreadId": "alt", "agentPath": "/root/alternatives"})
                notify("item/started", item={"type": "subAgentActivity", "id": "s2", "kind": "started", "agentThreadId": "idle-alt", "agentPath": "/root/idle-alt"})
                notify("turn/started", threadId="alt", turn={"id": "alt-turn"})
                notify("turn/started", threadId="idle-alt", turn={"id": "idle-alt-turn"})
            if text == "stop-alt":
                notify("turn/completed", threadId="alt", turn={"id": "alt-turn", "status": "interrupted"})
                later("idle-interrupt", lambda: notify("turn/completed", threadId="idle-alt", turn={"id": "idle-alt-turn", "status": "interrupted"}))
            """)
        let news = JobNews(fake.harness)
        let session = UUID()
        await fake.run("delegate", in: session)
        #expect(await eventually { Set(fake.harness.pendingBackgroundTasks.map(\.id)) == ["alt", "idle-alt"] })

        // Interrupted during the parent turn: cleared with no wake after the turn ends.
        await fake.run("stop-alt", in: session)
        #expect(await eventually { fake.harness.pendingBackgroundTasks.map(\.id) == ["idle-alt"] })

        // Interrupted while parked/idle: also cleared with no wake.
        try fake.signal("idle-interrupt")
        #expect(await eventually { fake.harness.pendingBackgroundTasks.isEmpty })
        try await Task.sleep(for: .milliseconds(200))
        #expect(news.completions.isEmpty)
        await fake.end()
    }

    @Test("A call from a chat's past, which an agent repeats as it starts, is no job")
    func acpPastCall() async throws {
        let fake = try FakeAgent(.acp, "pass")
        await fake.harness.prewarm(request: HarnessRequest(prompt: "", persistSession: true))
        #expect(await fake.harness.hasWarmSession)
        #expect(fake.harness.pendingBackgroundTasks.isEmpty)
        await fake.end()
    }

    @Test("An ACP agent may hold its turn open for a quiet command, and leaves a server or a read to itself")
    func acpQuietCommand() async throws {
        let fake = try FakeAgent(
            .acp, idle: 1,
            """
            begin("server", IsDaemon=True)
            begin("notes", kind="read")
            begin("b1")
            time.sleep(1.8)
            finish("b1")
            """)
        #expect(await fake.run("build", in: UUID()).last == .completed(finalText: "Answer to build"))
        #expect(fake.harness.pendingBackgroundTasks.isEmpty)
        await fake.end()
    }
}

@Suite("Jobs Claude runs on past its turns")
struct HarnessBackgroundTaskTests {
    private static let build = HarnessBackgroundTaskCompletion(
        taskID: "b1", title: "Build", outcome: "completed",
        summary: #"Background command "Build" completed (exit code 0)"#)

    @Test("A job outlives its turn and the idle limit, and its end wakes the chat once, in place of Claude's own turn")
    func endsWhileIdle() async throws {
        let claude = try JobRunningClaude(
            warmIdle: 1,
            """
            begin_turn()
            if text == "build":
                begin("b1", "Build")
                system("task_started", task_id="f1", task_type="local_bash", description="Foreground", is_backgrounded=False)
                system("task_started", task_id="s1", task_type="local_bash", description="A subagent's", owned_by_subagent=True, parent_task_id="a1")
                later("b1", lambda: (finish("b1"), unasked()))
            answer("Answer to " + text)
            """)
        let news = JobNews(claude.harness)
        let session = UUID()
        #expect(await claude.run("build", in: session).last == .completed(finalText: "Answer to build"))
        let pending = claude.harness.pendingBackgroundTasks
        #expect(pending.map(\.id) == ["b1"] && pending.first?.title == "Build" && pending.first?.kind == "local_bash")
        #expect(pending.first?.startedAt == Date(timeIntervalSince1970: 1_798_388_326.521))
        #expect(news.changes == 1)

        // Neither the idle limit nor a different setup for the next turn ends it.
        try await Task.sleep(for: .seconds(1.4))
        await claude.harness.prewarm(
            request: HarnessRequest(sessionID: session, prompt: "", model: "other", persistSession: true))
        #expect(await claude.harness.hasWarmSession)
        #expect(claude.harness.pendingBackgroundTasks.map(\.id) == ["b1"])

        try claude.signal("b1")
        #expect(await eventually { !news.completions.isEmpty && !claude.requests.isEmpty })
        #expect(claude.harness.pendingBackgroundTasks.isEmpty)
        #expect(news.changes == 2)
        #expect(claude.requests == [["subtype": "interrupt"]])

        // The wake goes on in the same process and sees none of the turn that was cut short.
        let events = await claude.run("wake", in: session)
        #expect(events.last == .completed(finalText: "Answer to wake"))
        #expect(!events.contains(.textDelta("Nobody asked.")))
        #expect(news.completions == [Self.build])
        #expect(await claude.harness.spawnCount == 1)
        #expect(await eventually { await !claude.harness.hasWarmSession })
        await claude.end()
    }

    @Test("A job that ends during a turn wakes the chat only when that turn ended without taking it up")
    func endsDuringTurn() async throws {
        let claude = try JobRunningClaude(
            """
            begin_turn()
            begin("b1", "Build")
            finish("b1")
            if text == "taken":
                send("user", isReplay=True, message={"content": "<task-notification>\\n<task-id>b1</task-id>\\n</task-notification>"})
            answer("Answer to " + text)
            unasked()
            """)
        let news = JobNews(claude.harness)
        let session = UUID()
        #expect(await claude.run("taken", in: session).last == .completed(finalText: "Answer to taken"))
        #expect(claude.harness.pendingBackgroundTasks.isEmpty)
        #expect(news.changes == 2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(news.completions.isEmpty && claude.requests.isEmpty)

        #expect(await claude.run("late", in: session).last == .completed(finalText: "Answer to late"))
        #expect(await eventually { !claude.requests.isEmpty })
        #expect(news.completions == [Self.build])
        #expect(claude.requests == [["subtype": "interrupt"]])
        await claude.end()
    }

    @Test("Stopping a job tells Claude and wakes nobody")
    func stop() async throws {
        let claude = try JobRunningClaude(
            """
            begin_turn()
            for id in ["b1", "b2", "b3"]: begin(id, id)
            answer("Started")
            """)
        let news = JobNews(claude.harness)
        _ = await claude.run("start", in: UUID())
        #expect(news.changes == 3)
        #expect(claude.harness.stopBackgroundTask(id: "b2"))
        #expect(!claude.harness.stopBackgroundTask(id: "b2"))
        #expect(news.changes == 4)
        #expect(await eventually { claude.requests == [["subtype": "stop_task", "task_id": "b2"]] })
        #expect(claude.harness.pendingBackgroundTasks.map(\.id) == ["b1", "b3"])

        claude.harness.stopAllBackgroundTasks()
        #expect(claude.harness.pendingBackgroundTasks.isEmpty)
        #expect(await eventually { Set(claude.requests.compactMap { $0["task_id"] }) == ["b1", "b2", "b3"] })
        try await Task.sleep(for: .milliseconds(200))
        #expect(claude.harness.pendingBackgroundTasks.isEmpty)
        #expect(news.completions.isEmpty)
        #expect(await claude.harness.hasWarmSession)
        await claude.end()
    }

    @Test("Claude quitting between turns leaves no job behind, and what it said last still counts")
    func exitWhileIdle() async throws {
        let claude = try JobRunningClaude(
            """
            begin_turn()
            begin("b1", "Build")
            begin("b2", "Server")
            later("quit", lambda: (finish("b1"), os._exit(1)))
            answer("Started")
            """)
        let news = JobNews(claude.harness)
        _ = await claude.run("start", in: UUID())
        #expect(claude.harness.pendingBackgroundTasks.count == 2)
        try claude.signal("quit")
        #expect(await eventually { claude.harness.pendingBackgroundTasks.isEmpty })
        #expect(news.changes == 4)
        #expect(news.completions == [Self.build])
        #expect(await !claude.harness.hasWarmSession)
        await claude.end()
    }
}
