import Darwin
import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

extension Process {
    /// Unlike `waitUntilExit()`, never waits on a run loop, which may have missed the exit once a test has awaited.
    fileprivate func waitForExit() { while isRunning { usleep(2_000) } }
}

@Suite("OhmReactiveWatchers")
struct OhmReactiveWatchersTests {
    // MARK: - Helpers

    private func withTempDir(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-watchers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(dir)
    }

    private func withProcessWatcher(
        _ body: (OhmProcessWatcher, EventLog<OhmWatchedJobEvent>) async throws -> Void
    ) async throws {
        let captured = EventLog<OhmWatchedJobEvent>()
        let watcher = OhmProcessWatcher { event in captured.append(event) }
        defer { watcher.stop() }
        try await body(watcher, captured)
    }

    private func withPRWatcher(
        file: String = "pr-watches.json",
        runner: @escaping @Sendable (String, Int) async throws -> OhmPRSnapshot,
        _ body: (OhmPullRequestWatcher, EventLog<OhmPRWatchEvent>, URL) async throws -> Void
    ) async throws {
        try await withTempDir { dir in
            let storeURL = dir.appendingPathComponent(file)
            let events = EventLog<OhmPRWatchEvent>()
            let watcher = OhmPullRequestWatcher(
                storeURL: storeURL, runner: runner, onEvent: { event in events.append(event) })
            defer { watcher.stop() }
            try await body(watcher, events, storeURL)
        }
    }

    private func waitForEvent(timeoutSeconds: TimeInterval = 5, predicate: @escaping @Sendable () -> Bool) async -> Bool
    {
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
        comments: [OhmPRComment] = []
    ) -> OhmPRSnapshot {
        OhmPRSnapshot(
            state: state, mergeStateStatus: mergeStateStatus, statusCheckRollup: checks, reviews: [],
            comments: comments)
    }

    private func runShell(_ command: String) throws -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", command]
        try proc.run()
        return proc
    }

    // MARK: - Process Watcher Tests

    @Test("kqueue EVFILT_PROC reports exit code 0 with bounded log tail and exit code 7")
    func processWatcherReportsExitCodesAndLogTail() async throws {
        try await withTempDir { dir in
            try await withProcessWatcher { watcher, captured in
                let logURL = dir.appendingPathComponent("job.log")
                let threadID = UUID()
                let procZero = try runShell(
                    "echo 'hi Bearer sk-live1234567890abcdef' > '\(logURL.path)'; sleep 0.05; exit 0")
                let procSeven = try runShell("exit 7")
                defer {
                    procZero.waitForExit()
                    procSeven.waitForExit()
                }

                let jobZero = OhmWatchedJob(
                    threadID: threadID, pid: procZero.processIdentifier, label: "ok",
                    logFilePath: logURL.path, awaited: true, authorizedWorkspacePath: dir.path)
                let jobSeven = OhmWatchedJob(
                    threadID: threadID, pid: procSeven.processIdentifier, label: "fail", awaited: false)
                watcher.watch(jobZero)
                watcher.watch(jobSeven)
                #expect(watcher.pendingJobs(forThread: threadID).count == 2)
                #expect(watcher.holdsCompletion(forThread: threadID) && !watcher.hasArmedTimer)

                #expect(await waitForEvent { captured.items.count == 2 })
                let events = captured.items
                let zeroEvent = try #require(events.first { $0.job.id == jobZero.id })
                let sevenEvent = try #require(events.first { $0.job.id == jobSeven.id })

                if case .completed(_, let exitCode, let logTail, _) = zeroEvent {
                    let tail = try #require(logTail)
                    #expect(exitCode == 0 && tail.contains("hi") && tail.contains("<untrusted-job-output>"))
                    #expect(!tail.contains("sk-live1234567890abcdef"))
                } else {
                    Issue.record("Expected completed event for exit 0")
                }
                if case .completed(_, let exitCode, _, _) = sevenEvent {
                    #expect(exitCode == 7)
                } else {
                    Issue.record("Expected completed event for exit 7")
                }
                #expect(
                    watcher.pendingJobs(forThread: threadID).isEmpty && !watcher.holdsCompletion(forThread: threadID))
            }
        }
    }

    @Test("Already exited process fires immediately with already exited note")
    func processWatcherHandlesAlreadyExitedPID() async throws {
        try await withProcessWatcher { watcher, captured in
            let job = OhmWatchedJob(threadID: UUID(), pid: 999_999, label: "gone", awaited: false)
            #expect(!job.holdsCompletion)
            watcher.watch(job)
            let events = captured.items
            #expect(events.count == 1 && watcher.activeJobCount == 0)
            if case .completed(_, let exitCode, _, let note) = events[0] {
                #expect(exitCode == nil && note == "already exited")
            } else {
                Issue.record("Expected completed event for already exited PID")
            }
        }
    }

    @Test("Timeout fires once and unwatch cancels timer cleanly")
    func processWatcherTimeoutAndUnwatch() async throws {
        try await withProcessWatcher { watcher, captured in
            let proc = try runShell("sleep 5")
            defer {
                if proc.isRunning { proc.terminate() }
                proc.waitForExit()
            }
            let threadID = UUID()
            let cancelled = OhmWatchedJob(
                threadID: threadID, pid: proc.processIdentifier, label: "cancelled", awaited: true, timeoutSeconds: 10)
            watcher.watch(cancelled)
            #expect(watcher.hasArmedTimer && watcher.unwatch(id: cancelled.id))
            #expect(!watcher.hasArmedTimer && !watcher.holdsCompletion(forThread: threadID))

            let timed = OhmWatchedJob(
                threadID: threadID, pid: proc.processIdentifier, label: "slow", awaited: true, timeoutSeconds: 0.08)
            watcher.watch(timed)
            #expect(watcher.hasArmedTimer)
            #expect(await waitForEvent { captured.items.count == 1 })
            #expect(!watcher.hasArmedTimer)
            if case .timedOut(let job, _) = captured.items[0] {
                #expect(job.id == timed.id)
            } else {
                Issue.record("Expected timedOut event")
            }
        }
    }

    @Test("Watched jobs survive a restart, and one whose PID was reused counts as finished")
    func processWatcherResumesPersistedJobs() async throws {
        try await withTempDir { dir in
            let storeURL = dir.appendingPathComponent("Ask/process-watches.json")
            let logURL = dir.appendingPathComponent("job.log")
            try "all done".write(to: logURL, atomically: true, encoding: .utf8)
            let threadID = UUID()
            let alive = try runShell("sleep 30")
            let ended = try runShell("sleep 30")
            let reused = try runShell("sleep 30")
            let late = try runShell("sleep 30")
            let processes = [alive, ended, reused, late]
            defer {
                for process in processes {
                    if process.isRunning { process.terminate() }
                    process.waitForExit()
                }
            }
            func job(_ process: Process, _ label: String, timeout: TimeInterval? = nil) -> OhmWatchedJob {
                OhmWatchedJob(
                    threadID: threadID, pid: process.processIdentifier, label: label, logFilePath: logURL.path,
                    timeoutSeconds: timeout, authorizedWorkspacePath: dir.path)
            }

            let before = EventLog<OhmWatchedJobEvent>()
            let first = OhmProcessWatcher(storeURL: storeURL) { before.append($0) }
            #expect(first.loadIfNeeded().isEmpty && !FileManager.default.fileExists(atPath: storeURL.path))
            for watched in [
                job(alive, "alive", timeout: 600), job(ended, "ended"), job(reused, "reused"),
                job(late, "late", timeout: 60),
            ] { first.watch(watched) }
            let permissions = try FileManager.default.attributesOfItem(atPath: storeURL.path)[.posixPermissions]
            #expect((permissions as? NSNumber)?.intValue == 0o600)
            #expect(first.pendingJobs(forThread: threadID).allSatisfy { $0.processStartTimeSec != nil })
            first.stop()
            #expect(FileManager.default.fileExists(atPath: storeURL.path), "Quitting forgets no job.")

            // While Ohm is closed one job ends, and another's PID goes to a process that started at another time.
            ended.terminate()
            ended.waitForExit()
            var saved = try #require(
                JSONSerialization.jsonObject(with: Data(contentsOf: storeURL)) as? [[String: Any]])
            for index in saved.indices {
                var savedJob = try #require(saved[index]["job"] as? [String: Any])
                guard savedJob["label"] as? String == "reused" else { continue }
                savedJob["processStartTimeSec"] = 1
                saved[index]["job"] = savedJob
            }
            try JSONSerialization.data(withJSONObject: saved).write(to: storeURL)

            let after = EventLog<OhmWatchedJobEvent>()
            let second = OhmProcessWatcher(storeURL: storeURL, now: { Date().addingTimeInterval(120) }) {
                after.append($0)
            }
            defer { second.stop() }
            #expect(second.loadIfNeeded().count == 4)
            #expect(before.items.isEmpty && after.items.count == 3)
            #expect(second.pendingJobs(forThread: threadID).map(\.label) == ["alive"] && second.hasArmedTimer)
            for event in after.items {
                switch event {
                case .completed(let job, let exitCode, let logTail, let note):
                    #expect(["ended", "reused"].contains(job.label) && exitCode == nil)
                    #expect(note == "finished while Ohm was closed" && logTail?.contains("all done") == true)
                case .timedOut(let job, _): #expect(job.label == "late")
                }
            }

            // The job taken up again still reports its end, once, and leaves nothing behind.
            #expect(second.loadIfNeeded().isEmpty)
            alive.terminate()
            #expect(await waitForEvent { after.items.count == 4 })
            #expect(after.items.last?.job.label == "alive")
            #expect(!FileManager.default.fileExists(atPath: storeURL.path))
        }
    }

    @Test("Rejects unauthorized logFilePath outside workspace and validates PID safely")
    func processWatcherRejectsOutsideLogAndInvalidPID() async throws {
        try await withTempDir { ws in
            try await withTempDir { other in
                let secretLog = other.appendingPathComponent("secret.log")
                try "SECRET_DATA".write(to: secretLog, atomically: true, encoding: .utf8)
                for invalid in [0, -5, Int.max, Int(pid_t.max)] {
                    #expect(OhmWatchedJob.validatedPID(invalid) == nil)
                }
                #expect(OhmWatchedJob.validatedPID(1234) == 1234)

                try await withProcessWatcher { watcher, captured in
                    watcher.watch(
                        OhmWatchedJob(
                            threadID: UUID(), pid: 999_999, label: "escape", logFilePath: secretLog.path,
                            awaited: false, authorizedWorkspacePath: ws.path))
                    let events = captured.items
                    #expect(events.count == 1)
                    if case .completed(_, _, let logTail, let note) = events[0] {
                        #expect(logTail == nil && note == "log path outside workspace")
                    } else {
                        Issue.record("Expected completed event rejecting unauthorized log path")
                    }
                }
            }
        }
    }

    @Test("Rejects log read when workspace root directory is swapped or replaced with a symlink")
    func processWatcherRejectsSwappedWorkspaceRoot() async throws {
        try await withTempDir { parent in
            let ws = parent.appendingPathComponent("ws", isDirectory: true)
            let movedWS = parent.appendingPathComponent("ws-moved", isDirectory: true)
            let decoyWS = parent.appendingPathComponent("decoy", isDirectory: true)
            try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: decoyWS, withIntermediateDirectories: true)
            let logURL = ws.appendingPathComponent("job.log")
            let decoyLog = decoyWS.appendingPathComponent("job.log")
            try "SECRET_DECOY".write(to: decoyLog, atomically: true, encoding: .utf8)

            // Replace workspace root with a symlink to decoy directory.
            try await withProcessWatcher { watcher, captured in
                let proc = try runShell("sleep 0.15; exit 0")
                defer { proc.waitForExit() }
                watcher.watch(
                    OhmWatchedJob(
                        threadID: UUID(), pid: proc.processIdentifier, label: "symlink-swap",
                        logFilePath: logURL.path, awaited: true, authorizedWorkspacePath: ws.path))
                try FileManager.default.moveItem(at: ws, to: movedWS)
                try FileManager.default.createSymbolicLink(atPath: ws.path, withDestinationPath: decoyWS.path)
                #expect(await waitForEvent { captured.items.count == 1 })
                if case .completed(_, _, let logTail, let note) = captured.items[0] {
                    #expect(logTail == nil && (note?.contains("workspace root changed") == true))
                } else {
                    Issue.record("Expected completed event rejecting symlinked workspace root")
                }
            }

            // Replace workspace root with a brand-new real directory (different inode).
            try FileManager.default.removeItem(at: ws)
            try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
            let replacedLog = ws.appendingPathComponent("job.log")
            try await withProcessWatcher { watcher, captured in
                let proc = try runShell("sleep 0.15; exit 0")
                defer { proc.waitForExit() }
                watcher.watch(
                    OhmWatchedJob(
                        threadID: UUID(), pid: proc.processIdentifier, label: "dir-swap",
                        logFilePath: replacedLog.path, awaited: true, authorizedWorkspacePath: ws.path))
                try FileManager.default.removeItem(at: ws)
                try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
                try "NEW_DIR_SECRET".write(to: replacedLog, atomically: true, encoding: .utf8)
                #expect(await waitForEvent { captured.items.count == 1 })
                if case .completed(_, _, let logTail, let note) = captured.items[0] {
                    #expect(logTail == nil && (note?.contains("workspace root changed") == true))
                } else {
                    Issue.record("Expected completed event rejecting replaced workspace directory")
                }
            }
        }
    }

    @Test("Rejects intermediate symlink directory and parent traversal inside workspace")
    func processWatcherRejectsIntermediateSymlinkAndTraversal() async throws {
        try await withTempDir { parent in
            let ws = parent.appendingPathComponent("ws", isDirectory: true)
            let outside = parent.appendingPathComponent("outside", isDirectory: true)
            try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            let secret = outside.appendingPathComponent("secret.log")
            try "TOP_SECRET".write(to: secret, atomically: true, encoding: .utf8)
            let linkDir = ws.appendingPathComponent("linkdir")
            try FileManager.default.createSymbolicLink(atPath: linkDir.path, withDestinationPath: outside.path)

            try await withProcessWatcher { watcher, captured in
                watcher.watch(
                    OhmWatchedJob(
                        threadID: UUID(), pid: 999_999, label: "mid-symlink",
                        logFilePath: linkDir.appendingPathComponent("secret.log").path,
                        awaited: false, authorizedWorkspacePath: ws.path))
                watcher.watch(
                    OhmWatchedJob(
                        threadID: UUID(), pid: 999_999, label: "dotdot",
                        logFilePath: ws.path + "/../outside/secret.log",
                        awaited: false, authorizedWorkspacePath: ws.path))
                let events = captured.items
                #expect(events.count == 2)
                for event in events {
                    if case .completed(_, _, let logTail, let note) = event {
                        #expect(logTail == nil && note == "log path outside workspace")
                    } else {
                        Issue.record("Expected completed event rejecting escape path")
                    }
                }
            }
        }
    }

    @Test("AgentWorktreeManager refuses parent repo climb and removes cancelled worktrees cleanly")
    func worktreeManagerBoundsAndCleanup() async throws {
        try await withTempDir { root in
            let repo = root.appendingPathComponent("repo", isDirectory: true)
            let subdir = repo.appendingPathComponent("subdir", isDirectory: true)
            let worktreesRoot = root.appendingPathComponent("worktrees", isDirectory: true)
            try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
            let git = Git(repo.path)
            _ = try await git.runAsync(["init"])
            _ = try await git.runAsync(["config", "user.email", "test@example.com"])
            _ = try await git.runAsync(["config", "user.name", "Test"])
            try "hello".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            _ = try await git.runAsync(["add", "."])
            _ = try await git.runAsync(["commit", "-m", "init"])

            do {
                _ = try await AgentWorktreeManager.createWorktree(
                    repoPath: subdir.path, taskID: UUID(), title: "escape", root: worktreesRoot)
                Issue.record("Expected createWorktree to reject climbing above authorized workspace")
            } catch AgentDelegationError.worktreeFailed(let message) {
                #expect(message.contains("outside the authorized workspace"))
            }

            let created = try await AgentWorktreeManager.createWorktree(
                repoPath: repo.path, taskID: UUID(), title: "cleanup", root: worktreesRoot)
            #expect(FileManager.default.fileExists(atPath: created.path))
            await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repo.path, branch: created.branch)
            #expect(!FileManager.default.fileExists(atPath: created.path))
            let branches = try await git.runAsync(["branch", "--list", created.branch])
            #expect(branches.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test("Process watcher says when its jobs change, a finished one only after its event")
    func processWatcherReportsChanges() async throws {
        let threadID = UUID()
        let log = EventLog<String>()
        let watcher = OhmProcessWatcher { _ in log.append("event") }
        defer { watcher.stop() }
        watcher.setChangeHandler { [weak watcher] in log.append("\(watcher?.activeJobCount ?? -1) left") }
        let long = try runShell("sleep 30")
        let short = try runShell("sleep 30")
        defer {
            for process in [long, short] where process.isRunning { process.terminate() }
        }
        let job = OhmWatchedJob(threadID: threadID, pid: long.processIdentifier, label: "long")
        watcher.watch(job)
        watcher.watch(OhmWatchedJob(threadID: threadID, pid: short.processIdentifier, label: "short"))
        short.terminate()
        #expect(await waitForEvent { log.items.count == 4 })
        #expect(watcher.unwatch(id: job.id) && !watcher.unwatch(id: job.id))
        #expect(watcher.unwatchAll(forThread: threadID) == 0)
        #expect(log.items == ["1 left", "2 left", "event", "1 left", "0 left"])
    }

    // MARK: - PR Watcher Tests

    @Test("PR watcher says when its watches change, and not for a poll that keeps them")
    func prWatcherReportsChanges() async throws {
        let nextSnapshot = Mutex(makeSnapshot(checks: [OhmPRCheckRun(name: "ci", status: "IN_PROGRESS")]))
        try await withPRWatcher(
            runner: { _, _ in nextSnapshot.withLock { $0 } },
            { watcher, events, storeURL in
                let counts = EventLog<Int>()
                watcher.setChangeHandler { [weak watcher] in counts.append(watcher?.activeWatchCount ?? -1) }
                let threadID = UUID()
                watcher.watch(threadID: threadID, repository: "ohm/ohm", prNumber: 1, prime: false)
                let second = watcher.watch(threadID: threadID, repository: "ohm/ohm", prNumber: 2, prime: false)
                await watcher.pollNow()
                #expect(counts.items == [1, 2])

                let reloaded = OhmPullRequestWatcher(
                    storeURL: storeURL, runner: { _, _ in nextSnapshot.withLock { $0 } }, onEvent: { _ in })
                defer { reloaded.stop() }
                let restored = EventLog<Int>()
                reloaded.setChangeHandler { [weak reloaded] in restored.append(reloaded?.activeWatchCount ?? -1) }
                reloaded.loadIfNeeded()
                reloaded.loadIfNeeded()
                #expect(restored.items == [2])

                watcher.unwatch(id: second.id)
                nextSnapshot.withLock { $0 = makeSnapshot(state: .merged) }
                await watcher.pollNow()
                #expect(events.items.last?.stopped == true && counts.items == [1, 2, 1, 0])
            })
    }

    @Test("PR watcher primes immediately and wakes on already-completed terminal checks")
    func prWatcherPrimesTerminalChecks() async throws {
        let done = makeSnapshot(checks: [OhmPRCheckRun(name: "ci", status: "COMPLETED", conclusion: "SUCCESS")])
        try await withPRWatcher(
            runner: { _, _ in done },
            { watcher, events, _ in
                watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 101, until: .checksAndReviews)
                #expect(await waitForEvent { !events.items.isEmpty })
                #expect(events.items[0].bullets == [.checksPassed])
            })
    }

    @Test("PR watcher stays idle when empty, adjusts cadence, persists 0600, and removes file on empty")
    func prWatcherIdleCadenceAndPersistence() async throws {
        let nextSnapshot = Mutex(makeSnapshot(checks: [OhmPRCheckRun(name: "ci", status: "IN_PROGRESS")]))
        try await withPRWatcher(
            file: "Ask/pr-watches.json", runner: { _, _ in nextSnapshot.withLock { $0 } },
            { watcher, events, storeURL in
                watcher.loadIfNeeded()
                #expect(!watcher.hasArmedTimer && !FileManager.default.fileExists(atPath: storeURL.path))

                let watch = watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 42, prime: false)
                #expect(watcher.hasArmedTimer && watcher.armedInterval == OhmPullRequestWatcher.idlePollInterval)
                let attrs = try FileManager.default.attributesOfItem(atPath: storeURL.path)
                #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

                await watcher.pollNow()
                #expect(watcher.armedInterval == OhmPullRequestWatcher.pendingPollInterval)
                await watcher.pollNow()
                #expect(events.items.isEmpty)

                let reloaded = OhmPullRequestWatcher(
                    storeURL: storeURL, runner: { _, _ in nextSnapshot.withLock { $0 } }, onEvent: { _ in })
                defer { reloaded.stop() }
                reloaded.loadIfNeeded()
                #expect(reloaded.activeWatchCount == 1 && reloaded.watches()[0].id == watch.id)

                #expect(watcher.unwatch(id: watch.id) && !watcher.hasArmedTimer)
                #expect(!FileManager.default.fileExists(atPath: storeURL.path))
            })
    }

    @Test("PR watcher emits checks-failed, checks-passed, conflicting, and merged bullets")
    func prWatcherTransitions() async throws {
        let nextSnapshot = Mutex(makeSnapshot(checks: [OhmPRCheckRun(name: "test", status: "IN_PROGRESS")]))
        try await withPRWatcher(
            runner: { _, _ in nextSnapshot.withLock { $0 } },
            { watcher, events, storeURL in
                watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 99, until: .merged, prime: false)
                await watcher.pollNow()
                for snap in [
                    makeSnapshot(checks: [OhmPRCheckRun(name: "test", status: "COMPLETED", conclusion: "FAILURE")]),
                    makeSnapshot(
                        mergeStateStatus: "DIRTY",
                        checks: [OhmPRCheckRun(name: "test", status: "COMPLETED", conclusion: "SUCCESS")]),
                    makeSnapshot(state: .merged),
                ] {
                    nextSnapshot.withLock { $0 = snap }
                    await watcher.pollNow()
                }
                let emitted = events.items
                #expect(emitted.count == 3)
                #expect(emitted[0].bullets == [.checksFailed])
                #expect(emitted[1].bullets == [.checksPassed, .conflicting])
                #expect(emitted[2].bullets == [.merged] && emitted[2].stopped)
                #expect(watcher.activeWatchCount == 0 && !FileManager.default.fileExists(atPath: storeURL.path))
            })
    }

    @Test("PR watcher suppresses noisy bot comments and enforces 10-comment-wake cap")
    func prWatcherBotNoiseAndCommentCap() async throws {
        let nextSnapshot = Mutex(makeSnapshot())
        try await withPRWatcher(
            runner: { _, _ in nextSnapshot.withLock { $0 } },
            { watcher, events, storeURL in
                watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 7, prime: false)
                await watcher.pollNow()

                let codex = OhmPRComment(
                    id: "c-codex", author: OhmPRAuthor(login: "chatgpt-codex-connector[bot]"),
                    body: "<!-- codex:running --> Codex is reviewing your pull request.")
                let rabbitV1 = OhmPRComment(
                    id: "c-rabbit-1", author: OhmPRAuthor(login: "coderabbitai[bot]"),
                    body: "<!-- pre_merge_checks_walkthrough_start --> Pre-merge checks passed: 3/3.",
                    updatedAt: "2026-12-24T10:00:00Z")
                let rabbitV2 = OhmPRComment(
                    id: "c-rabbit-2", author: OhmPRAuthor(login: "coderabbitai[bot]"),
                    body: "<!-- updated --> Pre-merge checks passed: 3/3.", updatedAt: "2026-12-24T10:05:00Z")

                nextSnapshot.withLock { $0 = makeSnapshot(comments: [codex]) }
                await watcher.pollNow()
                #expect(events.items.isEmpty)

                nextSnapshot.withLock { $0 = makeSnapshot(comments: [codex, rabbitV1]) }
                await watcher.pollNow()
                #expect(events.items.count == 1)

                nextSnapshot.withLock { $0 = makeSnapshot(comments: [codex, rabbitV2]) }
                await watcher.pollNow()
                #expect(events.items.count == 1)

                var comments = [codex, rabbitV2]
                for index in 2...10 {
                    comments.append(
                        OhmPRComment(id: "h-\(index)", author: OhmPRAuthor(login: "alice"), body: "Note \(index)"))
                    let current = comments
                    nextSnapshot.withLock { $0 = makeSnapshot(comments: current) }
                    await watcher.pollNow()
                }
                let emitted = events.items
                #expect(emitted.count == OhmPullRequestWatcher.maxCommentOnlyWakes)
                #expect(emitted.last?.bullets == [.exhausted] && emitted.last?.stopped == true)
                #expect(watcher.activeWatchCount == 0 && !FileManager.default.fileExists(atPath: storeURL.path))
            })
    }

    @Test("PR watcher stops after 8 consecutive read failures")
    func prWatcherFailureCap() async throws {
        try await withPRWatcher(
            runner: { _, _ in throw OhmPullRequestWatcher.WatchError.timedOut },
            { watcher, events, storeURL in
                watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 5, prime: false)
                for _ in 1..<OhmPullRequestWatcher.maxConsecutiveFailures {
                    await watcher.pollNow()
                    #expect(events.items.isEmpty && watcher.activeWatchCount == 1)
                }
                await watcher.pollNow()
                let emitted = events.items
                #expect(emitted.count == 1 && emitted[0].bullets == [.exhausted] && emitted[0].stopped)
                #expect(watcher.activeWatchCount == 0 && !FileManager.default.fileExists(atPath: storeURL.path))
            })
    }

    @Test("PR watcher wakes on mixed failed+pending checks and when pending sibling finishes")
    func prWatcherMixedFailedAndPendingChecks() async throws {
        let failCheck = OhmPRCheckRun(name: "lint", status: "COMPLETED", conclusion: "FAILURE")
        let pendingSibling = OhmPRCheckRun(name: "build", status: "IN_PROGRESS")
        let passedSibling = OhmPRCheckRun(name: "build", status: "COMPLETED", conclusion: "SUCCESS")
        let nextSnapshot = Mutex(makeSnapshot(checks: [failCheck, pendingSibling]))

        try await withPRWatcher(
            runner: { _, _ in nextSnapshot.withLock { $0 } },
            { watcher, events, _ in
                watcher.watch(
                    threadID: UUID(), repository: "ohm/ohm", prNumber: 202, until: .checksAndReviews, prime: false)
                await watcher.pollNow()
                #expect(events.items.count == 1 && events.items[0].bullets == [.checksFailed])

                nextSnapshot.withLock { $0 = makeSnapshot(checks: [failCheck, passedSibling]) }
                await watcher.pollNow()
                #expect(events.items.count == 2 && events.items[1].bullets == [.checksFailed])
            })

        let mergedSnapshot = Mutex(makeSnapshot(checks: [failCheck, pendingSibling]))
        try await withPRWatcher(
            file: "pr-watches-merged.json",
            runner: { _, _ in mergedSnapshot.withLock { $0 } },
            { watcher, events, _ in
                watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 203, until: .merged, prime: false)
                await watcher.pollNow()
                #expect(events.items.isEmpty)

                mergedSnapshot.withLock { $0 = makeSnapshot(checks: [failCheck, passedSibling]) }
                await watcher.pollNow()
                #expect(events.items.count == 1 && events.items[0].bullets == [.checksFailed])
            })
    }

    @Test("PR watcher polls concurrently with bounded parallelism and coalesces re-polls")
    func prWatcherParallelPollingAndRepollCoalescing() async throws {
        struct Metrics {
            var active = 0
            var peak = 0
            var calls = 0
        }
        let metrics = Mutex(Metrics())
        try await withPRWatcher(
            runner: { _, _ in
                metrics.withLock { m in
                    m.active += 1
                    m.calls += 1
                    m.peak = max(m.peak, m.active)
                }
                try? await Task.sleep(for: .milliseconds(60))
                metrics.withLock { $0.active -= 1 }
                return makeSnapshot()
            },
            { watcher, _, _ in
                let threadID = UUID()
                for pr in 1...10 {
                    watcher.watch(
                        threadID: threadID, repository: "ohm/ohm", prNumber: pr, until: .merged, prime: false)
                }
                async let first: Void = watcher.pollNow()
                try? await Task.sleep(for: .milliseconds(20))
                await watcher.pollNow()
                await watcher.pollNow()
                await first
                let recorded = metrics.withLock { $0 }
                #expect(recorded.peak > 1 && recorded.peak <= 4)
                // 10 initial + 1 coalesced pass (20 total, not 30).
                #expect(recorded.calls == 20)
            })
    }

    @Test("watch_job passes bound workspace path and rejects symlink escape via fd check")
    func watchJobAuthorizesBoundWorkspaceLog() async throws {
        try await withTempDir { home in
            try await withTempDir { outside in
                let ws = home.appendingPathComponent("repo", isDirectory: true)
                try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
                let logURL = ws.appendingPathComponent("build.log")
                let secretURL = outside.appendingPathComponent("secret.log")
                try "SECRET".write(to: secretURL, atomically: true, encoding: .utf8)
                let linkURL = ws.appendingPathComponent("escape.log")
                try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: secretURL.path)

                let workspace = OhmWorkspaceService(
                    projectsRoot: home.appendingPathComponent("Ohm/Workspaces", isDirectory: true),
                    searchRoots: [home], approvalStore: InMemoryWorkspaceApprovalStore(), homeDirectory: home)
                let approved = try #require(await workspace.approveUserSelectedFolder(ws.path))
                #expect(await workspace.setPreboundWorkspace(approved) != nil)

                let captured = EventLog<OhmWatchedJobEvent>()
                let processWatcher = OhmProcessWatcher { event in captured.append(event) }
                defer { processWatcher.stop() }
                let dispatcher = AgentToolDispatcher(artifactsDirectory: ws, workspaceService: workspace)
                await dispatcher.setReactiveWatcherProviders(
                    threadID: UUID(), processWatcher: { processWatcher }, pullRequestWatcher: nil)

                let proc = try runShell("echo 'workspace ok' > '\(logURL.path)'; sleep 0.05; exit 0")
                defer { proc.waitForExit() }
                let res = await dispatcher.dispatch(
                    AgentToolCall(
                        name: "watch_job",
                        argumentsJSON:
                            #"{"action":"watch","pid":\#(proc.processIdentifier),"label":"ws-build","logFilePath":"\#(logURL.path)"}"#
                    ))
                #expect(!res.isError)
                #expect(await waitForEvent { captured.items.count == 1 })
                let event = try #require(captured.items.first)
                if case .completed(_, let exitCode, let logTail, _) = event {
                    #expect(exitCode == 0 && (logTail?.contains("workspace ok") == true))
                } else {
                    Issue.record("Expected completed event with workspace log tail")
                }

                let escapeRes = await dispatcher.dispatch(
                    AgentToolCall(
                        name: "watch_job",
                        argumentsJSON:
                            #"{"action":"watch","pid":999999,"label":"escape","logFilePath":"\#(linkURL.path)"}"#))
                #expect(escapeRes.isError)
            }
        }
    }

    @Test("Enforces Look-mode guards, schedule_task fail-closed ownership, and device numeric bounds")
    func runtimePolicyAndNumericGuards() async throws {
        try await withTempDir { dir in
            let store = OhmScheduledTaskStore(storeURL: dir.appendingPathComponent("schedules.json"))
            let dispatcher = AgentToolDispatcher(artifactsDirectory: dir, scheduledTaskStore: store)
            let lookCtx = AgentPolicyContext(trustDialMode: .look)

            // P0 #1: schedule_task fails closed when watcherThreadID is nil.
            let unthreaded = await dispatcher.dispatch(
                AgentToolCall(
                    name: "schedule_task",
                    argumentsJSON:
                        #"{"action":"create","title":"Check","prompt":"ping","scheduleType":"interval","everySeconds":60}"#
                ))
            #expect(unthreaded.isError)

            // P1 #17: delegate_task worktree isolation blocked in Look mode.
            let worktree = await dispatcher.dispatch(
                AgentToolCall(
                    name: "delegate_task",
                    argumentsJSON: #"{"task":"review","isolation":"worktree"}"#),
                context: lookCtx)
            #expect(worktree.isError)

            // P1 #24: tool_search in Look mode hides act-only tools.
            let lookSearch = await dispatcher.dispatch(
                AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"*"}"#), context: lookCtx)
            for forbidden in ["workspace_write", "browser_act", "device_act", "schedule_task", "request_secret"] {
                #expect(!lookSearch.contentJSON.contains("\"\(forbidden)\""))
            }

            // Numeric crash guards on device_act.
            for badArgs in [
                #"{"deviceId":"X","action":"tap","x":"NaN","y":1}"#,
                #"{"deviceId":"X","action":"tap","x":"Infinity","y":1}"#,
                #"{"deviceId":"X","action":"tap","x":200000,"y":1}"#,
                #"{"deviceId":"X","action":"tap","x":-20000,"y":1}"#,
                #"{"deviceId":"X","action":"longPress","x":10,"y":10,"durationMs":-1}"#,
                #"{"deviceId":"X","action":"swipe","x":1,"y":1,"x2":2,"y2":2,"durationMs":99999}"#,
            ] {
                let res = await dispatcher.dispatch(AgentToolCall(name: "device_act", argumentsJSON: badArgs))
                #expect(res.isError)
            }
        }
    }

    // MARK: - Tool Wiring & Compact Catalog Tests

    @Test("Reactive watcher tools, lifecycle tools, tool_search, and compact tools/list work end-to-end")
    func toolWiringAndCompactCatalog() async throws {
        try await withTempDir { dir in
            let threadID = UUID()
            let processWatcher = OhmProcessWatcher { _ in }
            defer { processWatcher.stop() }
            let prWatcher = OhmPullRequestWatcher(
                storeURL: dir.appendingPathComponent("pr-watches.json"), runner: { _, _ in makeSnapshot() },
                onEvent: { _ in })
            defer { prWatcher.stop() }

            let lifecycle = StubLifecycleHost()
            let dispatcher = AgentToolDispatcher(artifactsDirectory: dir)
            await dispatcher.setOrchestrationHost(lifecycle)
            await dispatcher.setReactiveWatcherProviders(
                threadID: threadID, processWatcher: { processWatcher }, pullRequestWatcher: { prWatcher })

            let coreWatchers = ["watch_job", "watch_pull_request", "schedule_task"]
            let secondary = ["thread_fork", "thread_merge_back", "worktree_handoff"]
            for tool in coreWatchers {
                #expect(AgentToolCatalog.coreToolNames.contains(tool))
                #expect(AgentToolCatalog.askMCPToolNames.contains(tool))
                #expect(!AgentToolCatalog.mcpToolNames.contains(tool))
            }
            for tool in secondary {
                #expect(!AgentToolCatalog.coreToolNames.contains(tool))
                #expect(AgentToolCatalog.askMCPToolNames.contains(tool))
                #expect(!AgentToolCatalog.mcpToolNames.contains(tool))
            }
            for (query, expected) in [
                ("watch", "watch_job"), ("pr", "watch_pull_request"), ("job", "watch_job"),
                ("background", "watch_job"), ("fork", "thread_fork"), ("merge", "thread_merge_back"),
                ("worktree", "worktree_handoff"),
            ] {
                let res = await dispatcher.dispatch(
                    AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"\#(query)"}"#))
                #expect(!res.isError && res.contentJSON.contains("\"\(expected)\""))
            }

            let privateCtx = AgentPolicyContext(isPrivateSpace: true)
            let privateSearch = await dispatcher.dispatch(
                AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"*"}"#), context: privateCtx)
            for tool in coreWatchers + secondary { #expect(!privateSearch.contentJSON.contains("\"\(tool)\"")) }
            #expect(
                await dispatcher.dispatch(
                    AgentToolCall(name: "watch_job", argumentsJSON: #"{"action":"list"}"#), context: privateCtx
                ).isError)

            let proc = try runShell("sleep 5")
            defer {
                if proc.isRunning { proc.terminate() }
                proc.waitForExit()
            }
            let watchRes = await dispatcher.dispatch(
                AgentToolCall(
                    name: "watch_job",
                    argumentsJSON: #"{"action":"watch","pid":\#(proc.processIdentifier),"label":"build"}"#))
            let jobID = try #require(OhmJSON.parseObject(watchRes.contentJSON)?["id"] as? String)
            #expect(!watchRes.isError)
            #expect(processWatcher.pendingJobs(forThread: threadID).map(\.id.uuidString) == [jobID])
            let unwatchRes = await dispatcher.dispatch(
                AgentToolCall(name: "watch_job", argumentsJSON: #"{"action":"unwatch","id":"\#(jobID)"}"#))
            #expect(!unwatchRes.isError && processWatcher.activeJobCount == 0)

            let prRes = await dispatcher.dispatch(
                AgentToolCall(
                    name: "watch_pull_request",
                    argumentsJSON: #"{"action":"watch","repository":"ohm/ohm","prNumber":12,"until":"merged"}"#))
            #expect(!prRes.isError && prWatcher.activeWatchCount == 1)
            let prUnwatch = await dispatcher.dispatch(
                AgentToolCall(
                    name: "watch_pull_request",
                    argumentsJSON: #"{"action":"unwatch","repository":"ohm/ohm","prNumber":12}"#))
            #expect(!prUnwatch.isError && prWatcher.activeWatchCount == 0)

            for (name, args) in [
                ("thread_fork", #"{"threadID":"\#(threadID.uuidString)","title":"Fork"}"#),
                (
                    "thread_merge_back",
                    #"{"sourceThreadID":"\#(threadID.uuidString)","targetThreadID":"\#(UUID().uuidString)","summary":"done"}"#
                ),
                ("worktree_handoff", #"{"branch":"feat/live"}"#),
            ] {
                #expect(await !dispatcher.dispatch(AgentToolCall(name: name, argumentsJSON: args)).isError)
            }
            #expect(lifecycle.events.withLock { $0 == ["fork", "merge", "handoff:feat/live"] })

            // The folder an agent names on another Mac reaches the host that runs the task.
            _ = await dispatcher.dispatch(
                AgentToolCall(
                    name: "delegate_task",
                    argumentsJSON: #"{"task":"review","target":{"mac":"mini","workspace":"/Users/me/ohm"}}"#))
            #expect(lifecycle.events.withLock { $0.last == "delegate:/Users/me/ohm" })

            let sockDir = URL(fileURLWithPath: "/tmp/ohm-compact-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(
                at: sockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: sockDir) }
            let sock = sockDir.appendingPathComponent("compact.sock")
            let server = OhmUnixMCPServer(
                socketURL: sock, dispatcher: dispatcher, requireNonceHandshake: false,
                allowWorkspaceTools: true, useCompactToolCatalog: true)
            try await server.start()
            defer { Task { await server.stop() } }
            let fd = try #require(OhmMCPStdioBridge.connectUnixSocket(path: sock.path))
            defer { close(fd) }
            func rpc(_ payload: [String: Any]) async throws -> [String: Any] {
                var data = try JSONSerialization.data(withJSONObject: payload)
                data.append(0x0A)
                #expect(OhmMCPStdioBridge.writeAll(fd: fd, data: data))
                return try #require(await readLineOffPool(fd).flatMap(OhmJSON.parseObject))
            }
            let listReply = try await rpc(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
            let listed = ((listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
            #expect(Set(listed.compactMap { $0["name"] as? String }) == AgentToolCatalog.coreToolNames)

            let callReply = try await rpc([
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": ["name": "watch_pull_request", "arguments": ["action": "list"]],
            ])
            #expect(callReply["error"] == nil && (callReply["result"] as? [String: Any])?["isError"] as? Bool == false)
        }
    }

    @Test("Allows watch_job and watch_pull_request in Look mode while blocking Private Spaces")
    func reactiveWatchersAllowedInLookModeAndBlockedInPrivateSpace() async throws {
        try await withTempDir { dir in
            let threadID = UUID()
            let processWatcher = OhmProcessWatcher { _ in }
            defer { processWatcher.stop() }
            let prWatcher = OhmPullRequestWatcher(
                storeURL: dir.appendingPathComponent("pr-watches.json"), runner: { _, _ in makeSnapshot() },
                onEvent: { _ in })
            defer { prWatcher.stop() }

            let dispatcher = AgentToolDispatcher(artifactsDirectory: dir)
            await dispatcher.setReactiveWatcherProviders(
                threadID: threadID, processWatcher: { processWatcher }, pullRequestWatcher: { prWatcher })

            let lookCtx = AgentPolicyContext(trustDialMode: .look)
            let privateLookCtx = AgentPolicyContext(isPrivateSpace: true, trustDialMode: .look)

            let listJobs = await dispatcher.dispatch(
                AgentToolCall(name: "watch_job", argumentsJSON: #"{"action":"list"}"#), context: lookCtx)
            #expect(!listJobs.isError)

            let proc = try runShell("sleep 5")
            defer {
                if proc.isRunning { proc.terminate() }
                proc.waitForExit()
            }
            let watchJob = await dispatcher.dispatch(
                AgentToolCall(
                    name: "watch_job",
                    argumentsJSON: #"{"action":"watch","pid":\#(proc.processIdentifier),"label":"look-watch"}"#),
                context: lookCtx)
            #expect(!watchJob.isError)
            let jobID = try #require(OhmJSON.parseObject(watchJob.contentJSON)?["id"] as? String)
            let unwatchJob = await dispatcher.dispatch(
                AgentToolCall(name: "watch_job", argumentsJSON: #"{"action":"unwatch","id":"\#(jobID)"}"#),
                context: lookCtx)
            #expect(!unwatchJob.isError)

            let watchPR = await dispatcher.dispatch(
                AgentToolCall(
                    name: "watch_pull_request",
                    argumentsJSON: #"{"action":"watch","repository":"ohm/ohm","prNumber":99,"until":"merged"}"#),
                context: lookCtx)
            #expect(!watchPR.isError && prWatcher.activeWatchCount == 1)

            // Private Spaces still block both watchers even in Look mode.
            #expect(
                await dispatcher.dispatch(
                    AgentToolCall(name: "watch_job", argumentsJSON: #"{"action":"list"}"#), context: privateLookCtx
                ).isError)
            #expect(
                await dispatcher.dispatch(
                    AgentToolCall(
                        name: "watch_job",
                        argumentsJSON: #"{"action":"watch","pid":\#(proc.processIdentifier),"label":"private"}"#),
                    context: privateLookCtx
                ).isError)
            #expect(
                await dispatcher.dispatch(
                    AgentToolCall(
                        name: "watch_pull_request",
                        argumentsJSON: #"{"action":"watch","repository":"ohm/ohm","prNumber":100,"until":"merged"}"#),
                    context: privateLookCtx
                ).isError)
            #expect(prWatcher.activeWatchCount == 1)

            // schedule_task stays blocked in Look mode.
            #expect(
                await dispatcher.dispatch(
                    AgentToolCall(name: "schedule_task", argumentsJSON: #"{"action":"list"}"#), context: lookCtx
                ).isError)
        }
    }

    @Test("Terminating an agent process group preserves watched background child jobs")
    func terminateProcessGroupPreservesWatchedBackgroundChild() async throws {
        try await withTempDir { dir in
            let pidFile = dir.appendingPathComponent("grandchild.pid")
            let script = "sleep 30 & echo $! > \"\(pidFile.path)\"; exec sleep 30"
            let parent = try SubprocessLifecycle.spawnPersistentChild(
                arguments: ["/bin/sh", "-c", script], environment: [:], workingDirectory: dir
            ).get()
            var grandchildPID: pid_t = 0
            defer {
                if grandchildPID > 0 { _ = kill(grandchildPID, SIGKILL) }
                SubprocessLifecycle.terminateProcessGroups(pids: [parent.pid], preserveWatchedJobs: false)
                SubprocessLifecycle.closeAndReap(parent)
            }
            for _ in 0..<40 {
                if let text = try? String(contentsOf: pidFile, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    let parsed = pid_t(text), parsed > 0
                {
                    grandchildPID = parsed
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(grandchildPID > 0)
            #expect(getpgid(grandchildPID) == parent.pid)

            let watcher = OhmProcessWatcher { _ in }
            defer { watcher.stop() }
            watcher.watch(OhmWatchedJob(threadID: UUID(), pid: grandchildPID, label: "Background build"))
            #expect(SubprocessLifecycle.hasProtectedProcess(inProcessGroup: parent.pid))

            // Tearing down the warm session leader must terminate only the leader and keep the watched child alive.
            SubprocessLifecycle.closeAndReap(parent)
            #expect(kill(parent.pid, 0) != 0)
            #expect(kill(grandchildPID, 0) == 0)
        }
    }
}

private final class EventLog<T: Sendable>: Sendable {
    private let storage = Mutex<[T]>([])
    var items: [T] { storage.withLock { $0 } }
    func append(_ item: T) { storage.withLock { $0.append(item) } }
}

private final class StubLifecycleHost: AgentOrchestrationHost, AgentThreadLifecycleHost, @unchecked Sendable {
    let events = Mutex<[String]>([])
    func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
        throw AgentDelegationError.unavailable
    }
    func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskResult {
        events.withLock { $0.append("delegate:\(request.target?.workspace ?? "")") }
        throw AgentDelegationError.unavailable
    }
    func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus { throw AgentDelegationError.unavailable }
    func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult {
        throw AgentDelegationError.unavailable
    }
    func threadList(_ request: AgentThreadListRequest) async throws -> AgentThreadListResult {
        throw AgentDelegationError.unavailable
    }
    func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult {
        throw AgentDelegationError.unavailable
    }
    func threadLaunch(_ request: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult {
        throw AgentDelegationError.unavailable
    }
    func threadSend(_ request: AgentThreadSendRequest) async throws -> AgentThreadSendResult {
        throw AgentDelegationError.unavailable
    }
    func forkThread(sourceThreadID: UUID, title: String?) async throws -> String {
        events.withLock { $0.append("fork") }
        return UUID().uuidString
    }
    func mergeBackThread(sourceThreadID: UUID, targetThreadID: UUID, summary: String) async throws -> String {
        events.withLock { $0.append("merge") }
        return targetThreadID.uuidString
    }
    func handoffThreadToWorktree(branch: String) async throws -> (path: String, branch: String) {
        events.withLock { $0.append("handoff:\(branch)") }
        return ("/tmp/worktree", "ohm/\(branch)")
    }
    func enqueueWake(
        source: String, outcome: String, summary: String, taskIDs: [String], prompt: String, mode: String
    ) async {}
    func deliverScheduledWake(taskID: String, title: String, prompt: String, steerIfRunning: Bool) async {}
}
