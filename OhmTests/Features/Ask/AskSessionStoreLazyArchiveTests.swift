import Foundation
import OhmAgentRuntime
import OhmCore
import XCTest

@testable import Ohm

@MainActor
final class AskSessionStoreLazyArchiveTests: XCTestCase {
    private var dir: URL!
    private var archive: OhmLocalArchive<[BrowserAskThread]>!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "ohm-lazy-archive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        archive = OhmLocalArchive(url: dir.appending(path: "threads.json"))
    }

    override func tearDown() async throws {
        if let dir {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            let threadsDir = dir.appending(path: "threads")
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: threadsDir.path)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func makeStore(local: (any BrowserAskBackend)? = nil) -> AskSessionStore {
        let store = AskSessionStore(
            local: local,
            remote: LazyArchiveStubBackend(),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: archive)
        store.isSpaceLocked = { _ in false }
        return store
    }

    private func makeThreads(count: Int) -> [BrowserAskThread] {
        let now = Date()
        return (0..<count).map { idx in
            let turn = BrowserAskTurn(
                id: UUID(), prompt: "Prompt \(idx)", reply: "Reply \(idx)", state: .done,
                startedAt: now.addingTimeInterval(Double(-idx * 10)))
            return BrowserAskThread(
                id: UUID(), title: "Thread \(idx)", turns: [turn],
                updatedAt: now.addingTimeInterval(Double(-idx * 60)))
        }
    }

    func testMigrationRetainsBackupAndAbortsWithoutLosingLegacyOnFailure() throws {
        let threads = makeThreads(count: 2)
        archive.write(threads)

        // Block creating `threads/` by putting a regular file at that path so per-thread writes fail.
        let threadsBlocker = dir.appending(path: "threads")
        try Data("blocker".utf8).write(to: threadsBlocker)

        let failedStore = makeStore()
        XCTAssertNotNil(failedStore.lastArchiveError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "index.json").path))
        XCTAssertTrue(failedStore.isDirty(threads[0].id))

        // Remove the blocker and re-migrate cleanly: legacy file moves to `.migrated-backup`.
        try FileManager.default.removeItem(at: threadsBlocker)
        let migratedStore = makeStore()
        XCTAssertNil(migratedStore.lastArchiveError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.url.path))
        let backupURL = archive.url.appendingPathExtension("migrated-backup")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "index.json").path))
        XCTAssertFalse(migratedStore.isDirty(threads[0].id))
    }

    func testFailedColdHydrationPreservesColdSummaryAndNeverOverwritesDisk() throws {
        let threads = makeThreads(count: 10)
        archive.write(threads)
        let store = makeStore()

        let cold = try XCTUnwrap(store.threads.last)
        XCTAssertTrue(cold.isCold)
        let originalSummary = try XCTUnwrap(cold.coldSummary)
        let coldURL = store.threadArchive(for: cold.id).url
        let corrupt = Data("{ not valid json".utf8)
        try corrupt.write(to: coldURL)

        store.hydrateInPlace(cold.id)
        XCTAssertTrue(store.hasHydrationFailure(cold.id))
        let after = try XCTUnwrap(store.threadMetadata(cold.id))
        XCTAssertTrue(after.isCold)
        XCTAssertEqual(after.coldSummary, originalSummary)

        // Content mutations must not overwrite the corrupt file with a stub or `[]`.
        store.update(cold.id, content: true) { $0.turns = [] }
        store.saveNow()
        XCTAssertEqual(try Data(contentsOf: coldURL), corrupt)
        XCTAssertTrue(store.threadMetadata(cold.id)?.isCold == true)
    }

    func testPrefetchThreadPopulatesColdReadCacheOffMainThread() async throws {
        let threads = makeThreads(count: 11)
        archive.write(threads)
        let store = makeStore()

        let cold = try XCTUnwrap(store.threads.last)
        XCTAssertTrue(cold.isCold)
        XCTAssertFalse(store.hasCachedColdTurns(cold.id))

        store.prefetchThread(cold.id)
        let deadline = Date().addingTimeInterval(2)
        while !store.hasCachedColdTurns(cold.id), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.hasCachedColdTurns(cold.id))
        XCTAssertEqual(store.thread(cold.id)?.turns.first?.prompt, "Prompt 10")
    }

    func testStaleStopDoesNotDiscardWorkAndCanceledGenerationRejectsLateWakes() async throws {
        let backend = LazyArchiveStubBackend(ready: true)
        let store = makeStore(local: backend)
        await store.refreshProviders()

        let thread = store.startThread(in: UUID())
        store.send("Work", in: thread.id)
        await backend.waitForRun()
        let activeTurnID = try XCTUnwrap(store.thread(thread.id)?.runningTurn?.id)
        let genBefore = store.currentCancellationGeneration(for: thread.id)

        store.registerBackgroundTask(
            AskPendingBackgroundTask(id: "bg-1", source: .backgroundTask, title: "Build"),
            in: thread.id)
        let wakeID = try XCTUnwrap(
            store.enqueueWake(
                AskWakeNotification(source: .delegatedTask, outcome: "done", summary: "Child done", taskIDs: ["c-1"]),
                prompt: "Child finished", in: thread.id, mode: .queue))

        // Wrong turnID must not increment generation or dispose pending work.
        store.stop(thread.id, turn: UUID())
        XCTAssertEqual(store.currentCancellationGeneration(for: thread.id), genBefore)
        XCTAssertEqual(store.wakeDeliveryState(for: wakeID), .pending)
        XCTAssertEqual(store.pendingBackgroundTasksByThread[thread.id]?.count, 1)

        // Matching stop increments generation and disposes pending wakes and jobs.
        store.stop(thread.id, turn: activeTurnID)
        XCTAssertGreaterThan(store.currentCancellationGeneration(for: thread.id), genBefore)
        XCTAssertEqual(store.wakeDeliveryState(for: wakeID), .disposed)
        XCTAssertNil(store.pendingBackgroundTasksByThread[thread.id])

        // Late completion from the older generation or unregistered job must not enqueue a wake.
        store.completeBackgroundTask(
            id: "bg-1", in: thread.id, outcome: "done", summary: "Late build", generation: genBefore)
        XCTAssertNil(
            store.enqueueWake(
                AskWakeNotification(source: .backgroundTask, outcome: "done", summary: "Stale", taskIDs: ["bg-1"]),
                prompt: "Stale wake", in: thread.id, mode: .immediate, generation: genBefore))
        XCTAssertEqual(store.thread(thread.id)?.turns.count, 1)
    }

    func testMergeBackThreadDoesNotClobberRunningDestinationTurn() async throws {
        let backend = LazyArchiveStubBackend(ready: true)
        let store = makeStore(local: backend)
        await store.refreshProviders()

        let spaceID = UUID()
        let workspace = dir.appending(path: "repo").path
        let source = store.startThread(in: spaceID, workspacePath: workspace)
        let target = store.startThread(in: spaceID, workspacePath: workspace)
        store.send("Run task", in: target.id)
        await backend.waitForRun()
        let runningID = try XCTUnwrap(store.thread(target.id)?.runningTurn?.id)

        XCTAssertTrue(store.mergeBackThread(source.id, into: target.id, summary: "Branch result"))
        XCTAssertTrue(store.thread(target.id)?.isRunning == true)
        XCTAssertEqual(store.thread(target.id)?.runningTurn?.id, runningID)
        XCTAssertEqual(store.thread(target.id)?.turns.count, 1)

        // The running turn stays stoppable.
        store.stop(target.id, turn: runningID)
        XCTAssertFalse(store.thread(target.id)?.isRunning == true)
    }

    func testFailedThreadWriteSkipsIndexCommitAndPreservesExistingIndex() throws {
        let store = makeStore()
        let spaceID = UUID()
        let threadA = store.startThread(in: spaceID)
        store.update(threadA.id, content: true) {
            $0.title = "Thread A"
            $0.turns = [BrowserAskTurn(id: UUID(), prompt: "A", reply: "Done A", state: .done)]
        }
        let threadB = store.startThread(in: spaceID)
        store.saveNow()

        let indexURL = dir.appending(path: "index.json")
        let originalIndexData = try Data(contentsOf: indexURL)
        let blockerDir = store.threadArchive(for: threadB.id).url
        try FileManager.default.removeItem(at: blockerDir)
        try FileManager.default.createDirectory(at: blockerDir, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: blockerDir.appending(path: "sentinel"))

        store.update(threadB.id, content: true) {
            $0.title = "Thread B"
            $0.turns = [BrowserAskTurn(id: UUID(), prompt: "B", reply: "Done B", state: .done)]
        }
        store.saveNow()
        XCTAssertNotNil(store.lastArchiveError)
        XCTAssertTrue(store.isDirty(threadB.id))
        XCTAssertEqual(try Data(contentsOf: indexURL), originalIndexData)

        try FileManager.default.removeItem(at: blockerDir)
        store.saveNow()
        XCTAssertNil(store.lastArchiveError)
        XCTAssertFalse(store.isDirty(threadB.id))

        let reloaded = makeStore()
        XCTAssertEqual(Set(reloaded.threads.map(\.id)), [threadA.id, threadB.id])
    }

    func testMetadataOnlySaveDoesNotCommitIndexReferencingUnwrittenDirtyThread() async throws {
        let store = makeStore()
        let spaceID = UUID()
        let threadA = store.startThread(in: spaceID)
        store.update(threadA.id, content: true) {
            $0.title = "Thread A"
            $0.turns = [BrowserAskTurn(id: UUID(), prompt: "A", reply: "Done A", state: .done)]
        }
        store.saveNow()

        let indexURL = dir.appending(path: "index.json")
        let originalIndexData = try Data(contentsOf: indexURL)

        let threadB = store.startThread(in: spaceID)
        let blockerDir = store.threadArchive(for: threadB.id).url
        try FileManager.default.createDirectory(at: blockerDir, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: blockerDir.appending(path: "sentinel"))

        store.update(threadB.id, content: true) {
            $0.title = "Thread B"
            $0.turns = [BrowserAskTurn(id: UUID(), prompt: "B", reply: "Done B", state: .done)]
        }
        // First async save queues threadB (which will fail because its path is a directory).
        store.save()
        // Subsequent metadata-only save runs immediately while threadB is still queued/unwritten.
        store.update(threadA.id, content: false) { $0.title = "Thread A Renamed" }
        store.save()

        OhmLocalArchiveQueue.queue.sync {}
        await Task.yield()
        // Also verify a metadata-only save after the failed callback never commits index referencing threadB.
        store.update(threadA.id, content: false) { $0.title = "Thread A Renamed Again" }
        store.save()
        OhmLocalArchiveQueue.queue.sync {}

        XCTAssertTrue(store.isDirty(threadB.id))
        XCTAssertEqual(try Data(contentsOf: indexURL), originalIndexData)
        let savedIndex = try OhmLocalArchiveQueue.decoder.decode(AskThreadIndex.self, from: Data(contentsOf: indexURL))
        XCTAssertFalse(savedIndex.threads.contains { $0.thread.id == threadB.id })
    }

    func testBackToBackSavesCommitBothChatsToIndex() async throws {
        let store = makeStore()
        let spaceID = UUID()
        let indexURL = dir.appending(path: "index.json")

        let threadA = store.startThread(in: spaceID)
        store.update(threadA.id, content: true) {
            $0.title = "Thread A"
            $0.turns = [BrowserAskTurn(id: UUID(), prompt: "A", reply: "Done A", state: .done)]
        }
        store.save()

        let threadB = store.startThread(in: spaceID)
        store.update(threadB.id, content: true) {
            $0.title = "Thread B"
            $0.turns = [BrowserAskTurn(id: UUID(), prompt: "B", reply: "Done B", state: .done)]
        }
        store.save()

        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let data = try? Data(contentsOf: indexURL),
                let saved = try? OhmLocalArchiveQueue.decoder.decode(AskThreadIndex.self, from: data),
                Set(saved.threads.map(\.thread.id)) == [threadA.id, threadB.id]
            {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let data = try Data(contentsOf: indexURL)
        let saved = try OhmLocalArchiveQueue.decoder.decode(AskThreadIndex.self, from: data)
        XCTAssertEqual(Set(saved.threads.map(\.thread.id)), [threadA.id, threadB.id])
        XCTAssertFalse(store.isDirty(threadA.id))
        XCTAssertFalse(store.isDirty(threadB.id))
        XCTAssertNil(store.lastArchiveError)
    }

    func testStopRejectsLateDelegatedChildWake() async throws {
        let backend = LazyArchiveStubBackend(ready: true)
        let store = makeStore(local: backend)
        await store.refreshProviders()

        let parent = store.startThread(in: UUID())
        store.send("Parent work", in: parent.id)
        await backend.waitForRun()
        let parentTurnID = try XCTUnwrap(store.thread(parent.id)?.turns.first?.id)

        let delegated = try await store.delegateTask(
            AgentDelegateTaskRequest(task: "Child task", title: "Subtask", mode: .async, callerTrustDial: .ask),
            from: parent.id, turn: parentTurnID)
        let childID = try XCTUnwrap(UUID(uuidString: delegated.childThreadId))
        let taskID = try XCTUnwrap(UUID(uuidString: delegated.taskId))
        await backend.waitForRun()

        // Stopping parent invalidates the delegated child's captured generation.
        store.stop(parent.id)
        XCTAssertEqual(store.thread(parent.id)?.turns.count, 1)

        backend.emit(.completed("Late child result"), for: childID)
        backend.finish(for: childID)
        while store.thread(childID)?.isRunning == true { await Task.yield() }

        let parentTurn = try XCTUnwrap(store.thread(parent.id)?.turns.first)
        let step = try XCTUnwrap(parentTurn.steps.first { $0.delegated?.taskID == taskID })
        XCTAssertEqual(step.delegated?.status, "done")
        XCTAssertEqual(store.thread(parent.id)?.turns.count, 1)
    }

    func testNonAwaitedBackgroundJobDoesNotHoldStateButStillDeliversWake() async throws {
        let backend = LazyArchiveStubBackend(ready: true)
        let store = makeStore(local: backend)
        await store.refreshProviders()

        let thread = store.startThread(in: UUID())
        store.registerBackgroundTask(
            AskPendingBackgroundTask(id: "bg-awaited", source: .backgroundTask, title: "Awaited"),
            in: thread.id, awaited: true)
        XCTAssertEqual(store.delegatedWorkState(for: thread.id), .waitingForBackground)
        store.unregisterBackgroundTask(id: "bg-awaited", in: thread.id)

        store.registerBackgroundTask(
            AskPendingBackgroundTask(id: "bg-detached", source: .backgroundTask, title: "Detached"),
            in: thread.id, awaited: false)
        XCTAssertEqual(store.delegatedWorkState(for: thread.id), .idle)

        store.completeBackgroundTask(id: "bg-detached", in: thread.id, outcome: "done", summary: "Detached finished")
        XCTAssertEqual(store.thread(thread.id)?.turns.count, 1)
        XCTAssertTrue(store.thread(thread.id)?.turns.last?.prompt.contains("Detached finished") == true)
    }

    func testDeliverScheduledTaskValidatesDestinationAndHonorsFreshSession() async throws {
        let backend = LazyArchiveStubBackend(ready: true)
        let store = makeStore(local: backend)
        await store.refreshProviders()

        let spaceID = UUID()
        let otherSpaceID = UUID()
        let workspace = dir.appending(path: "repo")
        let otherWorkspace = dir.appending(path: "other-repo")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherWorkspace, withIntermediateDirectories: true)

        let bound = store.startThread(in: spaceID, workspacePath: workspace.path)
        let missingTask = OhmScheduledTask(
            title: "Missing", prompt: "Ping", schedule: .once(runAt: Date().addingTimeInterval(60)),
            boundThreadID: UUID(), ownerSpaceID: spaceID, freshSession: false, workspacePath: workspace.path)
        let deliveredMissing = await store.deliverScheduledTask(missingTask)
        XCTAssertFalse(deliveredMissing)

        let wrongSpaceTask = OhmScheduledTask(
            title: "Wrong Space", prompt: "Ping", schedule: .once(runAt: Date().addingTimeInterval(60)),
            boundThreadID: bound.id, ownerSpaceID: otherSpaceID, freshSession: false, workspacePath: workspace.path)
        let deliveredWrongSpace = await store.deliverScheduledTask(wrongSpaceTask)
        XCTAssertFalse(deliveredWrongSpace)

        let wrongWorkspaceTask = OhmScheduledTask(
            title: "Wrong Workspace", prompt: "Ping", schedule: .once(runAt: Date().addingTimeInterval(60)),
            boundThreadID: bound.id, ownerSpaceID: spaceID, freshSession: false, workspacePath: otherWorkspace.path)
        let deliveredWrongWorkspace = await store.deliverScheduledTask(wrongWorkspaceTask)
        XCTAssertFalse(deliveredWrongWorkspace)

        let freshTask = OhmScheduledTask(
            title: "Fresh Run", prompt: "Run check", schedule: .once(runAt: Date().addingTimeInterval(60)),
            boundThreadID: bound.id, ownerSpaceID: spaceID, freshSession: true, workspacePath: workspace.path)
        let deliveredFresh = await store.deliverScheduledTask(freshTask)
        XCTAssertTrue(deliveredFresh)
        XCTAssertEqual(store.thread(bound.id)?.turns.count, 0)
        let freshThread = try XCTUnwrap(store.threads.first { $0.id != bound.id })
        XCTAssertEqual(freshThread.spaceID, spaceID)
        XCTAssertEqual(freshThread.workspacePath, workspace.path)
        XCTAssertTrue(freshThread.turns.last?.prompt.contains("Run check") == true)
    }

    func testLoadColdTurnsDoesNotStallBehindBusyArchiveQueue() throws {
        let threads = makeThreads(count: 10)
        archive.write(threads)
        let store = makeStore()
        let cold = try XCTUnwrap(store.threads.last)
        XCTAssertTrue(cold.isCold)

        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        OhmLocalArchiveQueue.queue.async {
            started.signal()
            _ = release.wait(timeout: .now() + 5)
        }
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        defer { release.signal() }

        XCTAssertEqual(store.thread(cold.id)?.turns.first?.prompt, "Prompt 9")
    }

    func testPostYieldReplyAndPageReadApplyAfterCompletion() async throws {
        let backend = LazyArchiveStubBackend(ready: true)
        let store = makeStore(local: backend)
        await store.refreshProviders()

        let thread = store.startThread(in: UUID())
        store.send("Draw chart", in: thread.id)
        await backend.waitForRun()

        backend.emit(.completed("Draft visual"), for: thread.id)
        try await Task.sleep(for: .milliseconds(20))
        let doneTurn = try XCTUnwrap(store.thread(thread.id)?.turns.first)
        XCTAssertEqual(doneTurn.state, .done)
        XCTAssertEqual(doneTurn.reply, "Draft visual")

        let measured = BrowserAskReadPage(address: "https://example.com", tabID: nil, spaceID: nil, mediaSeconds: 42)
        backend.emit(.pageRead(measured), for: thread.id)
        backend.emit(.reply("Repaired visual", messageID: nil), for: thread.id)
        backend.finish(for: thread.id)
        try await Task.sleep(for: .milliseconds(20))

        let updated = try XCTUnwrap(store.thread(thread.id)?.turns.first)
        XCTAssertEqual(updated.reply, "Repaired visual")
        XCTAssertEqual(updated.readPage?.mediaSeconds, 42)
    }

    func testHasPersistedBackgroundWorkDetectsNonEmptyStores() throws {
        let schedules = dir.appending(path: "schedules.json")
        let watches = dir.appending(path: "pr-watches.json")
        let jobs = dir.appending(path: "process-watches.json")
        let restarts = dir.appending(path: "restart-recovery.json")
        func hasWork() -> Bool {
            OhmMacAskBackend.hasPersistedBackgroundWork(
                scheduledTasksURL: schedules, prWatchesURL: watches, processWatchesURL: jobs,
                restartLedgerURL: restarts)
        }
        XCTAssertFalse(hasWork())
        try Data("[]".utf8).write(to: schedules)
        XCTAssertFalse(hasWork())
        for store in [watches, jobs, restarts] {
            try Data("[{}]".utf8).write(to: store)
            XCTAssertTrue(hasWork(), store.lastPathComponent)
            try FileManager.default.removeItem(at: store)
        }
    }
}

@MainActor
private final class LazyArchiveStubBackend: BrowserAskBackend {
    private let ready: Bool
    private var runWaiters: [CheckedContinuation<Void, Never>] = []
    private var continuations: [UUID: AsyncStream<BrowserAskEvent>.Continuation] = [:]
    private var runCount = 0
    private var consumedRuns = 0

    init(ready: Bool = false) {
        self.ready = ready
    }

    func providers() async -> [BrowserAskProvider] {
        guard ready else { return [] }
        return [
            BrowserAskProvider(
                id: "stub", title: "Stub", symbol: "sparkles",
                models: [
                    BrowserAskModel(
                        id: "default", title: "Default", efforts: [], defaultEffortID: nil, isDefault: true)
                ],
                isReady: true)
        ]
    }

    func run(_ request: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        AsyncStream { continuation in
            self.continuations[request.threadID] = continuation
            self.runCount += 1
            if let waiter = self.runWaiters.first {
                self.runWaiters.removeFirst()
                self.consumedRuns = self.runCount
                waiter.resume()
            }
        }
    }

    func emit(_ event: BrowserAskEvent, for threadID: UUID) {
        continuations[threadID]?.yield(event)
    }

    func finish(for threadID: UUID) {
        continuations.removeValue(forKey: threadID)?.finish()
    }

    func waitForRun() async {
        if runCount > consumedRuns {
            consumedRuns = runCount
            return
        }
        await withCheckedContinuation { runWaiters.append($0) }
    }

    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, always _: Bool, hostDeviceID _: UUID?) async -> Bool { false }
    func shutdown() async {}
}
