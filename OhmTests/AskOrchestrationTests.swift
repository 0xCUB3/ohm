import Foundation
import OhmAgentRuntime
import OhmCore
import XCTest

@testable import Ohm

@MainActor
final class AskOrchestrationTests: XCTestCase {
    private let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-orch-\(UUID().uuidString)")
    private lazy var archive = OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeBackend() -> StubOrchestrationBackend {
        StubOrchestrationBackend(providers: [
            BrowserAskProvider(
                id: "claude", title: "Claude Code", symbol: "sparkles",
                models: [
                    BrowserAskModel(
                        id: "claude-sonnet", title: "Sonnet",
                        efforts: [BrowserAskEffort(id: "high", title: "High")],
                        defaultEffortID: "high", isDefault: true)
                ], isReady: true),
            BrowserAskProvider(
                id: "codex", title: "Codex", symbol: "terminal",
                models: [
                    BrowserAskModel(
                        id: "gpt-6.2-sol", title: "GPT-6.2 Sol",
                        efforts: [BrowserAskEffort(id: "medium", title: "Medium")],
                        defaultEffortID: "medium", isDefault: true)
                ], isReady: true),
        ])
    }

    private func makeStore(local: StubOrchestrationBackend) -> AskSessionStore {
        let store = AskSessionStore(
            local: local,
            remote: StubOrchestrationBackend(providers: []),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: archive)
        store.isSpaceLocked = { _ in false }
        return store
    }

    func testCrossProviderDelegationFreshContextTrustCeilingAndParentWakeup() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()

        let spaceID = UUID()
        let folder = dir.appending(path: "proj").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var folderSettings = ChatFolderSettings()
        folderSettings.dial = .handsFree
        store.keep(folderSettings, for: folder)
        store.trust.dial = .look

        let parent = store.startThread(in: spaceID, workspacePath: folder)
        store.setModel(providerID: "claude", modelID: "claude-sonnet", effortID: "high", for: parent.id)
        store.send("Parent initial secret context", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        let parentTurnID = try XCTUnwrap(store.thread(parent.id)?.turns.first?.id)

        // Capabilities lists both providers and current chat metadata.
        let caps = store.orchestratorCapabilities(for: parent.id, search: nil)
        XCTAssertEqual(caps.currentProvider, "claude")
        XCTAssertEqual(caps.macs.first?.providers.map(\.id).sorted(), ["claude", "codex"])

        // Delegate from Claude parent to Codex child.
        let result = try await store.delegateTask(
            AgentDelegateTaskRequest(
                task: "Audit only this isolated task",
                target: AgentOrchestrationTarget(provider: "codex", model: "gpt-6.2-sol"),
                title: "Codex Audit",
                role: "Reviewer",
                isolation: .shared,
                mode: .async,
                callerTrustDial: .look),
            from: parent.id, turn: parentTurnID)

        let childID = try XCTUnwrap(UUID(uuidString: result.childThreadId))
        let taskID = try XCTUnwrap(UUID(uuidString: result.taskId))
        let child = try XCTUnwrap(store.thread(childID))
        XCTAssertEqual(child.providerID, "codex")
        XCTAssertEqual(child.modelID, "gpt-6.2-sol")
        XCTAssertEqual(child.parentThreadID, parent.id)
        XCTAssertEqual(child.delegatedDepth, 1)
        // Trust ceiling prevents escalating from .look parent even when folder has .handsFree.
        XCTAssertEqual(store.dial(of: childID), .look)

        // Child stays tucked out of top-level sidebar buckets when query is empty.
        let buckets = store.triageBuckets(in: spaceID, workingShelfEnabled: true)
        XCTAssertFalse((buckets.active + buckets.working + buckets.pinned).contains { $0.id == childID })

        // Fresh context: child request contains ONLY the delegated task, not parent prompt.
        await backend.waitForRun(threadID: childID)
        let childReq = try XCTUnwrap(backend.lastRequest(for: childID))
        XCTAssertTrue(childReq.prompt.contains("Audit only this isolated task"))
        XCTAssertFalse(childReq.prompt.contains("Parent initial secret context"))

        // Parent finishes its first turn before child completes so wakeup resumes parent directly.
        backend.emit(.completed("Parent waiting."), threadID: parent.id)
        backend.finish(threadID: parent.id)
        while store.thread(parent.id)?.isRunning == true { await Task.yield() }

        // Child completes -> records delegated step summary AND wakes parent thread.
        backend.emit(.completed("Found 0 issues."), threadID: childID)
        backend.finish(threadID: childID)
        while store.thread(childID)?.isRunning == true { await Task.yield() }

        let parentTurn = try XCTUnwrap(store.thread(parent.id)?.turns.first)
        let delegatedStep = try XCTUnwrap(parentTurn.steps.first { $0.delegated?.taskID == taskID })
        XCTAssertEqual(delegatedStep.delegated?.status, "done")
        XCTAssertEqual(delegatedStep.delegated?.summary, "Found 0 issues.")
        XCTAssertEqual(delegatedStep.delegated?.providerID, "codex")

        // Parent received the synthetic completion wakeup turn.
        let wokenTurn = try XCTUnwrap(store.thread(parent.id)?.turns.last)
        XCTAssertTrue(wokenTurn.prompt.contains("Delegated task \"Codex Audit\" [done]: Found 0 issues."))
    }

    func testRowsFollowTheChatsTheyLeadTo() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let parent = store.startThread(in: UUID())
        store.send("Start", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        let result = try await store.delegateTask(
            AgentDelegateTaskRequest(task: "Look", mode: .async, callerTrustDial: .look),
            from: parent.id, turn: XCTUnwrap(store.thread(parent.id)?.turns.first?.id))
        let childID = try XCTUnwrap(UUID(uuidString: result.childThreadId))
        await backend.waitForRun(threadID: childID)
        func state() throws -> BrowserAskStep.DelegatedSummary.State {
            let step = try XCTUnwrap(store.thread(parent.id)?.turns.first?.steps.first { $0.delegated != nil })
            return try store.latest(XCTUnwrap(step.delegated)).state
        }

        // An answered approval no longer asks for the person, though nothing tells the parent's step so.
        let approval = BrowserAskApproval(id: UUID(), summary: "Run it", site: "", toolName: "Bash")
        backend.emit(.approval(approval), threadID: childID)
        while try state() != .needsInput { await Task.yield() }
        backend.emit(.approvalResolved(approval.id), threadID: childID)
        while try state() != .running { await Task.yield() }

        // The call that started a chat leads to it, also once the chats are read again.
        var step = BrowserAskStep(id: "launch", toolName: "mcp__ohm__thread_launch")
        step.add(AgentStepWork(output: #"{"threadId":"\#(childID.uuidString)","title":"Look","status":"running"}"#))
        let saved = try JSONDecoder().decode(BrowserAskStep.self, from: JSONEncoder().encode(step))
        XCTAssertEqual(saved.chatID.flatMap(store.namedChat)?.id, childID)
    }

    func testDepthCapAndRecursiveCancel() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let spaceID = UUID()
        let root = store.startThread(in: spaceID)
        store.send("Start", in: root.id)
        await backend.waitForRun(threadID: root.id)
        let rootTurnID = try XCTUnwrap(store.thread(root.id)?.turns.first?.id)

        let childRes = try await store.delegateTask(
            AgentDelegateTaskRequest(task: "Depth 1", mode: .async, callerTrustDial: .ask),
            from: root.id, turn: rootTurnID)
        let childID = try XCTUnwrap(UUID(uuidString: childRes.childThreadId))
        let childTaskID = try XCTUnwrap(UUID(uuidString: childRes.taskId))
        await backend.waitForRun(threadID: childID)
        let childTurnID = try XCTUnwrap(store.thread(childID)?.turns.first?.id)

        let grandRes = try await store.delegateTask(
            AgentDelegateTaskRequest(task: "Depth 2", mode: .async, callerTrustDial: .ask),
            from: childID, turn: childTurnID)
        let grandID = try XCTUnwrap(UUID(uuidString: grandRes.childThreadId))
        await backend.waitForRun(threadID: grandID)
        let grandTurnID = try XCTUnwrap(store.thread(grandID)?.turns.first?.id)

        // Depth 3 must be refused.
        do {
            _ = try await store.delegateTask(
                AgentDelegateTaskRequest(task: "Depth 3", mode: .async, callerTrustDial: .ask),
                from: grandID, turn: grandTurnID)
            XCTFail("Expected depthExceeded error")
        } catch let error as AgentDelegationError {
            XCTAssertEqual(error, .depthExceeded(maxDepth: AgentDelegationLimits.maxDepth))
        }

        // Cancelling child cancels both child and grandchild.
        let cancelled = try store.cancelDelegatedTask(taskID: childTaskID)
        XCTAssertEqual(cancelled.status, "cancelled")
        XCTAssertEqual(cancelled.cancelledCount, 2)
        XCTAssertEqual(store.thread(childID)?.turns.last?.state, .stopped)
        XCTAssertEqual(store.thread(grandID)?.turns.last?.state, .stopped)
    }

    func testThreadForkEnforcesMaxDepth() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let root = store.startThread(in: UUID())
        let rootTurnID = UUID()
        let rootHost = store.orchestrationHost(for: root.id, turnID: rootTurnID) as! AgentThreadLifecycleHost

        let fork1Raw = try await rootHost.forkThread(sourceThreadID: root.id, title: "F1")
        let fork1ID = try XCTUnwrap(UUID(uuidString: fork1Raw))
        XCTAssertEqual(store.thread(fork1ID)?.delegatedDepth, 1)

        let fork1Host = store.orchestrationHost(for: fork1ID, turnID: UUID()) as! AgentThreadLifecycleHost
        let fork2Raw = try await fork1Host.forkThread(sourceThreadID: fork1ID, title: "F2")
        let fork2ID = try XCTUnwrap(UUID(uuidString: fork2Raw))
        XCTAssertEqual(store.thread(fork2ID)?.delegatedDepth, AgentDelegationLimits.maxDepth)

        let fork2Host = store.orchestrationHost(for: fork2ID, turnID: UUID()) as! AgentThreadLifecycleHost
        do {
            _ = try await fork2Host.forkThread(sourceThreadID: fork2ID, title: "F3")
            XCTFail("Expected depthExceeded error")
        } catch let error as AgentDelegationError {
            XCTAssertEqual(error, .depthExceeded(maxDepth: AgentDelegationLimits.maxDepth))
        }
    }

    func testThreadToolsRespectLockedSpaces() throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        let unlockedSpace = UUID()
        let lockedSpace = UUID()
        store.isSpaceLocked = { $0 == lockedSpace }

        let openChat = store.startThread(in: unlockedSpace)
        store.renameThread(openChat.id, to: "Visible Chat")
        let secretChat = store.startThread(in: lockedSpace)
        store.renameThread(secretChat.id, to: "Locked Chat")

        let list = try store.orchestratorThreadList(AgentThreadListRequest())
        XCTAssertEqual(list.threads.map(\.id), [openChat.id.uuidString])

        XCTAssertThrowsError(try store.orchestratorThreadRead(threadID: secretChat.id, maxTurns: nil))
        XCTAssertThrowsError(
            try store.orchestratorThreadSend(
                AgentThreadSendRequest(threadId: secretChat.id, message: "Hi", mode: .auto)))
    }

    func testOrbitAskMarkdownPathSupportsAbsoluteFileAndTilde() {
        XCTAssertEqual(OrbitAskMarkdown.path(of: "/tmp/shot.png"), "/tmp/shot.png")
        XCTAssertEqual(OrbitAskMarkdown.path(of: "file:///tmp/my%20shot.png"), "/tmp/my shot.png")
        XCTAssertEqual(
            OrbitAskMarkdown.path(of: "~/Desktop/shot.png"),
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Desktop/shot.png").path)
        XCTAssertNil(OrbitAskMarkdown.path(of: "https://example.com/a.png"))
    }
}

@MainActor
private final class StubOrchestrationBackend: BrowserAskBackend {
    private let list: [BrowserAskProvider]
    private var continuations: [UUID: AsyncStream<BrowserAskEvent>.Continuation] = [:]
    private var lastRequests: [UUID: BrowserAskTurnRequest] = [:]
    private var runWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    init(providers: [BrowserAskProvider]) { self.list = providers }

    func providers() async -> [BrowserAskProvider] { list }

    func run(_ request: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        lastRequests[request.threadID] = request
        return AsyncStream { cont in
            continuations[request.threadID] = cont
            let waiters = runWaiters.removeValue(forKey: request.threadID) ?? []
            for waiter in waiters { waiter.resume() }
        }
    }

    func waitForRun(threadID: UUID) async {
        if lastRequests[threadID] != nil { return }
        await withCheckedContinuation { cont in
            runWaiters[threadID, default: []].append(cont)
        }
    }

    func lastRequest(for threadID: UUID) -> BrowserAskTurnRequest? { lastRequests[threadID] }
    func emit(_ event: BrowserAskEvent, threadID: UUID) { continuations[threadID]?.yield(event) }
    func finish(threadID: UUID) { continuations.removeValue(forKey: threadID)?.finish() }

    func stop(threadID: UUID, turnID: UUID, remoteSessionID: UUID?, hostDeviceID: UUID?) async {
        finish(threadID: threadID)
    }
    func answer(approvalID: UUID, allowed: Bool, always: Bool, hostDeviceID: UUID?) async -> Bool { false }
    func shutdown() async {}
}
