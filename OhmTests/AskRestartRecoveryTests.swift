import Foundation
import OhmAgentRuntime
import OhmCore
import XCTest

@testable import Ohm

/// What Ask does with a turn that a quit or crash cut short, from one launch to the next.
@MainActor
final class AskRestartRecoveryTests: XCTestCase {
    // MARK: - Variables

    private let root = FileManager.default.temporaryDirectory.appending(path: "ohm-restart-\(UUID().uuidString)")
    private let spaceID = UUID()

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Actions - Resuming

    func testAQuitKeepsItsWatchesAndGoesOnOnce() async throws {
        let first = await launch()
        let chat = first.store.startThread(in: spaceID)
        var cancelled = 0
        first.store.orchestration.onCancelAllBackgroundTasks = { _ in cancelled += 1 }
        first.store.orchestration.onCancelBackgroundTask = { _, _ in cancelled += 1 }
        first.store.send("Compare the fares", in: chat.id)
        first.store.registerBackgroundTask(AskPendingBackgroundTask(id: "job", title: "Build"), in: chat.id)
        XCTAssertTrue(first.store.enqueue("Then book one", in: chat.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ledgerURL().path), "A crash finds the running turn.")

        // The app may exit as soon as this returns.
        first.store.suspendForRestart()
        XCTAssertEqual(cancelled, 0)
        let permissions = try FileManager.default.attributesOfItem(atPath: ledgerURL().path)[.posixPermissions]
        XCTAssertEqual((permissions as? NSNumber)?.intValue, 0o600)

        let second = await launch()
        let cut = try XCTUnwrap(second.store.thread(chat.id)?.turns.last)
        XCTAssertEqual(cut.state, .stopped)
        XCTAssertTrue(cut.endedByQuit)
        second.store.resumeBackgroundWork()
        second.store.resumeBackgroundWork()
        try await waitUntil { second.backend.requests.count == 1 }
        let request = try XCTUnwrap(second.backend.requests.first)
        XCTAssertEqual(request.priorTurns.map(\.id), [cut.id])
        XCTAssertTrue(request.prompt.contains("Ohm restarted"))
        XCTAssertTrue(request.personRequest.hasPrefix("Compare the fares"))

        second.backend.complete(chat.id)
        try await waitUntil { second.backend.requests.count == 2 }
        XCTAssertEqual(second.backend.requests.last?.prompt, "Then book one", "What waited goes on after it.")
        second.backend.complete(chat.id)
        try await waitUntil { second.store.thread(chat.id)?.isRunning == false }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerURL().path), "Nothing is left to wake Ask for.")
    }

    func testCrashesGoOnTwiceAndThenWaitForThePerson() async throws {
        var launched = await launch()
        let chat = launched.store.startThread(in: spaceID)
        launched.store.send("Compare the fares", in: chat.id)
        for attempt in 1...2 {
            launched.store.saveNow()
            launched = await launch(after: Double(attempt) * 30)
            launched.store.resumeBackgroundWork()
            let backend = launched.backend
            try await waitUntil { backend.requests.count == 1 }
            XCTAssertEqual(launched.store.restartLedger?.entries[chat.id]?.attemptCount, attempt)
            XCTAssertTrue(try XCTUnwrap(backend.requests.first).personRequest.hasPrefix("Compare the fares"))
        }
        launched.store.saveNow()
        launched = await launch(after: 90)
        launched.store.resumeBackgroundWork()
        try await settle(launched.store)
        XCTAssertTrue(launched.backend.requests.isEmpty)
        let turn = try XCTUnwrap(launched.store.thread(chat.id)?.turns.last)
        XCTAssertTrue(turn.endedByQuit)
        launched.store.continueTurn(turn.id, in: chat.id)
        XCTAssertEqual(launched.backend.requests.count, 1)
        XCTAssertEqual(launched.store.restartLedger?.entries[chat.id]?.attemptCount, 0, "The person starts afresh.")
    }

    func testACrashBeforeTheResumedTurnWasSavedStillCounts() async throws {
        let first = await launch()
        let chat = first.store.startThread(in: spaceID)
        first.store.send("Compare the fares", in: chat.id)
        first.store.suspendForRestart()
        let ledger = try XCTUnwrap(first.store.restartLedger)
        XCTAssertNotNil(
            ledger.claim(
                chat.id, isAllowed: true, isLocal: true, isOpen: true, isInterrupted: true, isRetired: false,
                relaunchedAt: Date()))

        let second = await launch(after: 30)
        second.store.resumeBackgroundWork()
        try await waitUntil { second.backend.requests.count == 1 }
        XCTAssertEqual(second.store.restartLedger?.entries[chat.id]?.attemptCount, 2)
    }

    func testADelegatedChatGoesOnFirstAndStillWakesItsParent() async throws {
        let first = await launch()
        let parent = first.store.startThread(in: spaceID)
        first.store.send("Review it", in: parent.id)
        let parentTurn = try XCTUnwrap(first.store.thread(parent.id)?.runningTurn)
        let task = try await first.store.delegateTask(
            AgentDelegateTaskRequest(task: "Audit", title: "Audit", mode: .async, callerTrustDial: .look),
            from: parent.id, turn: parentTurn.id)
        let childID = try XCTUnwrap(UUID(uuidString: task.childThreadId))
        first.store.suspendForRestart()

        let second = await launch()
        second.store.resumeBackgroundWork()
        try await waitUntil { second.backend.requests.count == 2 }
        XCTAssertEqual(second.backend.requests.map(\.threadID), [childID, parent.id])
        second.backend.complete(parent.id)
        try await waitUntil { second.store.thread(parent.id)?.isRunning == false }
        XCTAssertTrue(second.store.isWaitingForBackgroundWork(for: parent.id))
        second.backend.complete(childID, "No issues")
        try await waitUntil { second.backend.requests.count == 3 }
        XCTAssertTrue(second.backend.requests[2].prompt.contains("No issues"))
    }

    func testOnlyAFewGoOnAtOnceAndWakesWaitForThem() async throws {
        let first = await launch()
        var chats: [UUID] = []
        for index in 0..<4 {
            let chat = first.store.startThread(in: spaceID)
            first.store.send("Task \(index)", in: chat.id)
            chats.append(chat.id)
        }
        first.store.suspendForRestart()

        let second = await launch()
        second.store.resumeBackgroundWork()
        second.store.enqueueWake(
            AskWakeNotification(source: .backgroundTask, outcome: "done", summary: "Built", taskIDs: ["job"]),
            prompt: "Built", in: chats[0])
        try await waitUntil { second.backend.requests.count == 3 }
        try await settle(second.store)
        XCTAssertEqual(second.backend.requests.map(\.threadID), chats.reversed().dropLast())
        second.backend.complete(chats[3])
        try await waitUntil { second.backend.requests.count == 4 }
        XCTAssertTrue(second.backend.requests[3].prompt.contains("Ohm restarted"), "Its own turn goes on first.")
        second.backend.complete(chats[0])
        try await waitUntil { second.backend.requests.count == 5 }
        XCTAssertEqual(second.backend.requests[4].prompt, "Built")
    }

    // MARK: - Actions - Staying put

    func testWhatIsThePersonsToDecideNeverGoesOn() async throws {
        typealias Step = @MainActor (AskSessionStore, RestartStubBackend, UUID) async throws -> Void
        let nothing: Step = { _, _, _ in }
        let approval = BrowserAskApproval(id: UUID(), summary: "Pay", site: "example.com", toolName: "browser_act")
        let secret = BrowserAskSecretPrompt(
            id: UUID(), label: "Token", reason: "", fields: [], threadTitle: nil, providerName: nil,
            workspaceName: nil, deliveryDescription: nil, ttlSeconds: nil, url: nil)
        let cases: [(name: String, before: Step, after: Step, delay: TimeInterval)] = [
            ("stopped", { store, _, id in store.stop(id) }, nothing, 0),
            (
                "completed",
                { store, backend, id in
                    backend.complete(id)
                    try await self.waitUntil { store.thread(id)?.isRunning == false }
                }, nothing, 0
            ),
            (
                "failed",
                { store, backend, id in
                    backend.emit(.failed("There's an issue with the selected model"), in: id)
                    try await self.waitUntil { store.thread(id)?.isRunning == false }
                }, nothing, 0
            ),
            (
                "awaiting approval",
                { store, backend, id in
                    backend.emit(.approval(approval), in: id)
                    try await self.waitUntil { store.thread(id)?.pendingApproval != nil }
                }, nothing, 0
            ),
            ("awaiting a secret", { store, _, id in store.setPendingSecretPrompt(secret, for: id) }, nothing, 0),
            (
                "awaiting an answer",
                { store, _, id in
                    let question = UserQuestionItem(id: "a", question: "Which one?")
                    store.setPendingQuestion(UserQuestionRequest(questions: [question]), for: id)
                }, nothing, 0
            ),
            ("settled", nothing, { store, _, id in XCTAssertTrue(store.settleThread(id)) }, 0),
            ("locked", nothing, { store, _, _ in store.isSpaceLocked = { _ in true } }, 0),
            ("private", nothing, { store, _, _ in store.isPrivateSpace = { _ in true } }, 0),
            ("turned off", nothing, { store, _, _ in store.allowsRestartResume = { false } }, 0),
            ("stale", nothing, nothing, 31 * 60),
        ]
        for quits in [true, false] {
            for item in cases {
                let name = "\(item.name)-\(quits ? "quit" : "crash")"
                let first = await launch(name)
                let chat = first.store.startThread(in: spaceID)
                first.store.send("Compare the fares", in: chat.id)
                try await item.before(first.store, first.backend, chat.id)
                if quits { first.store.suspendForRestart() } else { first.store.saveNow() }
                // What the agent's end says once Ohm quits changes nothing any more.
                if quits {
                    first.store.setPendingSecretPrompt(nil, for: chat.id)
                    first.store.setPendingQuestion(nil, for: chat.id)
                }

                let second = await launch(name, after: item.delay)
                try await item.after(second.store, second.backend, chat.id)
                second.store.resumeBackgroundWork()
                try await settle(second.store)
                XCTAssertTrue(second.backend.requests.isEmpty, name)
                XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerURL(name).path), name)
            }
        }
    }

    func testWhatThePersonDoesWhileOhmOpensComesFirst() async throws {
        let cases: [(name: String, act: @MainActor (AskSessionStore, UUID) -> Void, requests: Int)] = [
            ("continue", { store, id in store.continueTurn(store.thread(id)!.turns.last!.id, in: id) }, 1),
            ("submit", { store, id in _ = store.submit(prompt: "Something else", in: id) }, 1),
            ("stop", { store, id in store.stop(id) }, 0),
            ("delete", { store, id in store.deleteThread(id) }, 0),
            ("dial", { store, _ in store.stopFreeAgents() }, 0),
            ("quit", { store, _ in store.suspendForRestart() }, 0),
        ]
        for item in cases {
            let first = await launch(item.name)
            let chat = first.store.startThread(in: spaceID)
            first.store.send("Compare the fares", in: chat.id)
            first.store.suspendForRestart()

            let second = await launch(item.name)
            second.store.restartSettleDelay = .milliseconds(80)
            second.store.resumeBackgroundWork()
            item.act(second.store, chat.id)
            try await Task.sleep(for: .milliseconds(160))
            XCTAssertEqual(second.backend.requests.count, item.requests, item.name)
            XCTAssertFalse(second.backend.requests.contains { $0.prompt.contains("Ohm restarted") }, item.name)
            XCTAssertEqual(second.store.restartLedger?.interruptions.count, item.name == "quit" ? 1 : 0, item.name)
        }
    }

    // MARK: - Actions - Support

    private func ledgerURL(_ name: String = "ask") -> URL {
        root.appending(path: "\(name)/restart-recovery.json")
    }

    /// Opens Ask on what the last launch left, `delay` seconds from now.
    private func launch(
        _ name: String = "ask", after delay: TimeInterval = 0
    ) async -> (store: AskSessionStore, backend: RestartStubBackend) {
        let backend = RestartStubBackend()
        let store = AskSessionStore(
            local: backend, remote: RestartStubBackend(),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive(url: root.appending(path: "\(name)/threads.json")))
        store.isSpaceLocked = { _ in false }
        store.isPrivateSpace = { _ in false }
        store.localHostLoadProvider = {
            .sample(activeTurns: 0, maxConcurrentTurns: 4, memoryPressure: .normal)
        }
        store.allowsRestartResume = { true }
        store.restartSettleDelay = .zero
        store.restartLedger?.now = { Date().addingTimeInterval(delay) }
        await store.refreshProviders()
        return (store, backend)
    }

    /// Waits until Ask went through every turn that was cut short.
    private func settle(_ store: AskSessionStore) async throws {
        try await waitUntil { store.restartSettling == nil }
        try await Task.sleep(for: .milliseconds(20))
    }

    private func waitUntil(_ isTrue: @MainActor () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<400 where !isTrue() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isTrue(), "Timed out", line: line)
    }
}

@MainActor
private final class RestartStubBackend: BrowserAskBackend {
    private(set) var requests: [BrowserAskTurnRequest] = []
    private var continuations: [UUID: AsyncStream<BrowserAskEvent>.Continuation] = [:]

    func providers() async -> [BrowserAskProvider] {
        [
            BrowserAskProvider(
                id: "claude", title: "Claude Code", symbol: "sparkles",
                models: [
                    BrowserAskModel(
                        id: "sonnet", title: "Sonnet", efforts: [], defaultEffortID: "high", isDefault: true)
                ], isReady: true)
        ]
    }

    func run(_ request: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        requests.append(request)
        return AsyncStream { continuations[request.threadID] = $0 }
    }

    func emit(_ event: BrowserAskEvent, in threadID: UUID) { continuations[threadID]?.yield(event) }

    func complete(_ threadID: UUID, _ reply: String = "Done") {
        emit(.completed(reply), in: threadID)
        continuations.removeValue(forKey: threadID)?.finish()
    }

    func stop(threadID: UUID, turnID: UUID, remoteSessionID: UUID?, hostDeviceID: UUID?) async {
        continuations.removeValue(forKey: threadID)?.finish()
    }
    func answer(approvalID: UUID, allowed: Bool, always: Bool, hostDeviceID: UUID?) async -> Bool { false }
    func shutdown() async {}
}
