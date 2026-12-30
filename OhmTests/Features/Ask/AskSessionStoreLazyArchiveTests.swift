import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import Synchronization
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

    private func makeBackend(ready: Bool = false) -> TestBrowserAskBackend {
        guard ready else { return TestBrowserAskBackend() }
        return TestBrowserAskBackend(providers: [
            BrowserAskProvider(
                id: "stub", title: "Stub", symbol: "sparkles",
                models: [
                    BrowserAskModel(
                        id: "default", title: "Default", efforts: [], defaultEffortID: nil, isDefault: true)
                ],
                isReady: true)
        ])
    }

    private func makeStore(local: (any BrowserAskBackend)? = nil) -> AskSessionStore {
        let store = AskSessionStore(
            local: local,
            remote: TestBrowserAskBackend(),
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
        let backend = makeBackend(ready: true)
        let store = makeStore(local: backend)
        await store.refreshProviders()

        let thread = store.startThread(in: UUID())
        store.send("Work", in: thread.id)
        await backend.waitForRun()
        let activeTurnID = try XCTUnwrap(store.thread(thread.id)?.runningTurn?.id)
        let genBefore = store.currentCancellationGeneration(for: thread.id)

        let work = TestPendingWork(in: store)
        work.jobs[thread.id] = [AskPendingBackgroundTask(id: "bg-1", title: "Build")]
        let wakeID = try XCTUnwrap(
            store.enqueueWake(
                AskWakeNotification(source: .delegatedTask, outcome: "done", summary: "Child done", taskIDs: ["c-1"]),
                prompt: "Child finished", in: thread.id, mode: .queue))

        // Wrong turnID must not increment generation or dispose pending work.
        store.stop(thread.id, turn: UUID())
        XCTAssertEqual(store.currentCancellationGeneration(for: thread.id), genBefore)
        XCTAssertEqual(store.wakeDeliveryState(for: wakeID), .pending)
        XCTAssertEqual(work.cancelledIDs, [])

        // Matching stop increments generation and disposes pending wakes and jobs.
        store.stop(thread.id, turn: activeTurnID)
        XCTAssertGreaterThan(store.currentCancellationGeneration(for: thread.id), genBefore)
        XCTAssertEqual(store.wakeDeliveryState(for: wakeID), .disposed)
        XCTAssertEqual(work.cancelledIDs, ["bg-1"])

        // Late completion from the older generation must not enqueue a wake.
        XCTAssertNil(
            store.enqueueWake(
                AskWakeNotification(source: .backgroundTask, outcome: "done", summary: "Stale", taskIDs: ["bg-1"]),
                prompt: "Stale wake", in: thread.id, mode: .immediate, generation: genBefore))
        XCTAssertEqual(store.thread(thread.id)?.turns.count, 1)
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

    func testAFailedSaveIsTriedAgainByItselfAndThenSaysSo() async throws {
        let store = makeStore()
        store.saveRetryDelays = [.milliseconds(60), .milliseconds(60)]
        let id = store.startThread(in: UUID()).id
        store.saveNow()
        let file = store.threadArchive(for: id).url
        func block() throws {
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: file.appending(path: "sentinel"))
        }

        // It clears up before the retries run out, and nothing else asks for a save.
        try block()
        store.update(id, content: true) { $0.title = "Kept" }
        store.save()
        try await waitUntil { store.lastArchiveError != nil }
        try FileManager.default.removeItem(at: file)
        try await waitUntil { !store.isDirty(id) }
        XCTAssertNil(store.saveFailure)
        XCTAssertEqual(store.threadArchive(for: id).read()?.title, "Kept")

        // It doesn't, so the person hears of it until a save works.
        try block()
        store.update(id, content: true) { $0.title = "Kept too" }
        store.save()
        try await waitUntil { store.saveFailure != nil }
        XCTAssertTrue(store.isDirty(id))
        try FileManager.default.removeItem(at: file)
        store.save()
        try await waitUntil { store.saveFailure == nil && !store.isDirty(id) }
        XCTAssertEqual(store.threadArchive(for: id).read()?.title, "Kept too")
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
                Set(saved.threads.map(\.thread.id)) == [threadA.id, threadB.id],
                !store.isDirty(threadA.id), !store.isDirty(threadB.id)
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
        let backend = makeBackend(ready: true)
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

        // Stopping the parent stops what it gave away, and nothing of it wakes the parent any more.
        store.stop(parent.id)
        XCTAssertEqual(store.thread(parent.id)?.turns.count, 1)
        XCTAssertEqual(store.thread(childID)?.turns.last?.state, .stopped)
        XCTAssertEqual(store.delegatedTask(taskID)?.task.delivery.state, .disposed)

        backend.emit(.completed("Late child result"), for: childID)
        backend.finish(for: childID)
        while store.thread(childID)?.isRunning == true { await Task.yield() }

        let parentTurn = try XCTUnwrap(store.thread(parent.id)?.turns.first)
        let step = try XCTUnwrap(parentTurn.steps.first { $0.delegated?.taskID == taskID })
        XCTAssertEqual(step.delegated?.status, "cancelled")
        XCTAssertEqual(store.thread(parent.id)?.turns.count, 1)
    }

    func testDeliverScheduledTaskValidatesDestinationAndHonorsFreshSession() async throws {
        let backend = makeBackend(ready: true)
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
        let backend = makeBackend(ready: true)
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
        let restarts = dir.appending(path: "restart-recovery.json")
        func hasWork() -> Bool {
            OhmMacAskBackend.hasPersistedBackgroundWork(
                scheduledTasksURL: schedules, prWatchesURL: watches, restartLedgerURL: restarts)
        }
        XCTAssertFalse(hasWork())
        try Data("[]".utf8).write(to: schedules)
        XCTAssertFalse(hasWork())
        for store in [watches, restarts] {
            try Data("[{}]".utf8).write(to: store)
            XCTAssertTrue(hasWork(), store.lastPathComponent)
            try FileManager.default.removeItem(at: store)
        }
    }

    func testShowSwitchesImmediatelyAndHydratesAsynchronouslyWithStaleRejection() async throws {
        let spaceID = UUID()
        let now = Date()
        let threads = (0..<10).map { idx in
            BrowserAskThread(
                id: UUID(), title: "Thread \(idx)",
                turns: [
                    BrowserAskTurn(
                        id: UUID(), prompt: "Prompt \(idx)", reply: "Reply \(idx)", state: .done,
                        startedAt: now.addingTimeInterval(Double(-idx * 10)))
                ],
                updatedAt: now.addingTimeInterval(Double(-idx * 60)), spaceID: spaceID)
        }
        archive.write(threads)
        let store = makeStore()
        let cold = try XCTUnwrap(store.threads.last)
        XCTAssertTrue(cold.isCold)

        store.show(cold.id)
        XCTAssertEqual(store.shown[spaceID], .chat(cold.id))
        // `show(_:)` returns immediately while cold hydration runs off the main actor.
        XCTAssertTrue(store.current(in: spaceID)?.id == cold.id)

        let deadline = Date().addingTimeInterval(2)
        while store.threadMetadataSnapshot(cold.id)?.isCold == true, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(store.threadMetadataSnapshot(cold.id)?.isCold == true)
        XCTAssertEqual(store.thread(cold.id)?.turns.first?.prompt, "Prompt 9")
        XCTAssertFalse(store.hydratingThreadIDs.contains(cold.id))

        // Stale hydration rejection: deleting a cold thread while hydration is queued leaves it gone.
        let anotherCold = try XCTUnwrap(store.threads.dropLast().last)
        XCTAssertTrue(anotherCold.isCold)
        store.requestAsyncHydration(anotherCold.id)
        store.markDeleted(anotherCold.id)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(store.hydratingThreadIDs.contains(anotherCold.id))
        XCTAssertFalse(store.hasCachedColdTurns(anotherCold.id))
    }

    func testSyncChatsSkipsUnchangedMutationAndDefersInactiveStaleChats() async throws {
        let mac = UUID()
        let remote = TestBrowserAskBackend(takesAnswers: true)
        var fetchedTurns: [UUID] = []
        remote.turnsHandler = { sessionID, _ in
            fetchedTurns.append(sessionID)
            guard let chat = remote.hosted[mac]?.first(where: { $0.thread.id == sessionID }) else { return [] }
            return chat.thread.turns
        }
        let bridge = OhmDeviceLinkBridge()
        let deviceLink = DeviceLinkSessionStore(bridge: bridge, hosting: nil)
        bridge.remember(
            LinkedDevice(
                id: mac, name: "Mini", kind: .macDesktop, publicKeyFingerprint: "fp-\(mac.uuidString)",
                publicKeyData: Data([1, 2, 3]), grantedScope: .approve))
        let store = AskSessionStore(local: nil, remote: remote, deviceLink: deviceLink, archive: archive)
        store.isSpaceLocked = { _ in false }

        let now = Date()
        let activeID = UUID()
        let inactiveID = UUID()
        func hosted(_ id: UUID, title: String, needsApproval: Bool, reply: String) -> BrowserAskHostedChat {
            var thread = BrowserAskThread(
                id: id, title: title, hostDeviceID: mac, remoteSessionID: id,
                turns: [BrowserAskTurn(id: UUID(), prompt: "Hi", reply: reply, state: .done)],
                updatedAt: now)
            thread.remoteHasChildPendingApproval = needsApproval
            thread.remoteVersion = "\(reply)-\(needsApproval)"
            return BrowserAskHostedChat(thread: thread)
        }
        remote.hosted = [
            mac: [
                hosted(activeID, title: "Active", needsApproval: true, reply: "v1"),
                hosted(inactiveID, title: "Inactive", needsApproval: false, reply: "v1"),
            ]
        ]
        // First sync fetches both because neither has been synced from the Mac yet.
        await store.syncChats(with: mac)
        let initialFetches = fetchedTurns.count
        XCTAssertEqual(initialFetches, 2)

        // Second identical sync fires zero `threads` observations and zero turn refetches.
        let didObserveMutation = Mutex(false)
        withObservationTracking {
            _ = store.threads
        } onChange: {
            didObserveMutation.withLock { $0 = true }
        }
        await store.syncChats(with: mac)
        XCTAssertFalse(didObserveMutation.withLock { $0 })
        XCTAssertEqual(fetchedTurns.count, initialFetches)

        // When both become stale, only the approval-blocked chat fetches immediately; inactive waits for selection.
        remote.hosted = [
            mac: [
                hosted(activeID, title: "Active", needsApproval: true, reply: "v2"),
                hosted(inactiveID, title: "Inactive", needsApproval: false, reply: "v2"),
            ]
        ]
        await store.syncChats(with: mac)
        let fetchedAfterStale = Array(fetchedTurns.dropFirst(initialFetches))
        XCTAssertEqual(fetchedAfterStale, [activeID])
        XCTAssertNotNil(store.staleRemoteVersions[inactiveID])

        // Opening the inactive stale chat fetches it on demand and clears the stale marker.
        await store.loadTurns(of: inactiveID)
        XCTAssertNil(store.staleRemoteVersions[inactiveID])
        XCTAssertEqual(fetchedTurns.last, inactiveID)
    }

    func testRefreshMemoryReceiptsSkipsRefetchWhenRemoteVersionUnchanged() async throws {
        let mac = UUID()
        let remote = CountingReceiptBackend(base: TestBrowserAskBackend(takesAnswers: true))
        let bridge = OhmDeviceLinkBridge()
        let deviceLink = DeviceLinkSessionStore(bridge: bridge, hosting: nil)
        bridge.remember(
            LinkedDevice(
                id: mac, name: "Mini", kind: .macDesktop, publicKeyFingerprint: "fp-\(mac.uuidString)",
                publicKeyData: Data([4, 5, 6]), grantedScope: .approve))
        let store = AskSessionStore(local: nil, remote: remote, deviceLink: deviceLink, archive: archive)
        store.isSpaceLocked = { _ in false }

        let sessionID = UUID()
        let messageID = UUID()
        let receipt = BrowserAskMemoryReceipt(
            id: "note-1", title: "Note", filePath: "note.md", scopeLabel: "Space",
            matchReason: "Match", score: 0.9, excerpt: "Live excerpt", tokenCost: 10)
        let turns = [
            BrowserAskTurn(
                id: messageID, prompt: "Check", reply: "Done", state: .done,
                remoteMessageID: messageID, memoryReceipts: [receipt])
        ]
        var hostedThread = BrowserAskThread(
            id: sessionID, title: "Memory chat", hostDeviceID: mac, remoteSessionID: sessionID,
            turns: [], updatedAt: Date())
        hostedThread.remoteVersion = "v1"
        remote.base.hosted = [mac: [BrowserAskHostedChat(thread: hostedThread)]]
        remote.base.turnsHandler = { _, _ in turns }
        remote.base.receipts = [messageID: [receipt]]

        await store.syncChats(with: mac)
        XCTAssertEqual(remote.receiptFetchCount, 0)
        XCTAssertEqual(store.threadMetadata(sessionID)?.remoteVersion, "v1")

        // Reopening the synced chat revalidates receipts through the authenticated host path
        // (which uses compact delta sync over Device Link) and conceals them immediately if denied.
        await store.refreshMemoryReceipts(in: sessionID)
        XCTAssertEqual(remote.receiptFetchCount, 1)
        remote.base.receipts = nil
        await store.refreshMemoryReceipts(in: sessionID)
        XCTAssertEqual(remote.receiptFetchCount, 2)
        XCTAssertNil(store.thread(sessionID)?.turns.first?.memoryReceipts.first?.excerpt)
    }

    func testColdThreadSelectionUsesMetadataWithoutSynchronousDecodeAndHydratesAsync() async throws {
        let spaceID = UUID()
        let now = Date()
        let threads = (0..<10).map { idx in
            BrowserAskThread(
                id: UUID(), title: "Thread \(idx)",
                turns: [
                    BrowserAskTurn(
                        id: UUID(), prompt: "Prompt \(idx)", reply: "Reply \(idx)", state: .done,
                        startedAt: now.addingTimeInterval(Double(-idx * 10)))
                ],
                updatedAt: now.addingTimeInterval(Double(-idx * 60)), spaceID: spaceID)
        }
        archive.write(threads)
        let store = makeStore()

        let cold = try XCTUnwrap(store.threads.last)
        XCTAssertTrue(cold.isCold)
        XCTAssertTrue(cold.hasTurns)
        XCTAssertFalse(cold.turns.isEmpty, "Cold populated threads carry a synthetic preview turn.")
        XCTAssertFalse(store.isThreadHydrated(cold.id))
        XCTAssertNil(store.hydratedThreadSnapshot(cold.id))
        XCTAssertEqual(store.visibleThreadMetadata(cold.id)?.isCold, true)

        let matches = store.sidebarChats(in: spaceID, matching: cold.title.lowercased())
        XCTAssertEqual(matches.active.map(\.id), [cold.id])
        XCTAssertEqual(store.sidebarChats(in: spaceID, matching: "reply 9").active.map(\.id), [cold.id])
        XCTAssertEqual(store.sidebarChats(in: spaceID, matching: "prompt 9").active.map(\.id), [cold.id])
        XCTAssertTrue(store.sidebarChats(in: UUID(), matching: cold.title).active.isEmpty)
        store.isSpaceLocked = { $0 == spaceID }
        XCTAssertTrue(store.sidebarChats(in: spaceID, matching: cold.title).active.isEmpty)
        store.isSpaceLocked = { _ in false }
        XCTAssertFalse(store.isThreadHydrated(cold.id))

        store.show(cold.id)
        XCTAssertEqual(store.shown[spaceID], .chat(cold.id))
        XCTAssertFalse(store.isThreadHydrated(cold.id))

        let deadline = Date().addingTimeInterval(2)
        while !store.isThreadHydrated(cold.id), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.isThreadHydrated(cold.id))
        XCTAssertFalse(store.isThreadHydrating(cold.id))
        XCTAssertEqual(store.hydratedThreadSnapshot(cold.id)?.turns.first?.prompt, "Prompt 9")
    }

    func testSidebarSearchKeepsTheSameVisiblePromptPreviewAfterHydration() throws {
        let spaceID = UUID()
        var threads = makeThreads(count: 10)
        threads[9].spaceID = spaceID
        threads[9].turns[0].prompt = "Visible" + String(repeating: "a", count: 153) + "BeyondLimit"
        threads[8].spaceID = spaceID
        threads[8].turns[0].prompt = "Visible" + BrowserAskTurn.contextMarker + "HiddenContext"
        archive.write(threads)
        let store = makeStore()
        func checkPreview() {
            XCTAssertEqual(store.sidebarChats(in: spaceID, matching: "Visible").active.count, 2)
            XCTAssertTrue(store.sidebarChats(in: spaceID, matching: "BeyondLimit").isEmpty)
            XCTAssertTrue(store.sidebarChats(in: spaceID, matching: "HiddenContext").isEmpty)
        }
        checkPreview()
        for chat in threads.suffix(2) {
            XCTAssertFalse(store.isThreadHydrated(chat.id))
            store.hydrateInPlace(chat.id)
            XCTAssertTrue(store.isThreadHydrated(chat.id))
        }
        checkPreview()
    }

    func testMovingAChatRechecksSpaceAccessAfterTheMenuOpens() throws {
        let spaceID = UUID()
        var chat = try XCTUnwrap(makeThreads(count: 1).first)
        chat.spaceID = spaceID
        let store = makeStore()
        store.threads = [chat]
        let mac = BrowserAskHost(id: UUID(), name: "Mac", symbol: "desktopcomputer", isReachable: true)
        XCTAssertNotNil(store.visibleThreadMetadata(chat.id))
        store.isSpaceLocked = { $0 == spaceID }
        store.move(chat.id, to: mac)
        XCTAssertNil(store.moves[chat.id])
    }

    func testSendingWhileColdOrFailedHydrationDoesNotClearDraftOrReportAccepted() throws {
        let threads = makeThreads(count: 10)
        archive.write(threads)
        let store = makeStore(local: makeBackend(ready: true))

        let cold = try XCTUnwrap(store.threads.last)
        XCTAssertTrue(cold.isCold)
        let coldURL = store.threadArchive(for: cold.id).url
        try Data("{ invalid json".utf8).write(to: coldURL)

        let attachment = BrowserAskAttachment(fileURL: dir.appending(path: "draft.txt"))
        store.setDraft("Keep this unsent draft", for: cold.id)
        store.setAttachments([attachment], for: cold.id)

        XCTAssertFalse(store.submit(prompt: "Keep this unsent draft", in: cold.id, attachments: [attachment]))
        XCTAssertTrue(store.hasHydrationFailure(cold.id))
        XCTAssertNotNil(store.sendBlocker(in: store.threadMetadataSnapshot(cold.id)))
        XCTAssertEqual(store.draft(for: cold.id), "Keep this unsent draft")
        XCTAssertEqual(store.attachments(for: cold.id), [attachment])

        XCTAssertFalse(store.send("Keep this unsent draft", in: cold.id, attachments: [attachment]))
        XCTAssertEqual(store.draft(for: cold.id), "Keep this unsent draft")
        XCTAssertEqual(store.attachments(for: cold.id), [attachment])
    }

    func testConcurrentRemoteDetailFetchesCoalesceIntoSingleTransfer() async throws {
        let mac = UUID()
        let spaceID = UUID()
        let sessionID = UUID()
        let remote = TestBrowserAskBackend(takesAnswers: true)
        var fetchCount = 0
        var releaseFetch: CheckedContinuation<Void, Never>?
        var didStartFetch: CheckedContinuation<Void, Never>?
        var fetchedOnce = false
        let turnID = UUID()
        let initialTurn = BrowserAskTurn(id: turnID, prompt: "Initial", reply: "v1 reply", state: .done)
        let updatedTurn = BrowserAskTurn(id: turnID, prompt: "Initial", reply: "v2 reply", state: .done)
        remote.turnsHandler = { requestedSession, _ in
            guard requestedSession == sessionID else { return [] }
            fetchCount += 1
            if fetchCount == 1 {
                return [initialTurn]
            }
            if !fetchedOnce {
                fetchedOnce = true
                didStartFetch?.resume()
                didStartFetch = nil
                await withCheckedContinuation { continuation in
                    releaseFetch = continuation
                }
            }
            return [updatedTurn]
        }

        let bridge = OhmDeviceLinkBridge()
        let deviceLink = DeviceLinkSessionStore(bridge: bridge, hosting: nil)
        bridge.remember(
            LinkedDevice(
                id: mac, name: "Mini", kind: .macDesktop, publicKeyFingerprint: "fp-\(mac.uuidString)",
                publicKeyData: Data([7, 8, 9]), grantedScope: .approve))
        let store = AskSessionStore(local: nil, remote: remote, deviceLink: deviceLink, archive: archive)
        store.isSpaceLocked = { _ in false }

        func hosted(version: String) -> BrowserAskHostedChat {
            var thread = BrowserAskThread(
                id: sessionID, title: "Remote chat", hostDeviceID: mac, remoteSessionID: sessionID,
                turns: [],
                updatedAt: Date(), spaceID: spaceID)
            thread.remoteVersion = version
            return BrowserAskHostedChat(thread: thread)
        }

        remote.hosted = [mac: [hosted(version: "v1")]]
        await store.syncChats(with: mac)
        XCTAssertEqual(fetchCount, 1)

        // Advance host to v2 while inactive so opening it triggers stale remote fetch.
        remote.hosted = [mac: [hosted(version: "v2")]]
        await store.syncChats(with: mac)
        XCTAssertEqual(store.staleRemoteVersions[sessionID], "v2")
        XCTAssertEqual(fetchCount, 1)

        let started = Task { @MainActor in
            await withCheckedContinuation { continuation in
                didStartFetch = continuation
            }
        }
        store.show(sessionID)
        store.setViewedThread(sessionID, forSurface: UUID())
        let loadA = Task { @MainActor in await store.loadTurns(of: sessionID) }
        let loadB = Task { @MainActor in await store.loadTurns(of: sessionID) }

        await started.value
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(fetchCount, 2, "Concurrent requests for the same (host, session, version) must coalesce.")

        releaseFetch?.resume()
        releaseFetch = nil
        let outcomeA = await loadA.value
        let outcomeB = await loadB.value
        XCTAssertEqual(outcomeA, .loaded)
        XCTAssertEqual(outcomeB, .loaded)
        XCTAssertNil(store.staleRemoteVersions[sessionID])
        XCTAssertEqual(store.threadMetadataSnapshot(sessionID)?.turns.last?.reply, "v2 reply")
        XCTAssertEqual(fetchCount, 2)
    }
}

@MainActor
private final class CountingReceiptBackend: BrowserAskBackend {
    let base: TestBrowserAskBackend
    private(set) var receiptFetchCount = 0

    init(base: TestBrowserAskBackend) { self.base = base }

    func providers() async -> [BrowserAskProvider] { await base.providers() }
    func providerCatalog() async -> (providers: [BrowserAskProvider], defaultProviderID: String?) {
        await base.providerCatalog()
    }
    func run(_ request: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> { base.run(request) }
    func stop(threadID: UUID, turnID: UUID, remoteSessionID: UUID?, hostDeviceID: UUID?) async {
        await base.stop(
            threadID: threadID, turnID: turnID, remoteSessionID: remoteSessionID, hostDeviceID: hostDeviceID)
    }
    func answer(approvalID: UUID, allowed: Bool, always: Bool, hostDeviceID: UUID?) async -> Bool {
        await base.answer(approvalID: approvalID, allowed: allowed, always: always, hostDeviceID: hostDeviceID)
    }
    func chats(on hostDeviceID: UUID) async throws -> BrowserAskHostedChats { try await base.chats(on: hostDeviceID) }
    func turns(of sessionID: UUID, on hostDeviceID: UUID) async throws -> [BrowserAskTurn] {
        try await base.turns(of: sessionID, on: hostDeviceID)
    }
    func memoryReceipts(sessionID: UUID, hostDeviceID: UUID) async -> [UUID: [BrowserAskMemoryReceipt]]? {
        receiptFetchCount += 1
        return await base.memoryReceipts(sessionID: sessionID, hostDeviceID: hostDeviceID)
    }
    func shutdown() async { await base.shutdown() }
    func listenForOffers(_ listener: @escaping @MainActor (UUID, HarnessOffer) -> Void) {
        base.listenForOffers(listener)
    }
}
