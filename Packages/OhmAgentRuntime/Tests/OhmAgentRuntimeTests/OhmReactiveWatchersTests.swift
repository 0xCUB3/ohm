import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("OhmReactiveWatchers")
struct OhmReactiveWatchersTests {
    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-watchers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitForEvent(
        timeoutSeconds: TimeInterval = 5,
        predicate: @escaping @Sendable () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    private func makeSnapshot(
        state: OhmPRState = .open,
        mergeStateStatus: String? = "CLEAN",
        checks: [OhmPRCheckRun] = [],
        reviews: [OhmPRReview] = [],
        comments: [OhmPRComment] = []
    ) -> OhmPRSnapshot {
        OhmPRSnapshot(
            state: state,
            mergeStateStatus: mergeStateStatus,
            statusCheckRollup: checks,
            reviews: reviews,
            comments: comments
        )
    }

    // MARK: - Process Watcher Tests

    @Test("kqueue EVFILT_PROC reports exit code 0 with bounded log tail and exit code 7")
    func processWatcherReportsExitCodesAndLogTail() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("job.log")
        let captured = Mutex<[OhmWatchedJobEvent]>([])
        let watcher = OhmProcessWatcher { event in
            captured.withLock { $0.append(event) }
        }
        defer { watcher.stop() }

        let threadID = UUID()
        let procZero = Process()
        procZero.executableURL = URL(fileURLWithPath: "/bin/sh")
        procZero.arguments = ["-c", "echo hi > '\(logURL.path)'; sleep 0.05; exit 0"]
        try procZero.run()

        let procSeven = Process()
        procSeven.executableURL = URL(fileURLWithPath: "/bin/sh")
        procSeven.arguments = ["-c", "exit 7"]
        try procSeven.run()

        let jobZero = OhmWatchedJob(
            threadID: threadID,
            pid: procZero.processIdentifier,
            label: "ok",
            logFilePath: logURL.path,
            awaited: true
        )
        let jobSeven = OhmWatchedJob(
            threadID: threadID,
            pid: procSeven.processIdentifier,
            label: "fail",
            awaited: false
        )

        watcher.watch(jobZero)
        watcher.watch(jobSeven)
        #expect(watcher.pendingJobs(forThread: threadID).count == 2)
        #expect(watcher.holdsCompletion(forThread: threadID))
        #expect(!watcher.hasArmedTimer)

        let gotBoth = await waitForEvent {
            captured.withLock { $0.count == 2 }
        }
        #expect(gotBoth)

        let events = captured.withLock { $0 }
        let zeroEvent = try #require(events.first { $0.job.id == jobZero.id })
        let sevenEvent = try #require(events.first { $0.job.id == jobSeven.id })

        if case .completed(_, let exitCode, let logTail, _) = zeroEvent {
            #expect(exitCode == 0)
            #expect(logTail?.trimmingCharacters(in: .whitespacesAndNewlines) == "hi")
        } else {
            Issue.record("Expected completed event for exit 0")
        }

        if case .completed(_, let exitCode, _, _) = sevenEvent {
            #expect(exitCode == 7)
        } else {
            Issue.record("Expected completed event for exit 7")
        }

        #expect(watcher.pendingJobs(forThread: threadID).isEmpty)
        #expect(!watcher.holdsCompletion(forThread: threadID))

        procZero.waitUntilExit()
        procSeven.waitUntilExit()
    }

    @Test("Already exited process fires immediately with already exited note")
    func processWatcherHandlesAlreadyExitedPID() async throws {
        let captured = Mutex<[OhmWatchedJobEvent]>([])
        let watcher = OhmProcessWatcher { event in
            captured.withLock { $0.append(event) }
        }
        defer { watcher.stop() }

        let job = OhmWatchedJob(threadID: UUID(), pid: 999_999, label: "gone", awaited: false)
        #expect(!job.holdsCompletion)
        watcher.watch(job)

        let events = captured.withLock { $0 }
        #expect(events.count == 1)
        if case .completed(_, let exitCode, _, let note) = events[0] {
            #expect(exitCode == nil)
            #expect(note == "already exited")
        } else {
            Issue.record("Expected completed event for already exited PID")
        }
        #expect(watcher.activeJobCount == 0)
    }

    @Test("Timeout fires once and unwatch cancels timer cleanly")
    func processWatcherTimeoutAndUnwatch() async throws {
        let captured = Mutex<[OhmWatchedJobEvent]>([])
        let watcher = OhmProcessWatcher { event in
            captured.withLock { $0.append(event) }
        }
        defer { watcher.stop() }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 5"]
        try proc.run()
        defer {
            if proc.isRunning { proc.terminate() }
            proc.waitUntilExit()
        }

        let threadID = UUID()
        let cancelledJob = OhmWatchedJob(
            threadID: threadID,
            pid: proc.processIdentifier,
            label: "cancelled",
            awaited: true,
            timeoutSeconds: 10
        )
        watcher.watch(cancelledJob)
        #expect(watcher.hasArmedTimer)
        #expect(watcher.unwatch(id: cancelledJob.id))
        #expect(!watcher.hasArmedTimer)
        #expect(!watcher.holdsCompletion(forThread: threadID))

        let timedJob = OhmWatchedJob(
            threadID: threadID,
            pid: proc.processIdentifier,
            label: "slow",
            awaited: true,
            timeoutSeconds: 0.08
        )
        watcher.watch(timedJob)
        #expect(watcher.hasArmedTimer)

        let gotTimeout = await waitForEvent {
            captured.withLock { $0.count == 1 }
        }
        #expect(gotTimeout)
        #expect(!watcher.hasArmedTimer)

        let events = captured.withLock { $0 }
        if case .timedOut(let job, _) = events[0] {
            #expect(job.id == timedJob.id)
        } else {
            Issue.record("Expected timedOut event")
        }
    }

    // MARK: - PR Watcher Tests

    @Test("PR watcher stays idle when empty, adjusts cadence, persists 0600, and removes file on empty")
    func prWatcherIdleCadenceAndPersistence() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("Ask/pr-watches.json")
        let nextSnapshot = Mutex<OhmPRSnapshot>(
            makeSnapshot(checks: [OhmPRCheckRun(name: "ci", status: "IN_PROGRESS")])
        )
        let events = Mutex<[OhmPRWatchEvent]>([])
        let watcher = OhmPullRequestWatcher(
            storeURL: storeURL,
            runner: { _, _ in nextSnapshot.withLock { $0 } },
            onEvent: { event in events.withLock { $0.append(event) } }
        )
        defer { watcher.stop() }

        watcher.loadIfNeeded()
        #expect(!watcher.hasArmedTimer)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))

        let watch = watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 42)
        #expect(watcher.hasArmedTimer)
        #expect(watcher.armedInterval == OhmPullRequestWatcher.idlePollInterval)
        #expect(FileManager.default.fileExists(atPath: storeURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: storeURL.path)
        let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(posix == 0o600)

        // Baseline poll sets checksPending -> cadence tightens to 30s without waking.
        await watcher.pollNow()
        #expect(watcher.armedInterval == OhmPullRequestWatcher.pendingPollInterval)
        #expect(events.withLock { $0.isEmpty })

        // Identical snapshot produces 0 wakeups.
        await watcher.pollNow()
        #expect(events.withLock { $0.isEmpty })

        // Reload in a fresh watcher preserves watch state.
        let reloaded = OhmPullRequestWatcher(
            storeURL: storeURL,
            runner: { _, _ in nextSnapshot.withLock { $0 } },
            onEvent: { _ in }
        )
        defer { reloaded.stop() }
        reloaded.loadIfNeeded()
        #expect(reloaded.activeWatchCount == 1)
        #expect(reloaded.watches()[0].id == watch.id)

        // Removing last watch disarms timer and deletes file.
        #expect(watcher.unwatch(id: watch.id))
        #expect(!watcher.hasArmedTimer)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
    }

    @Test("PR watcher emits checks-failed, checks-passed, conflicting, and merged bullets")
    func prWatcherTransitions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("pr-watches.json")
        let nextSnapshot = Mutex<OhmPRSnapshot>(
            makeSnapshot(checks: [OhmPRCheckRun(name: "test", status: "IN_PROGRESS")])
        )
        let events = Mutex<[OhmPRWatchEvent]>([])
        let watcher = OhmPullRequestWatcher(
            storeURL: storeURL,
            runner: { _, _ in nextSnapshot.withLock { $0 } },
            onEvent: { event in events.withLock { $0.append(event) } }
        )
        defer { watcher.stop() }

        watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 99, until: .merged)
        await watcher.pollNow()

        nextSnapshot.withLock {
            $0 = makeSnapshot(checks: [OhmPRCheckRun(name: "test", status: "COMPLETED", conclusion: "FAILURE")])
        }
        await watcher.pollNow()

        nextSnapshot.withLock {
            $0 = makeSnapshot(
                mergeStateStatus: "DIRTY",
                checks: [OhmPRCheckRun(name: "test", status: "COMPLETED", conclusion: "SUCCESS")]
            )
        }
        await watcher.pollNow()

        nextSnapshot.withLock {
            $0 = makeSnapshot(state: .merged)
        }
        await watcher.pollNow()

        let emitted = events.withLock { $0 }
        #expect(emitted.count == 3)
        #expect(emitted[0].bullets == [.checksFailed])
        #expect(emitted[1].bullets == [.checksPassed, .conflicting])
        #expect(emitted[2].bullets == [.merged])
        #expect(emitted[2].stopped)
        #expect(watcher.activeWatchCount == 0)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
    }

    @Test("PR watcher suppresses noisy bot comments and enforces 10-comment-wake cap")
    func prWatcherBotNoiseAndCommentCap() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("pr-watches.json")
        let nextSnapshot = Mutex<OhmPRSnapshot>(makeSnapshot())
        let events = Mutex<[OhmPRWatchEvent]>([])
        let watcher = OhmPullRequestWatcher(
            storeURL: storeURL,
            runner: { _, _ in nextSnapshot.withLock { $0 } },
            onEvent: { event in events.withLock { $0.append(event) } }
        )
        defer { watcher.stop() }

        watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 7)
        await watcher.pollNow()

        let codexRunning = OhmPRComment(
            id: "c-codex",
            author: OhmPRAuthor(login: "chatgpt-codex-connector[bot]"),
            body: "<!-- codex:running --> Codex is reviewing your pull request."
        )
        let rabbitV1 = OhmPRComment(
            id: "c-rabbit-1",
            author: OhmPRAuthor(login: "coderabbitai[bot]"),
            body: "<!-- pre_merge_checks_walkthrough_start --> Pre-merge checks passed: 3/3.",
            updatedAt: "2026-12-24T10:00:00Z"
        )
        let rabbitV2 = OhmPRComment(
            id: "c-rabbit-2",
            author: OhmPRAuthor(login: "coderabbitai[bot]"),
            body: "<!-- updated --> Pre-merge checks passed: 3/3.",
            updatedAt: "2026-12-24T10:05:00Z"
        )

        // Codex running marker produces 0 wakes.
        nextSnapshot.withLock { $0 = makeSnapshot(comments: [codexRunning]) }
        await watcher.pollNow()
        #expect(events.withLock { $0.isEmpty })

        // First CodeRabbit digest wakes once; identical digest with new id/timestamp produces 0 wakes.
        nextSnapshot.withLock { $0 = makeSnapshot(comments: [codexRunning, rabbitV1]) }
        await watcher.pollNow()
        #expect(events.withLock { $0.count == 1 })

        nextSnapshot.withLock { $0 = makeSnapshot(comments: [codexRunning, rabbitV2]) }
        await watcher.pollNow()
        #expect(events.withLock { $0.count == 1 })

        // 9 more distinct human comment wakes reach the 10-comment-only cap and stop the watch.
        var comments = [codexRunning, rabbitV2]
        for index in 2...10 {
            comments.append(
                OhmPRComment(id: "h-\(index)", author: OhmPRAuthor(login: "alice"), body: "Note \(index)")
            )
            let current = comments
            nextSnapshot.withLock { $0 = makeSnapshot(comments: current) }
            await watcher.pollNow()
        }

        let emitted = events.withLock { $0 }
        #expect(emitted.count == OhmPullRequestWatcher.maxCommentOnlyWakes)
        #expect(emitted.last?.bullets == [.exhausted])
        #expect(emitted.last?.stopped == true)
        #expect(watcher.activeWatchCount == 0)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
    }

    @Test("PR watcher stops after 8 consecutive read failures")
    func prWatcherFailureCap() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("pr-watches.json")
        let events = Mutex<[OhmPRWatchEvent]>([])
        let watcher = OhmPullRequestWatcher(
            storeURL: storeURL,
            runner: { _, _ in throw OhmPullRequestWatcher.WatchError.timedOut },
            onEvent: { event in events.withLock { $0.append(event) } }
        )
        defer { watcher.stop() }

        watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 5)
        for _ in 1..<OhmPullRequestWatcher.maxConsecutiveFailures {
            await watcher.pollNow()
            #expect(events.withLock { $0.isEmpty })
            #expect(watcher.activeWatchCount == 1)
        }

        await watcher.pollNow()
        let emitted = events.withLock { $0 }
        #expect(emitted.count == 1)
        #expect(emitted[0].bullets == [.exhausted])
        #expect(emitted[0].stopped)
        #expect(watcher.activeWatchCount == 0)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
    }
}
