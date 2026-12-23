import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// An agent (python) that answers as a real one was recorded to, and writes down what it was told.
private struct RecordedAgent {
    let directory: URL
    let executable: URL

    /// `body` handles each message `m`, and answers with `say`.
    init(_ body: String) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-offer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        executable = directory.appendingPathComponent("agent")
        let handler = body.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }
        try """
        #!/usr/bin/env python3
        import json, os, sys, time
        if "features" in sys.argv or "--version" in sys.argv: sys.exit()
        log = open(os.path.dirname(os.path.abspath(__file__)) + "/log", "a")
        def say(m): print(json.dumps(m), flush=True)
        for line in sys.stdin:
            m = json.loads(line)
            log.write(line); log.flush()
        \(handler.joined(separator: "\n"))
        """.write(to: executable, atomically: true, encoding: .utf8)
        chmod(executable.path, 0o755)
    }

    var log: [[String: Any]] {
        ((try? String(contentsOf: directory.appendingPathComponent("log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { OhmJSON.parseObject(String($0)) }
    }

    func request(
        _ prompt: String = "Hi", command: (String, String)? = nil, access: HarnessPermissionMode = .fullAccess,
        session: UUID = UUID(), resuming: String? = nil
    ) -> HarnessRequest {
        HarnessRequest(
            sessionID: session, prompt: prompt, dynamicContextPrompt: "The page", workingDirectory: directory,
            permissionMode: access, resumeSessionID: resuming, persistSession: true, command: command,
            showsSuggestions: true)
    }
}

/// What a harness offered so far, last first asked for.
private final class Heard: Sendable {
    private let offers = Mutex<[HarnessOffer]>([])

    init(_ harness: any HarnessTransport) {
        harness.offers.listen { [self] offer in offers.withLock { $0.append(offer) } }
    }

    var all: [HarnessOffer] { offers.withLock { $0 } }

    /// Whether `offer` came, or comes within a few seconds.
    func has(_ offer: HarnessOffer) async -> Bool {
        for _ in 0..<250 where !all.contains(offer) { try? await Task.sleep(for: .milliseconds(20)) }
        return all.contains(offer)
    }
}

private func finish(_ harness: any HarnessTransport, _ request: HarnessRequest) async -> HarnessEvent? {
    var last: HarnessEvent?
    for await event in await harness.start(request: request) { last = event }
    return last
}

private func texts(_ parts: Any?) -> [String] {
    (parts as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
}

@Suite("What an agent offers in the message field")
struct HarnessOfferTests {
    @Test("Claude Code: its commands, a suggestion once the turn is over, and a command run on its own")
    func claude() async throws {
        let agent = try RecordedAgent(
            """
            if m["type"] == "control_request":
                say({"type": "control_response", "response": {"subtype": "success", "request_id": m["request_id"], "response": {"commands": [
                    {"name": "loop", "description": "Run a prompt or slash command on a recurring interval (e.g. /loop 5m /foo).", "argumentHint": "[interval] [prompt]", "aliases": ["proactive"], "builtin": True, "menuDescription": "Repeat a prompt or command on an interval"},
                    {"name": "ohm", "description": "Browse web pages", "argumentHint": "", "source": "user"}]}}})
            elif m["message"]["content"][-1] == {"type": "text", "text": "/clear"}:
                say({"type": "conversation_reset", "trigger": "clear", "session_id": "old"})
                say({"type": "result", "subtype": "success", "result": "", "session_id": "new"})
            else:
                say({"type": "result", "subtype": "success", "result": "Done"})
                time.sleep(0.1)
                say({"type": "system", "subtype": "commands_changed", "commands": [{"name": "new", "description": "Added", "argumentHint": ""}]})
                say({"type": "prompt_suggestion", "suggestion": "give me a simple pesto recipe", "uuid": "u", "session_id": "s"})
            """)
        defer { try? FileManager.default.removeItem(at: agent.directory) }
        let harness = ClaudeCodeHarness(executablePath: agent.executable.path)
        let heard = Heard(harness)
        let session = UUID()
        #expect(await finish(harness, agent.request(session: session)) == .completed(finalText: "Done"))
        #expect(
            await heard.has(
                .commands([
                    HarnessCommand(
                        name: "loop", aliases: ["proactive"], summary: "Repeat a prompt or command on an interval",
                        hint: "[interval] [prompt]"),
                    HarnessCommand(name: "ohm", summary: "Browse web pages"),
                ])))
        #expect(await heard.has(.commands([HarnessCommand(name: "new", summary: "Added")])))
        #expect(await heard.has(.suggestion("give me a simple pesto recipe")))

        // The next turn goes on in the same process, though something read it in between.
        let command = agent.request(
            "/loop 5m hi\n\nFiles", command: ("/loop 5m hi", "\n\nFiles"), session: session)
        #expect(await finish(harness, command) == .completed(finalText: "Done"))
        let first = agent.log.first?["request"] as? [String: Any]
        #expect(first?["promptSuggestions"] as? Bool == true)
        let sent = agent.log.last?["message"] as? [String: Any]
        #expect(texts(sent?["content"]) == ["The page\n\nFiles", "/loop 5m hi"])

        // Clearing the chat starts another session, which the chat goes on with from then on.
        _ = await finish(harness, agent.request("/clear", command: ("/clear", ""), session: command.sessionID))
        #expect(await harness.lastSessionID == "new")
        _ = await finish(harness, agent.request(session: command.sessionID, resuming: "new"))
        #expect(await harness.lastSessionID == "new")
        #expect(await harness.spawnCount == 1)
        await harness.stop()
    }

    @Test("Codex: its skills, also once they change, and a prediction when it can make one")
    func codex() async throws {
        let agent = try RecordedAgent(
            """
            method = m.get("method")
            if method == "initialize": say({"id": m["id"], "result": {}})
            if method == "thread/start": say({"id": m["id"], "result": {"thread": {"id": "t"}, "model": "gpt"}})
            if method == "skills/list":
                asked = globals().get("asked", 0) + 1
                skills = [{"name": "documents:documents", "description": "Long", "interface": {"displayName": "Documents", "shortDescription": "Create and edit Word files"}, "path": "/s", "scope": "user", "enabled": True},
                          {"name": "off", "description": "Off", "path": "/o", "scope": "user", "enabled": False}]
                if asked > 1: skills.append({"name": "late", "description": "Late", "path": "/l", "scope": "repo", "enabled": True})
                say({"id": m["id"], "result": {"data": [{"cwd": "/", "skills": skills, "errors": []}]}})
            if method == "turn/start":
                say({"id": m["id"], "result": {"turn": {"id": "turn1"}}})
                say({"method": "turn/completed", "params": {"threadId": "t", "turn": {"id": "turn1", "status": "completed"}}})
            if method == "thread/prediction/request":
                say({"id": m["id"], "result": {}})
                say({"method": "thread/prediction/updated", "params": {"threadId": "t", "sourceTurnId": m["params"]["sourceTurnId"], "result": {"type": "completed", "text": "Run the tests"}}})
                say({"method": "skills/changed", "params": {}})
            """)
        defer { try? FileManager.default.removeItem(at: agent.directory) }
        let harness = CodexHarness(executablePath: agent.executable.path, mode: .appServer)
        let heard = Heard(harness)
        let request = agent.request("/documents:documents a memo", command: ("/documents:documents a memo", ""))
        #expect(await finish(harness, request) == .completed(finalText: ""))
        let documents = HarnessCommand(name: "documents:documents", summary: "Create and edit Word files")
        #expect(await heard.has(.commands([documents])))
        #expect(await heard.has(.suggestion("Run the tests")))
        #expect(await heard.has(.commands([documents, HarnessCommand(name: "late", summary: "Late")])))
        await harness.stop()
        let turn = agent.log.first { $0["method"] as? String == "turn/start" }?["params"] as? [String: Any]
        #expect(texts(turn?["input"]) == ["The page", "$documents:documents a memo"])
    }

    @Test("Pi: what it lists, asked for again after each turn since it doesn't say when that changes")
    func pi() async throws {
        let agent = try RecordedAgent(
            """
            kind, data = m["type"], None
            if kind == "get_state": data = {"sessionId": "s", "messageCount": 0}
            if kind == "get_commands":
                data = {"commands": [{"name": "skill:pdf", "description": "Work with PDFs", "source": "skill"}]}
                if globals().get("ran"): data["commands"].append({"name": "fix-tests", "description": "Fix failing tests", "source": "prompt"})
            if kind == "prompt": data, ran = {"disposition": "handled"}, True
            say({"type": "response", "id": m["id"], "command": kind, "success": True, "data": data})
            """)
        defer { try? FileManager.default.removeItem(at: agent.directory) }
        let harness = PiHarness(executablePath: agent.executable.path)
        let heard = Heard(harness)
        _ = await finish(harness, agent.request("/skill:pdf merge", command: ("/skill:pdf merge", "")))
        let pdf = HarnessCommand(name: "skill:pdf", summary: "Work with PDFs")
        #expect(await heard.has(.commands([pdf])))
        #expect(await heard.has(.commands([pdf, HarnessCommand(name: "fix-tests", summary: "Fix failing tests")])))
        _ = await finish(harness, agent.request("/fix-tests now", command: ("/fix-tests now", "")))
        await harness.stop()
        let prompts = agent.log.filter { $0["type"] as? String == "prompt" }.compactMap { $0["message"] as? String }
        #expect(prompts == ["/skill:pdf merge \n\nThe page", "/fix-tests now"])
    }

    @Test("Any ACP agent: commands sent before a turn, and suggestions as ACP drafts them")
    func acp() async throws {
        let agent = try RecordedAgent(
            """
            def update(u): say({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s", "update": u}})
            method = m.get("method")
            if method == "initialize": say({"jsonrpc": "2.0", "id": m["id"], "result": {"protocolVersion": 1, "agentCapabilities": {}}})
            if method == "session/new":
                say({"jsonrpc": "2.0", "id": m["id"], "result": {"sessionId": "s"}})
                update({"sessionUpdate": "available_commands_update", "availableCommands": [{"name": "review-branch", "description": "Review the code changes against a specific branch", "input": {"hint": "branch name"}}]})
            if method == "session/prompt":
                say({"jsonrpc": "2.0", "id": m["id"], "result": {"stopReason": "end_turn"}})
                update({"sessionUpdate": "prompt_suggestions_update", "suggestions": [
                    {"prompt": [{"type": "text", "text": "Add tests for "}, {"type": "resource_link", "uri": "file:///p.rs", "name": "p.rs"}]},
                    {"prompt": [{"type": "text", "text": "Fix what breaks"}]}]})
                update({"sessionUpdate": "prompt_suggestions_update", "suggestions": []})
            """)
        defer { try? FileManager.default.removeItem(at: agent.directory) }
        let harness = ACPHarness(executablePath: agent.executable.path, guardSetup: ACPGuard())
        let heard = Heard(harness)
        let commands = HarnessOffer.commands([
            HarnessCommand(
                name: "review-branch", summary: "Review the code changes against a specific branch", hint: "branch name"
            )
        ])
        await harness.prewarm(request: agent.request())
        #expect(await heard.has(commands))
        _ = await finish(harness, agent.request("/review-branch main", command: ("/review-branch main", "")))
        #expect(await heard.has(.suggestion("Fix what breaks")))
        #expect(await heard.has(.suggestion(nil)))
        await harness.stop()
        let prompt = agent.log.last?["params"] as? [String: Any]
        #expect(texts(prompt?["prompt"]).first == "/review-branch main")

        // Guard has no commands, whatever the agent sends.
        let guarded = ACPHarness(executablePath: agent.executable.path, guardSetup: ACPGuard())
        let heardInGuard = Heard(guarded)
        _ = await finish(guarded, agent.request("/review-branch", command: ("/review-branch", ""), access: .guardMode))
        #expect(await heardInGuard.has(.suggestion("Fix what breaks")))
        #expect(!heardInGuard.all.contains(commands))
        await guarded.stop()
        let plain = agent.log.last { $0["method"] as? String == "session/prompt" }?["params"] as? [String: Any]
        #expect(texts(plain?["prompt"]).first?.hasPrefix("/") == false)
    }

    @Test("What a kept agent says besides its offers waits for the next turn")
    func idleReaderKeepsTheRest() async throws {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        defer { for end in ends { close(end) } }
        var unread = LineBuffer()
        unread.append(Data("{\"offer\":1}\n{\"first\":1}\n{\"sec".utf8))
        let count = Mutex(0)
        let reader = IdleReader(fd: ends[0], unread: unread) { message in
            guard message["offer"] != nil else { return false }
            count.withLock { $0 += 1 }
            return true
        }
        #expect(PrivateFile.writeAll(Data("ond\":2}\n{\"offer\":2}\n{\"cut".utf8), to: ends[1]))
        for _ in 0..<250 where count.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(20)) }
        var rest = reader.stop()
        #expect(count.withLock { $0 } == 2)
        rest.append(Data("\":3}\n".utf8))
        let lines = (0..<4).map { _ in rest.nextLine().map { String(decoding: $0, as: UTF8.self) } }
        #expect(lines == ["{\"first\":1}", "{\"second\":2}", "{\"cut\":3}", nil])
    }

    @Test("A query finds a command by its name first, then by what it is for")
    func matching() {
        let commands = ["code-review", "pdf:review", "compact", "loop"].map {
            HarnessCommand(
                name: $0, aliases: $0 == "loop" ? ["repeat"] : [], summary: $0 == "compact" ? "Free up context" : "")
        }
        func names(_ query: String) -> [String] { HarnessCommand.matching(query, in: commands).map(\.name) }
        #expect(names("") == commands.map(\.name))
        #expect(names("co") == ["code-review", "compact"])
        #expect(names("REV") == ["code-review", "pdf:review"])
        #expect(names("re") == ["code-review", "pdf:review", "loop"])
        #expect(names("rep") == ["loop"])
        #expect(names("context") == ["compact"])
        #expect(
            commands[3].isRun(by: "/repeat 5m") && !commands[3].isRun(by: "/loops") && !commands[3].isRun(by: "loop"))
    }

    @Test("A chat's folder answers with its files, without what a build put there")
    func files() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for path in ["a/ReadMe.md", "readme.txt", "docs/read/b.md", "node_modules/readme.js", ".env"] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let search = WorkspaceFileSearch()
        #expect(
            await search.files(matching: "read", in: folder.path) == ["readme.txt", "a/ReadMe.md", "docs/read/b.md"])
        #expect(await search.files(matching: "", in: folder.path).count == 3)
    }
}
