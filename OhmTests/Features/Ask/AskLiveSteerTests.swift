import OhmAgentRuntime
import OhmCore
import XCTest

@testable import Ohm

/// Holds whoever passes while it is closed.
private actor Gate {
    private(set) var arrivals = 0
    private var isOpen = true
    private var held: [CheckedContinuation<Void, Never>] = []

    func close() { isOpen = false }

    func open() {
        isOpen = true
        for passer in held { passer.resume() }
        held = []
    }

    func pass() async {
        arrivals += 1
        if !isOpen { await withCheckedContinuation { held.append($0) } }
    }
}

/// An agent that goes on in its turn as messages join it, and calls Ohm's tools over the socket it was given.
private actor SteeredAgent: HarnessTransport {
    // MARK: - Types

    /// A script that runs until Ohm ends it.
    static let stuckCode = "await new Promise(() => {})"

    // MARK: - Variables

    nonisolated let kind = HarnessKind.codex
    nonisolated let steering = Gate()
    nonisolated let stopping = Gate()
    private(set) var requests: [HarnessRequest] = []
    private(set) var steers: [String] = []
    private(set) var interrupts = 0
    private(set) var approval: Bool?
    /// Whether each message to come may join the turn. Any past these may.
    private var steerAnswers: [Bool]
    /// A call it makes the moment a message joins its turn.
    private let callAfterSteer: Int?
    /// Whether it asks for an approval the moment a message joins its turn.
    private let asksAfterSteer: Bool
    private var awaitsApproval = false
    private var events: AsyncStream<HarnessEvent>.Continuation?
    private var socket: Int32?
    private var replies: [Int: String] = [:]

    var hasWarmSession: Bool { true }
    var isToolCallBusy: Bool { requests.last?.isToolCallBusy?() == true }

    // MARK: - Initializers

    init(steerAnswers: [Bool] = [], callAfterSteer: Int? = nil, asksAfterSteer: Bool = false) {
        self.steerAnswers = steerAnswers
        self.callAfterSteer = callAfterSteer
        self.asksAfterSteer = asksAfterSteer
    }

    // MARK: - Actions - Turns

    func start(request: HarnessRequest) -> AsyncStream<HarnessEvent> {
        requests.append(request)
        return nextStream()
    }

    func steer(prompt: String) async -> AsyncStream<HarnessEvent>? {
        let turn = requests.count
        await steering.pass()
        // Codex reads nothing while it waits for an approval, and a message it doesn't take in time counts as refused.
        let deadline = ContinuousClock.now + .seconds(2)
        while awaitsApproval, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        guard !awaitsApproval, events != nil, requests.count == turn, steerAnswers.isEmpty || steerAnswers.removeFirst()
        else { return nil }
        steers.append(prompt)
        if let callAfterSteer { try? call(callAfterSteer, code: Self.stuckCode) }
        if asksAfterSteer { try? askForApproval() }
        return nextStream()
    }

    func interrupt() -> Bool {
        guard events != nil else { return false }
        interrupts += 1
        endStream()
        return true
    }

    func stop() async {
        await stopping.pass()
        endStream()
    }

    func emit(_ event: HarnessEvent) { events?.yield(event) }

    func complete(_ text: String) {
        emit(.completed(finalText: text))
        endStream()
    }

    func askForApproval() throws {
        let ask = try XCTUnwrap(requests.last?.policyContext.approvalHandler)
        awaitsApproval = true
        approval = nil
        Task {
            approval = await ask(
                AgentApprovalRequest(
                    toolName: "shell", domain: "", actionSummary: "Remove the drafts", reversibility: .irreversible))
            awaitsApproval = false
        }
    }

    private func endStream() {
        events?.finish()
        events = nil
    }

    private func nextStream() -> AsyncStream<HarnessEvent> {
        endStream()
        let (stream, continuation) = AsyncStream<HarnessEvent>.makeStream()
        events = continuation
        return stream
    }

    // MARK: - Actions - Tools

    func call(_ id: Int, code: String) throws {
        try call(id, "browser_repl", ["code": code, "timeoutSeconds": 60])
    }

    /// Has Ohm answer a call that waits for no other, so whatever it wrote before has been read as well.
    func callSomethingQuick(_ id: Int) throws { try call(id, "tool_search", ["query": "screenshot"]) }

    func reply(to id: Int) -> String? { replies[id] }

    func hangUp() {
        if let socket { shutdown(socket, SHUT_RDWR) }
        socket = nil
    }

    private func call(_ id: Int, _ tool: String, _ arguments: [String: Any]) throws {
        let fd = try connected()
        send(
            [
                "jsonrpc": "2.0", "id": id, "method": "tools/call",
                "params": ["name": tool, "arguments": arguments],
            ], to: fd)
    }

    private func connected() throws -> Int32 {
        if let socket { return socket }
        let request = try XCTUnwrap(requests.last)
        let fd = try XCTUnwrap(OhmMCPStdioBridge.connectUnixSocket(path: XCTUnwrap(request.mcpSocketPath)))
        socket = fd
        let (lines, continuation) = AsyncStream<String>.makeStream()
        Thread.detachNewThread {
            while let line = OhmMCPStdioBridge.readLineFromFD(fd), !line.isEmpty { continuation.yield(line) }
            continuation.finish()
            close(fd)
        }
        Task { for await line in lines { take(line) } }
        send(
            ["jsonrpc": "2.0", "id": 0, "method": "ohm_auth", "params": ["nonce": request.mcpNonce ?? ""]], to: fd)
        return fd
    }

    private func take(_ line: String) {
        if let id = OhmJSON.parseObject(line)?["id"] as? Int { replies[id] = line }
    }

    private func send(_ message: [String: Any], to fd: Int32) {
        guard var line = try? JSONSerialization.data(withJSONObject: message) else { return }
        line.append(0x0A)
        _ = OhmMCPStdioBridge.writeAll(fd: fd, data: line)
    }
}

/// A message that joins the turn an agent is in, while one of Ohm's tools still works for that agent.
@MainActor
final class AskLiveSteerTests: XCTestCase {
    // MARK: - Variables

    private let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    // MARK: - Actions - Setup

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Runs `body` with a chat whose agent is `agent`, in a turn that waits for a tool call.
    private func withStuckTurn(
        of agent: SteeredAgent, _ body: (_ store: AskSessionStore, _ chatID: UUID) async throws -> Void
    ) async throws {
        let app = try BrowserMacApplication()
        let space = try XCTUnwrap(app.browser.shownSpace)
        let bridge = OhmOhmBrowserBridge(application: app)
        let codex = DiscoveredHarness(
            name: "codex", executablePath: "/usr/bin/true", authStatus: .authenticated, providerID: "codex")
        let settings = LocalProviderSettingsService(
            storageURL: dir.appending(path: "providers.json"),
            scanOverride: { _, _ in .init(loginShell: "/bin/zsh", discoveryPATH: [], harnesses: [codex]) })
        let backend = OhmMacAskBackend(
            browser: bridge, memory: try XCTUnwrap(app.ohm.activate().ask.memoryLearner),
            providerSettings: settings, sessionArchive: OhmLocalArchive(url: dir.appending(path: "sessions.json")))
        let store = AskSessionStore(
            local: backend, remote: TestBrowserAskBackend(),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive(url: dir.appending(path: "threads.json")))
        await store.refreshProviders()
        let chatID = store.startThread(in: space.id).id
        let permissions = bridge.trust(of: chatID).permissions
        let folder = OhmMacAskBackend.folder(
            chosen: nil, named: nil, permissions: permissions, isPrivateSpace: false)
        let harness = try XCTUnwrap(settings.enabledHarnesses().first)
        backend.transports[chatID] = .init(
            providerID: "codex", sessionID: UUID(),
            fingerprint: harness.runtimeFingerprint(
                credentialEpoch: ProviderAuthController.credentialEpoch(for: "codex")),
            spawnDirectoryPath: HarnessRequest.spawnDirectory(
                for: folder, in: HarnessPermissionMode(permissions.folder(folder != nil, isPrivateSpace: false))
            ).path,
            transport: agent, handoffDelivered: true)

        XCTAssertTrue(store.send("Compare the flats", in: chatID))
        try await waitUntil("the first turn") { await agent.requests.count == 1 }
        try await agent.call(1, code: SteeredAgent.stuckCode)
        try await waitUntil("the tool call") { await agent.isToolCallBusy }
        try await body(store, chatID)
        await agent.steering.open()
        await agent.stopping.open()
        await agent.hangUp()
        await backend.shutdown()
    }

    private func finish(_ agent: SteeredAgent, in chatID: UUID, of store: AskSessionStore) async throws {
        await agent.complete("Here they are")
        try await waitUntil("the chat to finish") { store.thread(chatID)?.isRunning == false }
        let turn = try XCTUnwrap(store.thread(chatID)?.turns.last)
        XCTAssertEqual(turn.state, .done)
        XCTAssertEqual(turn.reply, "Here they are")
    }

    private func assertAnswer(
        to call: Int, of agent: SteeredAgent, says kind: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await waitUntil("an answer to call \(call)", file: file, line: line) { await agent.reply(to: call) != nil }
        let reply = await agent.reply(to: call)
        XCTAssertTrue(reply?.contains(kind) == true, reply ?? "", file: file, line: line)
    }

    private func assertOneTurn(of agent: SteeredAgent, file: StaticString = #filePath, line: UInt = #line) async {
        let (runs, interrupts) = await (agent.requests.count, agent.interrupts)
        XCTAssertEqual(runs, 1, file: file, line: line)
        XCTAssertEqual(interrupts, 0, file: file, line: line)
    }

    // MARK: - Actions - Tests

    func testAMessageThatJoinsATurnEndsOnlyTheCallsFromBeforeIt() async throws {
        let agent = SteeredAgent(callAfterSteer: 2)
        try await withStuckTurn(of: agent) { store, chatID in
            XCTAssertTrue(store.send("Only the ones with a balcony", in: chatID))
            try await waitUntil("the message to join") { await agent.steers.count == 1 }
            let early = await agent.reply(to: 1)
            XCTAssertNil(early, "A tool that may still finish by itself has a moment to.")
            try await assertAnswer(to: 1, of: agent, says: "steered_by_user")
            try await agent.callSomethingQuick(3)
            try await waitUntil("an answer to the quick call") { await agent.reply(to: 3) != nil }
            let (later, isBusy) = await (agent.reply(to: 2), agent.isToolCallBusy)
            XCTAssertNil(later, "A call from after the message goes on.")
            XCTAssertTrue(isBusy)
            await assertOneTurn(of: agent)
            try await finish(agent, in: chatID, of: store)
        }
    }

    func testMessagesSentTogetherAllJoinTheTurnAndItsStepsGoOn() async throws {
        let agent = SteeredAgent()
        try await withStuckTurn(of: agent) { store, chatID in
            @MainActor func step() -> BrowserAskStep? { store.thread(chatID)?.turns.first?.steps.first }
            await agent.emit(.toolCallStarted(name: "shell", callID: "search"))
            try await waitUntil("the step") { step() != nil }

            await agent.steering.close()
            XCTAssertTrue(store.send("With a balcony", in: chatID))
            try await waitUntil("the first message to be on its way") { await agent.steering.arrivals == 1 }
            XCTAssertTrue(store.send("And a garden", in: chatID))
            XCTAssertTrue(store.send("Near the park", in: chatID))
            await agent.steering.open()

            try await waitUntil("the step to go on") { step()?.isActive == true }
            XCTAssertNil(step()?.wasInterrupted)
            await agent.emit(.toolCallFinished(name: "shell", callID: "search", isError: false))
            try await waitUntil("the step to finish") { step()?.isFinished == true }
            XCTAssertNil(step()?.wasInterrupted)
            try await assertAnswer(to: 1, of: agent, says: "steered_by_user")
            let steers = await agent.steers
            XCTAssertEqual(steers.count, 3)
            XCTAssertEqual(steers.last?.contains("Near the park"), true)
            await assertOneTurn(of: agent)
            try await finish(agent, in: chatID, of: store)
        }
    }

    /// The message it turns down is followed by another before the agent has answered.
    func testATurnThatTakesNoMessageAnswersItsToolCallBeforeTheNextBegins() async throws {
        let agent = SteeredAgent(steerAnswers: [false])
        try await withStuckTurn(of: agent) { store, chatID in
            await agent.steering.close()
            XCTAssertTrue(store.send("Only the ones with a balcony", in: chatID))
            try await waitUntil("the message to be on its way") { await agent.steering.arrivals == 1 }
            XCTAssertTrue(store.send("And a garden", in: chatID))
            await agent.steering.open()
            try await waitUntil("the next turn") { await agent.requests.count == 2 }
            try await assertAnswer(to: 1, of: agent, says: "steered_by_user")
            let prompt = await agent.requests.last?.prompt
            XCTAssertTrue(prompt?.contains("And a garden") == true, prompt ?? "")
            try await agent.call(2, code: "return 6 * 7")
            try await assertAnswer(to: 2, of: agent, says: "42")
            try await finish(agent, in: chatID, of: store)
        }
    }

    func testAnApprovalFromBeforeAMessageDoesNotKeepTheAgentFromIt() async throws {
        let agent = SteeredAgent()
        try await withStuckTurn(of: agent) { store, chatID in
            try await agent.askForApproval()
            try await waitUntil("the question") { store.thread(chatID)?.turns.last?.pendingApprovals.count == 1 }
            XCTAssertTrue(store.send("Leave the drafts", in: chatID))
            try await waitUntil("the message to join") { await agent.steers.count == 1 }
            let approval = await agent.approval
            XCTAssertEqual(approval, false)
            try await assertAnswer(to: 1, of: agent, says: "steered_by_user")
            await assertOneTurn(of: agent)
            try await finish(agent, in: chatID, of: store)
        }
    }

    /// The agent still asks through the turn it began with.
    func testAnApprovalAfterAMessageIsPutToThePersonInTheTurnThatJoined() async throws {
        let agent = SteeredAgent(asksAfterSteer: true)
        try await withStuckTurn(of: agent) { store, chatID in
            for prompt in ["Leave the drafts", "And the photos"] {
                XCTAssertTrue(store.send(prompt, in: chatID))
                try await waitUntil("the question") { store.thread(chatID)?.turns.last?.pendingApprovals.count == 1 }
                let approval = try XCTUnwrap(store.thread(chatID)?.turns.last?.pendingApprovals.first)
                store.answer(approval.id, allowed: true)
                try await waitUntil("the answer") { await agent.approval != nil }
                let isAllowed = await agent.approval
                XCTAssertEqual(isAllowed, true)
            }
            await assertOneTurn(of: agent)
            try await finish(agent, in: chatID, of: store)
        }
    }

    func testARestartLeavesTheStepsOfTheTurnBeforeItInterrupted() async throws {
        let agent = SteeredAgent(steerAnswers: [true, false])
        try await withStuckTurn(of: agent) { store, chatID in
            @MainActor func step() -> BrowserAskStep? { store.thread(chatID)?.turns.first?.steps.first }
            await agent.emit(.toolCallStarted(name: "shell", callID: "search"))
            try await waitUntil("the step") { step() != nil }
            XCTAssertTrue(store.send("With a balcony", in: chatID))
            try await waitUntil("the step to go on") { step()?.isActive == true }
            XCTAssertTrue(store.send("And a garden", in: chatID))
            try await waitUntil("the next turn") { await agent.requests.count == 2 }
            XCTAssertEqual(step()?.isFinished, true)
            XCTAssertEqual(step()?.wasInterrupted, true)
            try await finish(agent, in: chatID, of: store)
            XCTAssertEqual(step()?.wasInterrupted, true)
        }
    }

    func testAStopEndsTheMessagesOnTheirWayAndNothingOfTheNextTurn() async throws {
        for (takesOver, sendsAtOnce) in [(false, true), (true, true), (false, false), (true, false)] {
            let agent = SteeredAgent()
            try await withStuckTurn(of: agent) { store, chatID in
                await agent.steering.close()
                await agent.stopping.close()
                XCTAssertTrue(store.send("With a balcony", in: chatID))
                try await waitUntil("the message to be on its way") { await agent.steering.arrivals == 1 }
                XCTAssertTrue(store.send("And a garden", in: chatID))
                if takesOver { store.takeOver(chatID) } else { store.stop(chatID) }
                if sendsAtOnce { XCTAssertTrue(store.send("Look for a house", in: chatID)) }
                try await waitUntil("the stop") { await agent.stopping.arrivals == 1 }
                try await assertAnswer(to: 1, of: agent, says: "stopped_by_user")
                await agent.steering.open()
                if !sendsAtOnce { XCTAssertTrue(store.send("Look for a house", in: chatID)) }
                // Long enough for a turn that doesn't wait for the stop to begin.
                try await Task.sleep(for: .milliseconds(300))
                let early = await agent.requests.count
                XCTAssertEqual(early, 1)
                await agent.stopping.open()

                try await waitUntil("the next turn") { await agent.requests.count == 2 }
                let steers = await agent.steers
                XCTAssertFalse(steers.contains { $0.contains("And a garden") }, "\(steers)")
                try await agent.call(2, code: "return 6 * 7")
                try await assertAnswer(to: 2, of: agent, says: "42")
                try await finish(agent, in: chatID, of: store)
            }
        }
    }

    /// The history the agent is told of is put together off the main actor, just before the turn begins.
    func testAStopWhileATurnGetsReadyKeepsItFromTheAgent() async throws {
        let agent = SteeredAgent()
        try await withStuckTurn(of: agent) { store, chatID in
            try await finish(agent, in: chatID, of: store)
            let reply = String(repeating: "A flat with a balcony near the park. ", count: 500)
            store.update(chatID) {
                $0.turns += (0..<200).map {
                    BrowserAskTurn(id: UUID(), prompt: "Flat \($0)", reply: reply, state: .done)
                }
            }
            var isStopped = false
            store.onTurnEvent = { [weak store] _, _, event in
                guard case .memoryUsed = event, !isStopped else { return }
                isStopped = true
                store?.stop(chatID)
            }
            XCTAssertTrue(store.send("Compare them", in: chatID))
            try await waitUntil("the stop") { isStopped }
            XCTAssertTrue(store.send("Look for a house", in: chatID))
            try await waitUntil("the next turn") { await agent.requests.last?.prompt.contains("a house") == true }
            let runs = await agent.requests.count
            XCTAssertEqual(runs, 2)
            try await finish(agent, in: chatID, of: store)
        }
    }

    func testATurnThatEndsByItselfDoesNotSayThePersonStoppedIt() async throws {
        let agent = SteeredAgent()
        try await withStuckTurn(of: agent) { store, chatID in
            try await finish(agent, in: chatID, of: store)
            try await assertAnswer(to: 1, of: agent, says: "turn_ended")
        }
    }
}
