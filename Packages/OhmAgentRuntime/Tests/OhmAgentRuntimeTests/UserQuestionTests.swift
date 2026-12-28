import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// An agent's questions reach the person whichever way it asks them, and it hears back in the form it takes. A slip
/// here leaves a turn waiting for good or answers in the person's name.
@Suite("An agent's questions to the person")
struct UserQuestionTests {
    // MARK: - Types

    /// Answers every question with its first option and, where asked for, words of its own.
    private final class Person: Sendable {
        let words: String?
        let submits: Bool
        private let requests = Mutex<[UserQuestionRequest]>([])
        var asked: [UserQuestionRequest] { requests.withLock { $0 } }

        init(words: String? = nil, submits: Bool = true) { (self.words, self.submits) = (words, submits) }

        func answer(_ request: UserQuestionRequest) -> UserQuestionResponse {
            requests.withLock { $0.append(request) }
            guard submits else { return .cancelled }
            return UserQuestionResponse(
                submitted: true,
                answers: request.questions.map {
                    UserQuestionAnswer(
                        questionID: $0.id, header: $0.header, question: $0.question,
                        selected: Array($0.options.map(\.label).prefix(1)), customText: words)
                })
        }
    }

    // MARK: - Variables

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "ohm-questions-\(UUID().uuidString)")

    // MARK: - Actions - Tests

    @Test("Every chat sees ask_question at once, and agents without a chat don't")
    func catalog() throws {
        let tool = try #require(AgentToolCatalog.compactTools.first { $0.name == "ask_question" })
        let schema = try #require(OhmJSON.parseObject(tool.inputSchemaJSON))
        #expect(tool.isReadOnly && schema["required"] as? [String] == ["questions"])
        #expect(!AgentToolCatalog.mcpToolNames.contains("ask_question"))
        #expect(HarnessToolKind.isOhmToolName("ask_question"))
        #expect(!AskPack.current.description(ofTool: "ask_question").isEmpty)
    }

    @Test("Loosely written questions are read, and the answers name what was picked", arguments: TrustDialMode.allCases)
    func dispatches(mode: TrustDialMode) async throws {
        let person = Person(words: "Plus tests")
        let result = try await ask(
            [
                "questions": [
                    ["header": "Scope", "question": "How much?", "options": ["Small", ["label": "Large"], "Small"]],
                    [
                        "id": "db", "question": "Which?", "is_multi_select": true, "allows_other": false,
                        "options": [["label": "(Recommended) SQLite", "description": "One file"]],
                    ],
                    ["question": "Anything else?", "multiSelect": true, "allowsOther": false],
                ]
            ], of: person, mode: mode)

        let questions = try #require(person.asked.first?.questions)
        #expect(questions.map(\.id) == ["q1", "db", "q2"])
        #expect(questions[0].options.map(\.label) == ["Small", "Large"])
        #expect(!questions[0].isMultiSelect && questions[0].allowsOther)
        #expect(questions[1].isMultiSelect && !questions[1].allowsOther)
        #expect(questions[1].options.first?.title == "SQLite" && questions[1].options.first?.isRecommended == true)
        #expect(!questions[2].isMultiSelect && questions[2].allowsOther, "It could be answered no other way.")

        #expect(!result.isError)
        let answer = try #require(OhmJSON.parseObject(result.contentJSON))
        #expect(answer["submitted"] as? Bool == true)
        let first = try #require((answer["answers"] as? [[String: Any]])?.first)
        #expect(first["id"] as? String == "q1" && first["header"] as? String == "Scope")
        #expect(first["selected"] as? [String] == ["Small"] && first["customText"] as? String == "Plus tests")
        #expect(first["answer"] as? String == "Small, Plus tests")
    }

    @Test("What a card can't show is refused before anyone is asked")
    func validates() async throws {
        let one: [String: Any] = ["question": "Which?"]
        let refused: [[String: Any]] = [
            ["questions": [[String: Any]]()],
            ["questions": Array(repeating: one, count: 9)],
            ["questions": [["question": " \u{200B} "]]],
            ["questions": [["id": "a", "question": "One?"], ["id": "a", "question": "Two?"]]],
            ["questions": [["question": "Which?", "options": (0...12).map { "Option \($0)" }]]],
            ["questions": [["question": "Which?", "options": [["description": "No label"]]]]],
            ["questions": [["question": String(repeating: "a", count: 2_001)]]],
        ]
        for arguments in refused {
            let person = Person()
            let result = try await ask(arguments, of: person)
            #expect(result.isError && person.asked.isEmpty, "\(arguments)")
        }
    }

    @Test("A dismissed card says so, and without a chat to ask in the agent hears it can't")
    func cancels() async throws {
        let arguments = ["questions": [["question": "Which?"]]]
        let dismissed = try await ask(arguments, of: Person(submits: false))
        #expect(!dismissed.isError)
        #expect(
            OhmJSON.parseObject(dismissed.contentJSON) as? [String: Bool] == ["submitted": false, "cancelled": true])
        #expect(try await ask(arguments, of: nil).isError)
    }

    @Test("Codex's requestUserInput is answered by question ID", arguments: [true, false])
    func codex(submits: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try agent(
            """
            def say(value): print(json.dumps(value), flush=True)
            for raw in sys.stdin:
                message = json.loads(raw)
                method = message.get("method")
                if method == "initialize": say({"id": message["id"], "result": {}})
                if method == "thread/start": say({"id": message["id"], "result": {"thread": {"id": "t"}}})
                if method == "turn/start":
                    say({"id": message["id"], "result": {"turn": {"id": "u"}}})
                    options = [{"label": "Small (Recommended)", "description": "One file"}, {"label": "Large", "description": ""}]
                    question = {"id": "scope", "header": "Scope", "question": "How much?", "isOther": True, "isSecret": False, "options": options}
                    say({"id": 90, "method": "item/tool/requestUserInput", "params": {"threadId": "t", "turnId": "u", "itemId": "i", "isBlocking": True, "questions": [question]}})
                if message.get("id") == 90:
                    say({"method": "item/completed", "params": {"item": {"type": "agentMessage", "id": "m", "text": json.dumps(message["result"], sort_keys=True)}}})
                    say({"method": "turn/completed", "params": {"turn": {"status": "completed"}}})
            """)
        let person = Person(words: "Plus tests", submits: submits)
        let events = await run(CodexHarness(executablePath: script, mode: .appServer), asking: person)
        let question = try #require(person.asked.first?.questions.first)
        #expect(question.id == "scope" && question.header == "Scope" && question.allowsOther)
        #expect(question.options.first?.title == "Small" && question.options.first?.description == "One file")
        #expect(
            events.last
                == .completed(
                    finalText: submits
                        ? #"{"answers": {"scope": {"answers": ["Small (Recommended)", "Plus tests"]}}}"#
                        : #"{"answers": {}}"#))
        #expect(events.contains(.toolCallFinished(name: "ask_question", callID: "i", isError: false)))
        let summary = AgentStepWork(output: "Scope: Small, Plus tests")
        #expect(events.contains(.toolCallWork(callID: "i", summary)) == submits)
    }

    @Test("Claude Code's AskUserQuestion is answered by the words of its questions", arguments: [true, false])
    func claude(submits: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try agent(
            """
            for raw in sys.stdin:
                message = json.loads(raw)
                if message["type"] == "user":
                    options = [{"label": "A", "description": "First"}, {"label": "B", "description": "Second"}]
                    question = {"question": " Which one? ", "header": "Pick", "multiSelect": True, "options": options}
                    request = {"subtype": "can_use_tool", "tool_name": "AskUserQuestion", "input": {"questions": [question]}}
                    print(json.dumps({"type": "control_request", "request_id": "q", "request": request}), flush=True)
                if message["type"] == "control_response":
                    print(json.dumps({"type": "result", "result": json.dumps(message["response"]["response"], sort_keys=True)}), flush=True)
            """)
        let person = Person(words: "And C", submits: submits)
        let events = await run(ClaudeCodeHarness(executablePath: script), asking: person)
        guard case .completed(let text) = events.last else {
            Issue.record("Claude never heard back: \(String(describing: events.last))")
            return
        }
        let answer = try #require(OhmJSON.parseObject(text))
        #expect(person.asked.first?.questions.first?.isMultiSelect == true)
        #expect(answer["behavior"] as? String == (submits ? "allow" : "deny"))
        let input = answer["updatedInput"] as? [String: Any]
        #expect(input?["answers"] as? [String: String] == (submits ? [" Which one? ": "A, And C"] : nil))
        #expect((input?["questions"] as? [[String: Any]])?.count == (submits ? 1 : nil))
        #expect((answer["message"] as? String == "The user dismissed the question prompt.") == !submits)
    }

    @Test("Claude Code offers its question tool in Full Access once someone can answer it")
    func claudeArguments() {
        func arguments(_ handler: UserQuestionHandler?) -> [String] {
            ClaudeCodeHarness.buildArguments(
                executablePath: "claude",
                request: HarnessRequest(
                    prompt: "go", workingDirectory: folder,
                    policyContext: AgentPolicyContext(trustDialMode: .handsFree), permissionMode: .fullAccess,
                    questionHandler: handler),
                mcpConfigPath: nil, inputFormatStreamJSON: true)
        }
        #expect(arguments({ _ in .cancelled }).contains("--permission-prompt-tool"))
        #expect(!arguments(nil).contains("--permission-prompt-tool"))
    }

    // MARK: - Actions

    private func ask(
        _ arguments: [String: Any], of person: Person?, mode: TrustDialMode = .ask
    ) async throws -> AgentToolResult {
        let dispatcher = AgentToolDispatcher(artifactsDirectory: folder)
        if let person { await dispatcher.setQuestionHandler { person.answer($0) } }
        return await dispatcher.dispatch(
            AgentToolCall(name: "ask_question", argumentsJSON: OhmJSON.string(arguments)),
            context: AgentPolicyContext(trustDialMode: mode))
    }

    private func run(_ harness: any HarnessTransport, asking person: Person) async -> [HarnessEvent] {
        var events: [HarnessEvent] = []
        let request = HarnessRequest(
            prompt: "go", workingDirectory: folder, policyContext: AgentPolicyContext(trustDialMode: .handsFree),
            permissionMode: .fullAccess, persistSession: true, questionHandler: { person.answer($0) })
        for await event in await harness.start(request: request) { events.append(event) }
        await harness.stop()
        return events
    }

    private func agent(_ body: String) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("agent")
        try "#!/usr/bin/python3\nimport json, sys\n\(body)\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script.path
    }
}
