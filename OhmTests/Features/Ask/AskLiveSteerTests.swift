import OhmAgentRuntime
import OhmCore
import XCTest

@testable import Ohm

/// An agent that goes on in its turn as messages join it, and calls Ohm's tools over the socket it was given.
private actor SteeredAgent: HarnessTransport {
    // MARK: - Types

    /// A tool call that stays out until Ohm answers it.
    static let stuckCode = "await new Promise(() => {})"

    // MARK: - Variables

    nonisolated let kind = HarnessKind.codex
    private(set) var requests: [HarnessRequest] = []
    private(set) var steers: [String] = []
    private(set) var interrupts = 0
    /// Whether each message to come may join the turn. Any past these may.
    private var steerAnswers: [Bool]
    private var events: AsyncStream<HarnessEvent>.Continuation?
    private var socket: Int32?
    private var replies: [Int: String] = [:]

    var hasWarmSession: Bool { true }
    var isToolCallBusy: Bool { requests.last?.isToolCallBusy?() == true }

    // MARK: - Initializers

    init(steerAnswers: [Bool] = []) { self.steerAnswers = steerAnswers }

    // MARK: - Actions - Turns

    func start(request: HarnessRequest) -> AsyncStream<HarnessEvent> {
        requests.append(request)
        return nextStream()
    }

    func steer(prompt: String) async -> AsyncStream<HarnessEvent>? {
        let isTaken = steerAnswers.isEmpty || steerAnswers.removeFirst()
        // As long as an agent takes to answer, so that messages sent together overlap.
        try? await Task.sleep(for: .milliseconds(50))
        guard isTaken else { return nil }
        steers.append(prompt)
        return nextStream()
    }

    func interrupt() -> Bool {
        interrupts += 1
        events?.finish()
        return true
    }

    func stop() { events?.finish() }

    func complete(_ text: String) {
        events?.yield(.completed(finalText: text))
        events?.finish()
    }

    private func nextStream() -> AsyncStream<HarnessEvent> {
        events?.finish()
        let (stream, continuation) = AsyncStream<HarnessEvent>.makeStream()
        events = continuation
        return stream
    }

    // MARK: - Actions - Tools

    func call(_ id: Int, code: String) throws {
        let fd = try connected()
        send(
            [
                "jsonrpc": "2.0", "id": id, "method": "tools/call",
                "params": ["name": "browser_repl", "arguments": ["code": code, "timeoutSeconds": 60]],
            ], to: fd)
    }

    func reply(to id: Int) -> String? { replies[id] }

    func hangUp() {
        if let socket { shutdown(socket, SHUT_RDWR) }
        socket = nil
    }

    private func connected() throws -> Int32 {
        if let socket { return socket }
        let request = try XCTUnwrap(requests.last)
        let fd = try XCTUnwrap(OhmMCPStdioBridge.connectUnixSocket(path: XCTUnwrap(request.mcpSocketPath)))
        socket = fd
        Thread.detachNewThread { [weak self] in
            while let line = OhmMCPStdioBridge.readLineFromFD(fd), !line.isEmpty {
                guard let reply = OhmJSON.parseObject(line), let id = reply["id"] as? Int else { continue }
                Task { await self?.take(line, for: id) }
            }
            close(fd)
        }
        send(
            ["jsonrpc": "2.0", "id": 0, "method": "ohm_auth", "params": ["nonce": request.mcpNonce ?? ""]], to: fd)
        return fd
    }

    private func take(_ reply: String, for id: Int) { replies[id] = reply }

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

    // MARK: - Actions - Tests

    func testAMessageThatJoinsATurnLeavesTheAgentNoToolCallToWaitForForever() async throws {
        let agent = SteeredAgent()
        try await withStuckTurn(of: agent) { store, chatID in
            XCTAssertTrue(store.send("Only the ones with a balcony", in: chatID))
            try await waitUntil("the message to join") { await agent.steers.count == 1 }
            // The agent has read the message by now, so what it calls next is no part of the earlier work.
            try await Task.sleep(for: .milliseconds(600))
            let early = await agent.reply(to: 1)
            XCTAssertNil(early, "A tool that may still finish by itself has a moment to.")
            try await agent.call(2, code: "return 6 * 7")
            try await agent.call(3, code: SteeredAgent.stuckCode)

            try await waitUntil("an answer to the first call") { await agent.reply(to: 1) != nil }
            let reply = await agent.reply(to: 1)
            XCTAssertTrue(reply?.contains("steered_by_user") == true, reply ?? "")
            try await waitUntil("an answer to the second call") { await agent.reply(to: 2) != nil }
            let answer = await agent.reply(to: 2)
            XCTAssertTrue(answer?.contains("42") == true, answer ?? "")
            try await Task.sleep(for: .milliseconds(300))
            let isBusy = await agent.isToolCallBusy
            let later = await agent.reply(to: 3)
            XCTAssertTrue(isBusy)
            XCTAssertNil(later, "A call from after the message goes on.")
            let (runs, interrupts) = await (agent.requests.count, agent.interrupts)
            XCTAssertEqual(runs, 1)
            XCTAssertEqual(interrupts, 0)
            try await finish(agent, in: chatID, of: store)
        }
    }

    func testMessagesSentTogetherAllLeaveTheTurnRunning() async throws {
        let agent = SteeredAgent()
        try await withStuckTurn(of: agent) { store, chatID in
            for prompt in ["With a balcony", "And a garden", "Near the park"] {
                XCTAssertTrue(store.send(prompt, in: chatID))
                try await Task.sleep(for: .milliseconds(20))
            }
            try await waitUntil("an answer to the call") { await agent.reply(to: 1) != nil }
            let reply = await agent.reply(to: 1)
            XCTAssertTrue(reply?.contains("steered_by_user") == true, reply ?? "")
            let (runs, interrupts, steers) = await (agent.requests.count, agent.interrupts, agent.steers)
            XCTAssertEqual(runs, 1)
            XCTAssertEqual(interrupts, 0)
            XCTAssertEqual(steers.count, 3)
            XCTAssertEqual(steers.last?.contains("Near the park"), true)
            try await finish(agent, in: chatID, of: store)
        }
    }

    /// The message it turns down is followed by another before the agent has answered.
    func testATurnThatTakesNoMessageAnswersItsToolCallBeforeTheNextBegins() async throws {
        let agent = SteeredAgent(steerAnswers: [false, false])
        try await withStuckTurn(of: agent) { store, chatID in
            XCTAssertTrue(store.send("Only the ones with a balcony", in: chatID))
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertTrue(store.send("And a garden", in: chatID))
            try await waitUntil("the next turn") { await agent.requests.count == 2 }
            try await waitUntil("an answer to the call") { await agent.reply(to: 1) != nil }
            let reply = await agent.reply(to: 1)
            XCTAssertTrue(reply?.contains("steered_by_user") == true, reply ?? "")
            let prompt = await agent.requests.last?.prompt
            XCTAssertTrue(prompt?.contains("And a garden") == true, prompt ?? "")
            try await agent.call(2, code: "return 6 * 7")
            try await waitUntil("an answer to the next call") { await agent.reply(to: 2) != nil }
            let answer = await agent.reply(to: 2)
            XCTAssertTrue(answer?.contains("42") == true, answer ?? "")
            try await finish(agent, in: chatID, of: store)
        }
    }
}
