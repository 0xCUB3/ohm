import Foundation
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
}

@MainActor
private final class LazyArchiveStubBackend: BrowserAskBackend {
    private let ready: Bool
    private var runWaiters: [CheckedContinuation<Void, Never>] = []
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

    func run(_: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        AsyncStream { _ in
            self.runCount += 1
            if let waiter = self.runWaiters.first {
                self.runWaiters.removeFirst()
                self.consumedRuns = self.runCount
                waiter.resume()
            }
        }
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
