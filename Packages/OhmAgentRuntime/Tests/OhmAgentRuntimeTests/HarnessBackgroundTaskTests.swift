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
