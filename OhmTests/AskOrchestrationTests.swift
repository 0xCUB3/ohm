import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import XCTest

@testable import Ohm

@MainActor
final class AskOrchestrationTests: XCTestCase {
    private let effortKey = "ohm.ask.modelEfforts"
    private let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-orch-\(UUID().uuidString)")
    private lazy var archive = OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
    private var keptModelEfforts: Any?

    override func setUp() async throws {
        keptModelEfforts = UserDefaults.standard.object(forKey: effortKey)
        UserDefaults.standard.removeObject(forKey: effortKey)
    }

    override func tearDown() async throws {
        if let keptModelEfforts {
            UserDefaults.standard.set(keptModelEfforts, forKey: effortKey)
        } else {
            UserDefaults.standard.removeObject(forKey: effortKey)
        }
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

    private func makeOffloadFixture(
        local: StubOrchestrationBackend, remote: StubOrchestrationBackend
    ) -> (store: AskSessionStore, peerID: UUID, spaceID: UUID) {
        let pairedArchive = OhmLocalArchive<[LinkedDevice]>(url: dir.appending(path: "paired.json"))
        let bridge = OhmDeviceLinkBridge(archive: pairedArchive)
        let peer = DeviceIdentity(name: "Peer Mac", kind: .macDesktop)
        bridge.remember(
            LinkedDevice(
                id: peer.deviceID, name: peer.name, kind: peer.kind,
                publicKeyFingerprint: peer.fingerprint, publicKeyData: peer.publicKeyData,
                grantedScope: .approve))
        let deviceLink = DeviceLinkSessionStore(bridge: bridge, hosting: nil)
        let store = AskSessionStore(local: local, remote: remote, deviceLink: deviceLink, archive: archive)
        let spaceID = UUID()
        store.isPrivateSpace = { _ in false }
        store.isSpaceLocked = { _ in false }
        store.localHostLoadProvider = {
            DeviceHostLoad(loadRatio: 0.95, memoryPressure: .normal, activeTurns: 6, maxConcurrentTurns: 4)
        }
        let peerSnapshot = RemoteProviderSettingsSnapshot(
            defaultProviderID: "claude",
            providers: [
                RemoteProviderStatus(
                    id: "claude", title: "Claude Code", symbol: "sparkles",
                    isInstalled: true, isEnabled: true, authStatus: "authenticated")
            ]
        ).with(
            hostLoad: DeviceHostLoad(loadRatio: 0.1, memoryPressure: .normal, activeTurns: 0, maxConcurrentTurns: 4))
        store.macModels[peer.deviceID] = .init(snapshot: peerSnapshot, spaceIDs: [spaceID])
        return (store, peer.deviceID, spaceID)
    }

    func testOffloadPreservesTrustCeilingAndDelegationDepthAndNeverReOffloads() async throws {
        let local = makeBackend()
        let remote = StubOrchestrationBackend(providers: [])
        let (store, peerID, spaceID) = makeOffloadFixture(local: local, remote: remote)
        await store.refreshProviders()
        store.trust.dial = .handsFree

        // Outgoing offload carries dial(of:) and delegatedDepth plus isOffloaded.
        let thread = store.startThread(in: spaceID)
        store.update(thread.id, content: false) {
            $0.delegatedTrustCeiling = .look
            $0.delegatedDepth = 1
        }
        let limit = AskCompactionLimit(tokens: 400_000)
        store.askedCompactLimits[thread.id] = limit
        store.send("Offload me", in: thread.id)
        await remote.waitForRun(threadID: thread.id)
        let offloadedReq = try XCTUnwrap(remote.lastRequest(for: thread.id))
        XCTAssertEqual(offloadedReq.hostDeviceID, peerID)
        XCTAssertTrue(offloadedReq.isOffloaded)
        XCTAssertEqual(offloadedReq.trustDial, .look)
        XCTAssertEqual(offloadedReq.delegatedDepth, 1)
        XCTAssertEqual(offloadedReq.compactLimit, limit)

        // Receiving host clamps trustDial, propagates delegatedDepth, never substitutes startingFolder, and never re-offloads.
        let hostLocal = makeBackend()
        let hostRemote = StubOrchestrationBackend(providers: [])
        let (hostStore, _, hostSpaceID) = makeOffloadFixture(local: hostLocal, remote: hostRemote)
        await hostStore.refreshProviders()
        hostStore.trust.dial = .handsFree
        let defaultFolder = dir.appending(path: "default-folder").path
        try FileManager.default.createDirectory(atPath: defaultFolder, withIntermediateDirectories: true)
        hostStore.lastFolders[hostSpaceID] = defaultFolder

        let hosted = try XCTUnwrap(
            hostStore.hostTurn(
                sessionID: UUID(), prompt: "Incoming read-only", steer: false, workspacePath: nil,
                clearWorkspace: false, page: nil, spaceID: hostSpaceID,
                trustDial: .look, delegatedDepth: 1, isOffloaded: true, compactLimit: limit))
        await hostLocal.waitForRun(threadID: hosted.id)
        XCTAssertNil(hostRemote.lastRequest(for: hosted.id))
        XCTAssertEqual(hostStore.dial(of: hosted.id), .look)
        XCTAssertEqual(hostStore.thread(hosted.id)?.delegatedDepth, 1)
        XCTAssertNil(hostStore.thread(hosted.id)?.workspacePath)
        XCTAssertEqual(hostLocal.lastRequest(for: hosted.id)?.compactLimit, limit)
        // The subagents it starts on this host share it.
        var child = BrowserAskThread(id: UUID(), title: "Child")
        child.parentThreadID = hosted.id
        hostStore.threads.insert(child, at: 0)
        XCTAssertEqual(hostStore.compactLimit(of: child.id), limit)

        // Follow-up turn on the same hosted thread cannot escalate trust or reset depth.
        _ = hostStore.hostTurn(
            sessionID: hosted.id, prompt: "Attempt escalate", steer: false, workspacePath: nil,
            clearWorkspace: false, page: nil, spaceID: hostSpaceID,
            trustDial: .handsFree, delegatedDepth: 0, isOffloaded: true)
        XCTAssertEqual(hostStore.dial(of: hosted.id), .look)
        XCTAssertEqual(hostStore.thread(hosted.id)?.delegatedDepth, 1)

        // Offloaded turn missing trustDial fails closed to .look.
        let missingDial = try XCTUnwrap(
            hostStore.hostTurn(
                sessionID: UUID(), prompt: "Missing dial", steer: false, workspacePath: nil,
                clearWorkspace: false, page: nil, spaceID: hostSpaceID,
                trustDial: nil, delegatedDepth: 0, isOffloaded: true))
        XCTAssertEqual(hostStore.dial(of: missingDial.id), .look)

        // Out-of-range delegatedDepth is rejected.
        XCTAssertNil(
            hostStore.hostTurn(
                sessionID: UUID(), prompt: "Too deep", steer: false, workspacePath: nil,
                clearWorkspace: false, page: nil, spaceID: hostSpaceID,
                trustDial: .look, delegatedDepth: AgentDelegationLimits.maxDepth + 1, isOffloaded: true))
        XCTAssertNil(
            hostStore.hostTurn(
                sessionID: UUID(), prompt: "Negative", steer: false, workspacePath: nil,
                clearWorkspace: false, page: nil, spaceID: hostSpaceID,
                trustDial: .look, delegatedDepth: -1, isOffloaded: true))
    }

    func testOffloadNeverReplaysAmbiguousFailureAndIgnoresPeerWorkspaceSync() async throws {
        let local = makeBackend()
        let remote = StubOrchestrationBackend(providers: [])
        let (store, _, spaceID) = makeOffloadFixture(local: local, remote: remote)
        await store.refreshProviders()

        // Ambiguous .failed before .remoteSession must NOT replay locally.
        let ambiguous = store.startThread(in: spaceID)
        store.send("Mutating task", in: ambiguous.id)
        await remote.waitForRun(threadID: ambiguous.id)
        let ambiguousTurnID = try XCTUnwrap(store.thread(ambiguous.id)?.turns.first?.id)
        remote.emit(.workspacePathSynced("/peer/should-ignore"), threadID: ambiguous.id)
        remote.emit(.failed("connection dropped"), threadID: ambiguous.id)
        remote.finish(threadID: ambiguous.id)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(local.lastRequest(for: ambiguous.id))
        XCTAssertNil(store.thread(ambiguous.id)?.workspacePath)
        XCTAssertEqual(
            store.thread(ambiguous.id)?.turns.first { $0.id == ambiguousTurnID }?.state,
            .failed("connection dropped"))

        // Strictly pre-dispatch .offloadUnavailable falls back locally cleanly.
        let fallback = store.startThread(in: spaceID)
        store.send("Unreachable peer", in: fallback.id)
        await remote.waitForRun(threadID: fallback.id)
        remote.emit(.offloadUnavailable("peer unreachable"), threadID: fallback.id)
        remote.finish(threadID: fallback.id)
        await local.waitForRun(threadID: fallback.id)
        XCTAssertEqual(local.lastRequest(for: fallback.id)?.hostDeviceID, nil)

        // Error classification permits fallback only strictly before dispatch could start on the peer.
        XCTAssertTrue(OhmRemoteAskBackend.isSafeToFallbackLocally(DeviceLinkError.timeout, enteredSend: false))
        XCTAssertTrue(
            OhmRemoteAskBackend.isSafeToFallbackLocally(
                DeviceLinkError.frameTooLarge(size: 10, max: 5), enteredSend: true))
        XCTAssertTrue(
            OhmRemoteAskBackend.isSafeToFallbackLocally(
                DeviceLinkError.unauthorizedScope(required: .approve, granted: .tabsOnly), enteredSend: true))
        XCTAssertFalse(OhmRemoteAskBackend.isSafeToFallbackLocally(DeviceLinkError.timeout, enteredSend: true))
        XCTAssertFalse(
            OhmRemoteAskBackend.isSafeToFallbackLocally(DeviceLinkError.transportClosed, enteredSend: true))
        XCTAssertFalse(
            OhmRemoteAskBackend.isSafeToFallbackLocally(DeviceLinkError.handshakeFailed("post"), enteredSend: true))
    }

    func testOffloadFailsClosedOnUnresolvedSpaceOwnership() async throws {
        let local = makeBackend()
        let remote = StubOrchestrationBackend(providers: [])
        let (store, _, spaceID) = makeOffloadFixture(local: local, remote: remote)
        await store.refreshProviders()
        store.spaceIDForTab = { _ in nil }

        // Attached tab with unresolved spaceID must not offload.
        let unresolvedTabThread = store.startThread(in: spaceID)
        let unresolvedPage = BrowserAskPageContext(
            link: nil, title: "Unknown tab", tabID: UUID(), spaceID: nil)
        store.send("Check tab", in: unresolvedTabThread.id, page: unresolvedPage)
        await local.waitForRun(threadID: unresolvedTabThread.id)
        XCTAssertNil(remote.lastRequest(for: unresolvedTabThread.id))

        // Unresolved boundTabID must not offload.
        let boundThread = store.startThread(in: spaceID)
        store.bindThread(boundThread.id, toTab: UUID())
        store.send("Check bound tab", in: boundThread.id)
        await local.waitForRun(threadID: boundThread.id)
        XCTAssertNil(remote.lastRequest(for: boundThread.id))

        // Page selection with no Space, tab, or source attribution must not offload.
        let selectionThread = store.startThread(in: spaceID)
        let selectionPage = BrowserAskPageContext(selection: "Secret snippet", link: nil, title: "Clip")
        store.send("Explain clip", in: selectionThread.id, page: selectionPage)
        await local.waitForRun(threadID: selectionThread.id)
        XCTAssertNil(remote.lastRequest(for: selectionThread.id))

        // Plain thread with nil Space ownership must fail closed and stay local.
        let nilSpaceThread = store.startThread(in: nil)
        store.send("No space", in: nilSpaceThread.id)
        await local.waitForRun(threadID: nilSpaceThread.id)
        XCTAssertNil(remote.lastRequest(for: nilSpaceThread.id))

        // Control: a plain thread in the verified unlocked non-private Space does offload.
        let verifiedThread = store.startThread(in: spaceID)
        store.send("Safe offload", in: verifiedThread.id)
        await remote.waitForRun(threadID: verifiedThread.id)
        XCTAssertNotNil(remote.lastRequest(for: verifiedThread.id))
    }

    func testApprovalRouterPromptsInAutoForEscalatedFolderRequests() async {
        let threadID = UUID()
        let turnID = UUID()
        var currentDial: TrustDialMode = .ask
        let router = OhmAskApprovalRouter(
            trust: { _ in OhmAskTrust(dial: currentDial) },
            isRunning: { _, _ in true })
        var folderRequest = AgentApprovalRequest(
            toolName: "bash", domain: "", actionSummary: "Run shell command",
            reversibility: .irreversible)
        folderRequest.folder = "/tmp/project"

        // Full Access approves without emitting a prompt; Read only denies without emitting a prompt.
        var fullEvents: [BrowserAskEvent] = []
        currentDial = .handsFree
        let fullAllowed = await withCheckedContinuation { done in
            let stream = AsyncStream<BrowserAskEvent> { cont in
                Task { @MainActor in
                    let result = await router.ask(folderRequest, threadID: threadID, turnID: turnID, events: cont)
                    cont.finish()
                    done.resume(returning: result)
                }
            }
            Task { @MainActor in for await event in stream { fullEvents.append(event) } }
        }
        XCTAssertTrue(fullAllowed)
        XCTAssertTrue(fullEvents.isEmpty)

        var readOnlyEvents: [BrowserAskEvent] = []
        currentDial = .look
        let readOnlyAllowed = await withCheckedContinuation { done in
            let stream = AsyncStream<BrowserAskEvent> { cont in
                Task { @MainActor in
                    let result = await router.ask(folderRequest, threadID: threadID, turnID: turnID, events: cont)
                    cont.finish()
                    done.resume(returning: result)
                }
            }
            Task { @MainActor in for await event in stream { readOnlyEvents.append(event) } }
        }
        XCTAssertFalse(readOnlyAllowed)
        XCTAssertTrue(readOnlyEvents.isEmpty)

        // Auto falls through to emit a real .approval event and waits for the user's answer.
        currentDial = .ask
        var sawApproval = false
        let autoAllowed = await withCheckedContinuation { done in
            let stream = AsyncStream<BrowserAskEvent> { cont in
                Task { @MainActor in
                    let result = await router.ask(folderRequest, threadID: threadID, turnID: turnID, events: cont)
                    cont.finish()
                    done.resume(returning: result)
                }
            }
            Task { @MainActor in
                for await event in stream {
                    if case .approval(let prompt) = event {
                        sawApproval = true
                        _ = router.answer(prompt.id, allowed: false, always: false)
                    }
                }
            }
        }
        XCTAssertTrue(sawApproval)
        XCTAssertFalse(autoAllowed)
    }

    func testSubagentsHiddenFromSidebarEvenWhenSearchingWhileLaunchedChatsStayVisible() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let spaceID = UUID()

        let parent = store.startThread(in: spaceID)
        store.renameThread(parent.id, to: "Parent Task")
        store.send("Start parent", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        let parentTurnID = try XCTUnwrap(store.thread(parent.id)?.turns.first?.id)

        // Delegated subagent must be hidden in both empty and non-empty sidebar queries.
        let delegated = try await store.delegateTask(
            AgentDelegateTaskRequest(
                task: "Audit unique-needle-subagent", title: "Subagent unique-needle",
                mode: .async, callerTrustDial: .look),
            from: parent.id, turn: parentTurnID)
        let childID = try XCTUnwrap(UUID(uuidString: delegated.childThreadId))
        await backend.waitForRun(threadID: childID)

        // Standalone chat launched via thread_launch (parentThreadID == nil) must stay visible.
        let launched = try await store.orchestratorThreadLaunch(
            AgentThreadLaunchRequest(message: "Standalone unique-needle", title: "Standalone unique-needle"),
            from: parent.id)
        let launchedID = try XCTUnwrap(UUID(uuidString: launched.threadId))
        await backend.waitForRun(threadID: launchedID)
        XCTAssertNil(store.thread(launchedID)?.parentThreadID)

        let all = store.triageBuckets(in: spaceID, workingShelfEnabled: true)
        let allIDs = Set(all.ids.flatMap(\.self))
        XCTAssertTrue(allIDs.contains(parent.id))
        XCTAssertTrue(allIDs.contains(launchedID))
        XCTAssertFalse(allIDs.contains(childID))

        let searched = store.triageBuckets(in: spaceID, workingShelfEnabled: true, query: "unique-needle")
        let searchedIDs = Set(searched.ids.flatMap(\.self))
        XCTAssertTrue(searchedIDs.contains(launchedID))
        XCTAssertFalse(searchedIDs.contains(childID))

        // Child remains inspectable directly via visibleThread / chats(in:) excludes it.
        XCTAssertNotNil(store.visibleThread(childID))
        XCTAssertFalse(store.chats(in: spaceID).contains { $0.id == childID })
        XCTAssertTrue(store.chats(in: spaceID).contains { $0.id == launchedID })
    }

    func testWaitingStateShelfPlacementSettleBlockerAndCleanup() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let spaceID = UUID()

        let parent = store.startThread(in: spaceID)
        store.send("Start parent", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        let parentTurnID = try XCTUnwrap(store.thread(parent.id)?.turns.first?.id)

        let delegated = try await store.delegateTask(
            AgentDelegateTaskRequest(task: "Long research", title: "Researcher", mode: .async, callerTrustDial: .look),
            from: parent.id, turn: parentTurnID)
        let childID = try XCTUnwrap(UUID(uuidString: delegated.childThreadId))
        await backend.waitForRun(threadID: childID)

        // While parent itself is streaming, state is .working (not .waiting).
        XCTAssertEqual(store.effectiveLifecycleState(of: try XCTUnwrap(store.thread(parent.id))), .working)
        XCTAssertNil(store.waitingSince(for: parent.id))

        // Once parent finishes its own turn while subagent is still running, parent enters .waiting.
        backend.emit(.completed("Waiting on researcher."), threadID: parent.id)
        backend.finish(threadID: parent.id)
        while store.thread(parent.id)?.isRunning == true { await Task.yield() }

        let waitingParent = try XCTUnwrap(store.thread(parent.id))
        XCTAssertTrue(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertNotNil(store.waitingSince(for: parent.id))
        XCTAssertEqual(store.effectiveLifecycleState(of: waitingParent), .waiting)
        XCTAssertEqual(store.delegatedWorkState(for: parent.id), .waitingForBackground)
        XCTAssertFalse(store.canSettle(waitingParent))
        XCTAssertFalse(store.settleThread(parent.id))

        let waitingBuckets = store.triageBuckets(in: spaceID, workingShelfEnabled: true)
        XCTAssertTrue(waitingBuckets.working.contains { $0.id == parent.id })
        XCTAssertFalse(waitingBuckets.settled.contains { $0.id == parent.id })

        // Shell summary mirrors waiting state and subagent count.
        let summary = try XCTUnwrap(store.shellSummary(for: parent.id))
        XCTAssertEqual(summary.lifecycleState, .waiting)
        XCTAssertTrue(summary.hasPendingBackgroundWork)
        XCTAssertNotNil(summary.waitingSince)
        XCTAssertEqual(summary.activeSubagentCount, 1)
        XCTAssertFalse(summary.canSettle)

        // Cancelling all pending work immediately clears Waiting state and allows settling.
        store.cancelAllPendingWork(in: parent.id)
        let clearedParent = try XCTUnwrap(store.thread(parent.id))
        XCTAssertFalse(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertNil(store.waitingSince(for: parent.id))
        XCTAssertEqual(store.delegatedWorkState(for: parent.id), .idle)
        XCTAssertTrue(store.canSettle(clearedParent))
        XCTAssertTrue(store.settleThread(parent.id))
        XCTAssertTrue(
            store.triageBuckets(in: spaceID, workingShelfEnabled: true).settled.contains { $0.id == parent.id })
    }

    func testWaitingStateSurvivesWithoutOrchestrationRecordAndClearsOnBackgroundTaskCancel() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let spaceID = UUID()

        let parent = store.startThread(in: spaceID)
        store.send("Parent turn", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        backend.emit(.completed("Idle."), threadID: parent.id)
        backend.finish(threadID: parent.id)
        while store.thread(parent.id)?.isRunning == true { await Task.yield() }

        // Background task with earlier start time puts parent into Waiting state with exact timestamp.
        let started = Date().addingTimeInterval(-180)
        store.registerBackgroundTask(
            AskPendingBackgroundTask(id: "job-wait", source: .backgroundTask, title: "Build", startedAt: started),
            in: parent.id)
        XCTAssertTrue(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertEqual(store.waitingSince(for: parent.id), started)
        XCTAssertEqual(store.effectiveLifecycleState(of: try XCTUnwrap(store.thread(parent.id))), .waiting)
        store.unregisterBackgroundTask(id: "job-wait", in: parent.id)
        XCTAssertFalse(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertNil(store.waitingSince(for: parent.id))

        // Live child thread with parentThreadID set but NO orchestration.tasks entry still triggers Waiting.
        var orphanChild = BrowserAskThread(
            id: UUID(), title: "Restored Child", spaceID: spaceID, awaitsTitle: false)
        orphanChild.parentThreadID = parent.id
        orphanChild.turns = [
            BrowserAskTurn(id: UUID(), prompt: "Work", state: .running, startedAt: started)
        ]
        store.threads.insert(orphanChild, at: 0)
        XCTAssertTrue(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertEqual(store.effectiveLifecycleState(of: try XCTUnwrap(store.thread(parent.id))), .waiting)

        // Child pending approval surfaces on parent summary and lifecycle state.
        let approval = BrowserAskApproval(id: UUID(), summary: "Run migration", site: "", toolName: "bash")
        store.setTurn(orphanChild.turns[0].id, in: orphanChild.id) { $0.pendingApprovals = [approval] }
        let parentAfterApproval = try XCTUnwrap(store.thread(parent.id))
        XCTAssertTrue(store.hasChildPendingApproval(for: parent.id))
        XCTAssertEqual(store.effectiveLifecycleState(of: parentAfterApproval), .needsInput)
        XCTAssertFalse(store.canSettle(parentAfterApproval))
        XCTAssertEqual(store.shellSummary(for: parent.id)?.hasChildPendingApproval, true)
        XCTAssertEqual(store.shellSummary(for: parent.id)?.lifecycleState, .needsInput)
        // Hidden child itself does not appear directly in shell status list.
        XCTAssertFalse(store.shellStatusSummaries(in: spaceID).contains { $0.id == orphanChild.id })
        XCTAssertTrue(store.shellStatusSummaries(in: spaceID).contains { $0.id == parent.id })

        // Finishing the child clears both child approval and Waiting state.
        store.setTurn(orphanChild.turns[0].id, in: orphanChild.id) {
            $0.pendingApprovals = []
            $0.state = .done
            $0.finishedAt = Date()
        }
        XCTAssertFalse(store.hasChildPendingApproval(for: parent.id))
        XCTAssertFalse(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertNil(store.waitingSince(for: parent.id))
        XCTAssertTrue(store.canSettle(try XCTUnwrap(store.thread(parent.id))))
    }

    func testCoreToolsIncludeOrchestratorCapabilitiesAndTaskCancel() {
        XCTAssertTrue(AgentToolCatalog.coreToolNames.contains("orchestrator_capabilities"))
        XCTAssertTrue(AgentToolCatalog.coreToolNames.contains("task_cancel"))
        XCTAssertTrue(AgentToolCatalog.coreToolNames.contains("delegate_task"))
        XCTAssertTrue(AgentToolCatalog.coreToolNames.contains("task_status"))
    }

    func testFullSubagentReplyPreservedInStatusAndWakeWhileDividerSummaryIsPlainText() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let parent = store.startThread(in: UUID())
        store.send("Start", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        let parentTurnID = try XCTUnwrap(store.thread(parent.id)?.turns.first?.id)

        // Delegate two siblings so sibling-running footer is exercised when Astra finishes first.
        let astraRes = try await store.delegateTask(
            AgentDelegateTaskRequest(task: "Investigate YouTube", title: "Astra", mode: .async, callerTrustDial: .look),
            from: parent.id, turn: parentTurnID)
        let astraChildID = try XCTUnwrap(UUID(uuidString: astraRes.childThreadId))
        let astraTaskID = try XCTUnwrap(UUID(uuidString: astraRes.taskId))
        await backend.waitForRun(threadID: astraChildID)

        let opusRes = try await store.delegateTask(
            AgentDelegateTaskRequest(task: "Root cause analysis", title: "Opus", mode: .async, callerTrustDial: .look),
            from: parent.id, turn: parentTurnID)
        let opusChildID = try XCTUnwrap(UUID(uuidString: opusRes.childThreadId))
        await backend.waitForRun(threadID: opusChildID)

        // Parent finishes its turn so wake delivers immediately (after coalesce delay).
        backend.emit(.completed("Waiting."), threadID: parent.id)
        backend.finish(threadID: parent.id)
        while store.thread(parent.id)?.isRunning == true { await Task.yield() }

        let details =
            "YouTube mobile `base.js` updated **signature** logic. " + String(repeating: "detail ", count: 320)
        let fullReply = "## Finding\n\n\(details)"
        XCTAssertGreaterThan(fullReply.count, 2_000)

        backend.emit(.completed(fullReply), threadID: astraChildID)
        backend.finish(threadID: astraChildID)
        while store.thread(astraChildID)?.isRunning == true { await Task.yield() }

        // task_status returns the full reply (> 400 chars, not clipped).
        let status = try store.delegatedTaskStatus(taskID: astraTaskID)
        XCTAssertEqual(status.status, "done")
        let statusSummary = try XCTUnwrap(status.summary)
        XCTAssertGreaterThan(statusSummary.count, 2_000)
        XCTAssertTrue(statusSummary.contains("signature"))

        // Flush coalesced wake and verify full prompt, sibling note, and status-only divider summary.
        store.flushPendingWakes(in: parent.id)
        let wokenTurn = try XCTUnwrap(store.thread(parent.id)?.turns.last)
        let wake = try XCTUnwrap(wokenTurn.wakeNotification)
        XCTAssertEqual(wake.summary, "Astra finished")

        // The agent still reads the whole reply, as it was written.
        XCTAssertTrue(wokenTurn.prompt.contains("YouTube mobile `base.js` updated **signature** logic."))
        XCTAssertGreaterThan(wokenTurn.prompt.count, 2_000)
        XCTAssertTrue(wokenTurn.prompt.contains("Still running: 1 sibling subagent"))
        XCTAssertTrue(wokenTurn.prompt.contains("\"Opus\""))
        XCTAssertFalse(wokenTurn.prompt.contains("—"))

        // Clean plain summary skips generic heading-only legacy wake rows.
        XCTAssertEqual(
            AskSessionStore.cleanPlainSummary(from: "## Finding", fallback: "Delegated task finished"),
            "Delegated task finished")
        XCTAssertEqual(
            AskSessionStore.cleanPlainSummary(
                from: "## Finding\n\nActual details with [link](https://example.com) and `foo_bar`",
                fallback: "Fallback"),
            "Actual details with link and foo_bar")

        // Cancel remaining sibling cleanly.
        store.cancelAllPendingWork(in: parent.id)
    }

    func testApplyDelegatedSummaryRemovesDuplicateBareDelegateStep() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let parent = store.startThread(in: UUID())
        store.send("Start", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        let parentTurnID = try XCTUnwrap(store.thread(parent.id)?.turns.first?.id)

        // Simulate the bare MCP `delegate_task` step emitted before the delegated summary arrives.
        store.setTurn(parentTurnID, in: parent.id) { turn in
            turn.reasoning = "Let me delegate this."
            turn.steps.append(
                BrowserAskStep(
                    id: "mcp-bare-1",
                    toolName: "mcp__ohm__delegate_task",
                    detail: "",
                    kind: .agent,
                    reasoningOffset: turn.reasoning.count,
                    startedAt: Date(timeIntervalSince1970: 1_000)))
        }

        let taskID = UUID()
        let childID = UUID()
        store.applyDelegatedSummary(
            BrowserAskStep.DelegatedSummary(
                taskID: taskID, childThreadID: childID, providerID: "claude",
                title: "Research", summary: "Working…", status: "running", macName: nil),
            to: parentTurnID, in: parent.id)

        let steps = try XCTUnwrap(store.thread(parent.id)?.turns.first?.steps)
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps[0].delegated?.taskID, taskID)
        XCTAssertEqual(steps[0].id, "delegated-\(taskID.uuidString.lowercased())")
        XCTAssertEqual(steps[0].reasoningOffset, "Let me delegate this.".count)
    }

    /// A chat asked from a linked device stays so as it wakes and in what it starts, so none of them asks for a
    /// password where nobody is. Someone who says yes to a sign-in at this Mac is here.
    func testWhatAChatStartsIsFollowedFromWhereTheChatIs() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let parent = try XCTUnwrap(
            store.hostTurn(
                sessionID: nil, prompt: "Hi", steer: false, workspacePath: nil, clearWorkspace: false, page: nil,
                providerID: "claude"))
        store.send(
            "Wake", in: parent.id,
            wakeNotification: .init(source: .scheduledTask, outcome: "fired", summary: "Wake", taskIDs: []))
        XCTAssertFalse(store.isPersonHere(for: parent.id))
        let turnID = try XCTUnwrap(store.thread(parent.id)?.turns.last?.id)
        let result = try await store.delegateTask(
            AgentDelegateTaskRequest(
                task: "Sign in", target: nil, title: "Child", role: nil, isolation: .shared, mode: .async,
                callerTrustDial: .ask), from: parent.id, turn: turnID)
        let child = try XCTUnwrap(UUID(uuidString: result.childThreadId))
        XCTAssertFalse(store.isPersonHere(for: child))

        for isFromLinkedDevice in [true, false] {
            let approval = BrowserAskApproval(
                id: UUID(), summary: "Sign in", site: "example.com", toolName: "browser_sign_in")
            let last = try XCTUnwrap(store.thread(child)?.turns.last?.id)
            store.setTurn(last, in: child) { $0.pendingApprovals = [approval] }
            store.answer(approval.id, allowed: true, isFromLinkedDevice: isFromLinkedDevice)
            XCTAssertEqual(store.isPersonHere(for: child), !isFromLinkedDevice)
        }
        XCTAssertFalse(store.isPersonHere(for: parent.id))
    }

    /// What the agent says keeps its place between the work before and after it, a delegated task included.
    func testWhatTheAgentSaysStaysInOrderUntilTheTurnEnds() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let chat = store.startThread(in: UUID())
        store.send("Start", in: chat.id)
        await backend.waitForRun(threadID: chat.id)
        let turnID = try XCTUnwrap(store.thread(chat.id)?.turns.first?.id)
        func told() throws -> [String] {
            OrbitAskWorkTimelineView.sections(of: try XCTUnwrap(store.thread(chat.id)?.turns.first)).map {
                switch $0 {
                case .message(_, let text): "says \(text)"
                case .work(let entries):
                    entries.map {
                        switch $0 {
                        case .thought(_, let text): "thinks \(text)"
                        case .step(let step): step.id
                        }
                    }.joined(separator: ", ")
                case .chats: "chats"
                case .compaction: "compaction"
                }
            }
        }
        func emit(_ events: [BrowserAskEvent]) { for event in events { backend.emit(event, threadID: chat.id) } }

        emit([
            .reasoningDelta("Plan it."), .stepStarted(id: "a", toolName: "browser_read"),
            .stepStarted(id: "b", toolName: "browser_read"), .textDelta("Handing "),
        ])
        // The first chunk must reach the live reply before any later tool or terminal event.
        try await waitUntil { store.thread(chat.id)?.turns.first?.reply == "Handing " }
        emit([
            .textDelta("it over."),
            .stepStarted(id: "bare", toolName: "mcp__ohm__delegate_task"), .textDelta("Now the rest."),
            .stepStarted(id: "c", toolName: "browser_read"), .reasoningDelta("\n\nAlmost there."),
            .stepStarted(id: "d", toolName: "browser_read"),
        ])
        try await waitUntil { store.thread(chat.id)?.turns.first?.steps.count == 5 }
        store.applyDelegatedSummary(
            .init(
                taskID: UUID(), childThreadID: UUID(), providerID: "claude", title: "Research", summary: "Working…",
                status: "running", macName: nil), to: turnID, in: chat.id)
        XCTAssertEqual(
            try told(),
            [
                "thinks Plan it., a, b", "says Handing it over.", "chats", "says Now the rest.",
                "c, thinks Almost there., d",
            ])

        // A step out of order takes no words with it.
        store.setTurn(turnID, in: chat.id) { $0.steps.append($0.steps.remove(at: 2)) }
        XCTAssertEqual(try told().filter { $0.hasPrefix("says") }, ["says Handing it over.", "says Now the rest."])

        emit([.completed("Done.")])
        try await waitUntil { store.thread(chat.id)?.turns.first?.state.isRunning == false }
        XCTAssertEqual(try told().first, "thinks Plan it., a, b")
    }

    /// While a turn is at work, what is over folds into one group on each side of what the agent said, and only what
    /// it is doing now stays in view. A group keeps its name as work comes in, so one that is open stays open.
    func testFinishedWorkFoldsAroundWhatTheAgentSaysWhileTheTurnRuns() throws {
        var turn = BrowserAskTurn(id: UUID(), prompt: "Start")
        func think(_ text: String) { turn.reasoning += (turn.reasoning.isEmpty ? "" : "\n\n") + text }
        func start(_ id: String, saying message: String? = nil) {
            let start = message.map { _ in turn.reasoning.count }
            turn.reasoning += message ?? ""
            turn.steps.append(
                BrowserAskStep(
                    id: id, toolName: "bash", reasoningOffset: turn.reasoning.count, narrationStart: start))
        }
        func finish() { for index in turn.steps.indices { turn.steps[index].isFinished = true } }
        func groups() -> [(id: String, entries: [String], live: [String])] {
            OrbitAskWorkTimelineView.sections(of: turn).compactMap { section in
                guard case .work(let entries) = section else { return nil }
                func names(_ entries: [OrbitAskWorkTimelineView.Entry]) -> [String] {
                    entries.map { $0.thought ?? $0.id }
                }
                return (
                    section.id, names(entries), names(OrbitAskWorkTimelineView.live(in: entries, hasReply: false))
                )
            }
        }

        start("a")
        finish()
        think("One.")
        let first = try XCTUnwrap(groups().first)
        XCTAssertEqual(first.live, ["One."])
        start("b")
        XCTAssertEqual(groups().first?.live, ["b"])
        finish()
        think("Two.")
        start("c", saying: "Running them together.")
        finish()
        let second = try XCTUnwrap(groups().last)
        think("Three.")
        XCTAssertEqual(groups().last?.live, ["Three."])
        start("d")
        finish()
        think("Four.")
        start("e")
        start("f")

        XCTAssertEqual(groups().first?.entries, ["a", "One.", "b", "Two."])
        XCTAssertEqual(groups().last?.entries, ["c", "Three.", "d", "Four.", "e", "f"])
        XCTAssertEqual(groups().last?.live, ["e", "f"])
        XCTAssertEqual(groups().map(\.id), [first.id, second.id])

        // What it was thinking is over once it says something, and the groups stay as they are once the turn ends.
        XCTAssertTrue(OrbitAskWorkTimelineView.live(in: [.thought(id: "t", text: "Five.")], hasReply: true).isEmpty)
        finish()
        turn.state = .done
        XCTAssertEqual(groups().map(\.id), [first.id, second.id])
    }

    /// While a paired Mac is only polled, its snapshot moves what was said to its step, and none older takes it back.
    func testASnapshotNeverTakesBackStepsThatCameIn() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let chat = store.startThread(in: UUID())
        store.send("Start", in: chat.id)
        await backend.waitForRun(threadID: chat.id)
        func step(_ id: String) -> BrowserAskStep {
            BrowserAskStep(id: id, toolName: "browser_read", reasoningOffset: 8, narrationStart: 0, startedAt: .now)
        }
        backend.emit(.textDelta("Looking."), threadID: chat.id)
        backend.emit(.workSynced(reasoning: "Looking.", steps: [step("a"), step("b")]), threadID: chat.id)
        backend.emit(.reply("", messageID: nil), threadID: chat.id)
        backend.emit(.workSynced(reasoning: "", steps: [step("a")]), threadID: chat.id)
        backend.emit(.reply("Next", messageID: nil), threadID: chat.id)
        try await waitUntil { store.thread(chat.id)?.turns.first?.reply == "Next" }
        let turn = try XCTUnwrap(store.thread(chat.id)?.turns.first)
        XCTAssertEqual(turn.steps.map(\.id), ["a", "b"])
        XCTAssertEqual(turn.reasoning, "Looking.")
    }

    func testCancelBackgroundTaskInvokesWatcherHookAndDisposesMatchingWakes() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let spaceID = UUID()

        let parent = store.startThread(in: spaceID)
        store.send("Parent turn", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        backend.emit(.completed("Waiting on job."), threadID: parent.id)
        backend.finish(threadID: parent.id)
        while store.thread(parent.id)?.isRunning == true { await Task.yield() }

        var cancelledPairs: [(UUID, String)] = []
        var cancelledAllThreads: [UUID] = []
        store.orchestration.onCancelBackgroundTask = { threadID, taskID in
            cancelledPairs.append((threadID, taskID))
        }
        store.orchestration.onCancelAllBackgroundTasks = { threadID in
            cancelledAllThreads.append(threadID)
        }

        store.registerBackgroundTask(
            AskPendingBackgroundTask(id: "job-1", source: .backgroundTask, title: "Build"),
            in: parent.id)
        store.registerBackgroundTask(
            AskPendingBackgroundTask(id: "job-2", source: .backgroundTask, title: "Lint"),
            in: parent.id)
        let wake1 = try XCTUnwrap(
            store.enqueueWake(
                AskWakeNotification(
                    source: .backgroundTask, outcome: "done", summary: "Build done", taskIDs: ["job-1"]),
                prompt: "Build done", in: parent.id, mode: .coalesce))
        let wake2 = try XCTUnwrap(
            store.enqueueWake(
                AskWakeNotification(
                    source: .backgroundTask, outcome: "done", summary: "Lint done", taskIDs: ["job-2"]),
                prompt: "Lint done", in: parent.id, mode: .coalesce))

        // Cancelling one job stops only that watcher and disposes only its wake.
        store.cancelBackgroundTask(id: "job-1", in: parent.id)
        XCTAssertEqual(cancelledPairs.count, 1)
        XCTAssertEqual(cancelledPairs[0].0, parent.id)
        XCTAssertEqual(cancelledPairs[0].1, "job-1")
        XCTAssertEqual(store.wakeDeliveryState(for: wake1), .disposed)
        XCTAssertEqual(store.wakeDeliveryState(for: wake2), .pending)
        XCTAssertTrue(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertEqual(store.awaitedBackgroundTasks(for: parent.id).map(\.id), ["job-2"])

        // Stopping all pending work cancels the remaining job, calls thread-wide cancel, and clears Waiting.
        store.cancelAllPendingWork(in: parent.id)
        XCTAssertEqual(cancelledPairs.map(\.1), ["job-1", "job-2"])
        XCTAssertEqual(cancelledAllThreads, [parent.id])
        XCTAssertEqual(store.wakeDeliveryState(for: wake2), .disposed)
        XCTAssertFalse(store.isWaitingForBackgroundWork(for: parent.id))
    }

    func testStopOnDelegatedChildResolvesParentWaitingAndRemoteGuardHidesStop() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let spaceID = UUID()

        let parent = store.startThread(in: spaceID)
        store.send("Parent", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        let parentTurnID = try XCTUnwrap(store.thread(parent.id)?.turns.first?.id)
        let delegated = try await store.delegateTask(
            AgentDelegateTaskRequest(task: "Long task", title: "Worker", mode: .async, callerTrustDial: .look),
            from: parent.id, turn: parentTurnID)
        let childID = try XCTUnwrap(UUID(uuidString: delegated.childThreadId))
        let taskID = try XCTUnwrap(UUID(uuidString: delegated.taskId))
        await backend.waitForRun(threadID: childID)

        backend.emit(.completed("Waiting."), threadID: parent.id)
        backend.finish(threadID: parent.id)
        while store.thread(parent.id)?.isRunning == true { await Task.yield() }
        XCTAssertTrue(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertTrue(store.canCancelPendingWork(in: try XCTUnwrap(store.thread(parent.id))))

        // Simulating a remote stop hitting the host's child thread directly resolves its task record immediately.
        store.stop(childID)
        XCTAssertEqual(store.orchestration.tasks[taskID]?.wasCancelled, true)
        XCTAssertEqual(store.orchestration.tasks[taskID]?.didNotifyTerminal, true)
        let step = try XCTUnwrap(store.thread(parent.id)?.turns.first?.steps.first { $0.delegated?.taskID == taskID })
        XCTAssertEqual(step.delegated?.status, "cancelled")
        XCTAssertFalse(store.isWaitingForBackgroundWork(for: parent.id))

        // Remote-only waiting parent with no live local child or task must not advertise a broken Stop button.
        var remoteParent = BrowserAskThread(
            id: UUID(), title: "Remote Parent", spaceID: spaceID, awaitsTitle: false)
        remoteParent.hostDeviceID = UUID()
        remoteParent.remoteIsWaitingForBackgroundWork = true
        remoteParent.turns = [
            BrowserAskTurn(id: UUID(), prompt: "Go", reply: "Waiting.", state: .done, finishedAt: Date())
        ]
        store.threads.insert(remoteParent, at: 0)
        XCTAssertTrue(store.isWaitingForBackgroundWork(for: remoteParent.id))
        XCTAssertFalse(store.canCancelPendingWork(in: remoteParent))
    }

    func testPendingWorkProviderDrivesWaitingAndCancellationGenerically() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let parent = store.startThread(in: UUID())
        store.send("Schedule work", in: parent.id)
        await backend.waitForRun(threadID: parent.id)
        backend.emit(.completed("Scheduled."), threadID: parent.id)
        backend.finish(threadID: parent.id)
        while store.thread(parent.id)?.isRunning == true { await Task.yield() }

        var liveTasks: [AskPendingBackgroundTask] = [
            AskPendingBackgroundTask(
                id: "sched-1", source: .scheduledTask, title: "Check TestFlight", startedAt: Date()),
            AskPendingBackgroundTask(
                id: "custom-2", source: .monitor, title: "Watch deploy", startedAt: Date()),
        ]
        store.registerPendingWorkProvider(
            AskSessionStore.PendingWorkProvider(
                id: "test-provider",
                tasks: { threadID in threadID == parent.id ? liveTasks : [] },
                cancelTask: { threadID, taskID in
                    guard threadID == parent.id else { return false }
                    let before = liveTasks.count
                    liveTasks.removeAll { $0.id == taskID }
                    return liveTasks.count != before
                },
                cancelAll: { threadID in
                    guard threadID == parent.id else { return }
                    liveTasks.removeAll()
                }))

        XCTAssertTrue(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertEqual(store.awaitedBackgroundTasks(for: parent.id).map(\.id), ["sched-1", "custom-2"])
        XCTAssertEqual(store.effectiveLifecycleState(of: try XCTUnwrap(store.thread(parent.id))), .waiting)

        // A turn that runs meanwhile keeps the jobs in sight, and the chat waits again once it ends.
        let firstTurnID = backend.lastRequest(for: parent.id)?.turnID
        store.send("How is it going?", in: parent.id)
        while backend.lastRequest(for: parent.id)?.turnID == firstTurnID { await Task.yield() }
        XCTAssertEqual(store.effectiveLifecycleState(of: try XCTUnwrap(store.thread(parent.id))), .working)
        XCTAssertFalse(store.isWaitingForBackgroundWork(for: parent.id))
        XCTAssertTrue(store.subagentSummary(for: parent.id).showsPanel)
        XCTAssertEqual(store.awaitedBackgroundTasks(for: parent.id).map(\.id), ["sched-1", "custom-2"])
        backend.emit(.completed("Still going."), threadID: parent.id)
        backend.finish(threadID: parent.id)
        while store.thread(parent.id)?.isRunning == true { await Task.yield() }
        XCTAssertEqual(store.effectiveLifecycleState(of: try XCTUnwrap(store.thread(parent.id))), .waiting)

        store.cancelBackgroundTask(id: "sched-1", in: parent.id)
        XCTAssertEqual(store.awaitedBackgroundTasks(for: parent.id).map(\.id), ["custom-2"])
        XCTAssertTrue(store.isWaitingForBackgroundWork(for: parent.id))

        store.cancelAllPendingWork(in: parent.id)
        XCTAssertTrue(store.awaitedBackgroundTasks(for: parent.id).isEmpty)
        XCTAssertFalse(store.isWaitingForBackgroundWork(for: parent.id))

        // A Stop that ends a watch tells the agent which one won't report, and leaves what isn't its to end.
        let watch = AskPendingBackgroundTask(id: "watch-3", source: .monitor, title: "wBlock #1298")
        let schedule = AskPendingBackgroundTask(id: "sched-4", source: .scheduledTask, title: "Nightly check")
        liveTasks = [watch, schedule]
        store.orchestration.onCancelAllBackgroundTasks = { _ in liveTasks.removeAll { $0.source == .monitor } }
        store.stop(parent.id)
        XCTAssertEqual(store.awaitedBackgroundTasks(for: parent.id).map(\.id), ["sched-4"])
        XCTAssertEqual(
            store.stoppedTasksNote(for: parent.id), "Stopped tasks will not auto-report: wBlock #1298.")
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
