import Darwin
import Foundation
import OhmCore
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
        procZero.arguments = ["-c", "echo 'hi Bearer sk-live1234567890abcdef' > '\(logURL.path)'; sleep 0.05; exit 0"]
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
            awaited: true,
            authorizedWorkspacePath: dir.path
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
            let tail = try #require(logTail)
            #expect(tail.contains("hi"))
            #expect(tail.contains("<untrusted-job-output>"))
            #expect(!tail.contains("sk-live1234567890abcdef"))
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

    @Test("Rejects unauthorized logFilePath outside workspace and validates PID safely")
    func processWatcherRejectsOutsideLogAndInvalidPID() async throws {
        let ws = try makeTempDir()
        let other = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: ws)
            try? FileManager.default.removeItem(at: other)
        }
        let secretLog = other.appendingPathComponent("secret.log")
        try "SECRET_DATA".write(to: secretLog, atomically: true, encoding: .utf8)

        #expect(OhmWatchedJob.validatedPID(0) == nil)
        #expect(OhmWatchedJob.validatedPID(-5) == nil)
        #expect(OhmWatchedJob.validatedPID(Int.max) == nil)
        #expect(OhmWatchedJob.validatedPID(Int(pid_t.max)) == nil)
        #expect(OhmWatchedJob.validatedPID(1234) == 1234)

        let captured = Mutex<[OhmWatchedJobEvent]>([])
        let watcher = OhmProcessWatcher { event in captured.withLock { $0.append(event) } }
        defer { watcher.stop() }

        let job = OhmWatchedJob(
            threadID: UUID(), pid: 999_999, label: "escape",
            logFilePath: secretLog.path, awaited: false, authorizedWorkspacePath: ws.path)
        watcher.watch(job)

        let events = captured.withLock { $0 }
        #expect(events.count == 1)
        if case .completed(_, _, let logTail, let note) = events[0] {
            #expect(logTail == nil)
            #expect(note == "log path outside workspace")
        } else {
            Issue.record("Expected completed event rejecting unauthorized log path")
        }
    }

    @Test("PR watcher primes immediately and wakes on already-completed terminal checks")
    func prWatcherPrimesTerminalChecks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("pr-watches.json")
        let events = Mutex<[OhmPRWatchEvent]>([])
        let watcher = OhmPullRequestWatcher(
            storeURL: storeURL,
            runner: { _, _ in
                makeSnapshot(checks: [OhmPRCheckRun(name: "ci", status: "COMPLETED", conclusion: "SUCCESS")])
            },
            onEvent: { event in events.withLock { $0.append(event) } })
        defer { watcher.stop() }

        watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 101, until: .checksAndReviews)
        let woke = await waitForEvent { events.withLock { !$0.isEmpty } }
        #expect(woke)
        let emitted = events.withLock { $0 }
        #expect(emitted[0].bullets == [.checksPassed])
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

        let watch = watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 42, prime: false)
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

        watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 99, until: .merged, prime: false)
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

        watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 7, prime: false)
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

        watcher.watch(threadID: UUID(), repository: "ohm/ohm", prNumber: 5, prime: false)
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

    // MARK: - Tool Wiring & Compact Catalog Tests

    @Test("Reactive watcher tools, lifecycle tools, tool_search, and compact tools/list work end-to-end")
    func toolWiringAndCompactCatalog() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let threadID = UUID()
        let registeredIDs = Mutex<[String]>([])
        let unwatchedIDs = Mutex<[UUID]>([])
        let processWatcher = OhmProcessWatcher { _ in }
        defer { processWatcher.stop() }
        let prWatcher = OhmPullRequestWatcher(
            storeURL: dir.appendingPathComponent("pr-watches.json"),
            runner: { _, _ in makeSnapshot() },
            onEvent: { _ in })
        defer { prWatcher.stop() }

        let lifecycle = StubLifecycleHost()
        let dispatcher = AgentToolDispatcher(artifactsDirectory: dir)
        await dispatcher.setOrchestrationHost(lifecycle)
        await dispatcher.setReactiveWatcherProviders(
            threadID: threadID,
            processWatcher: { processWatcher },
            pullRequestWatcher: { prWatcher },
            onJobRegistered: { job in registeredIDs.withLock { $0.append(job.id.uuidString) } },
            onJobUnwatched: { id in unwatchedIDs.withLock { $0.append(id) } })

        // Secondary tier: not in compact/core tools, still discoverable via tool_search.
        for tool in ["watch_job", "watch_pull_request", "thread_fork", "thread_merge_back", "worktree_handoff"] {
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
            #expect(!res.isError)
            #expect(res.contentJSON.contains("\"\(expected)\""), "query=\(query) got=\(res.contentJSON)")
        }

        // Private space blocks all 5 tools from tool_search and direct calls.
        let privateSearch = await dispatcher.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"*"}"#),
            context: AgentPolicyContext(isPrivateSpace: true))
        for tool in ["watch_job", "watch_pull_request", "thread_fork", "thread_merge_back", "worktree_handoff"] {
            #expect(!privateSearch.contentJSON.contains("\"\(tool)\""))
        }
        let privateCall = await dispatcher.dispatch(
            AgentToolCall(name: "watch_job", argumentsJSON: #"{"action":"list"}"#),
            context: AgentPolicyContext(isPrivateSpace: true))
        #expect(privateCall.isError)

        // watch_job: watch -> register -> list -> unwatch.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 5"]
        try proc.run()
        defer {
            if proc.isRunning { proc.terminate() }
            proc.waitUntilExit()
        }
        let watchRes = await dispatcher.dispatch(
            AgentToolCall(
                name: "watch_job",
                argumentsJSON: #"{"action":"watch","pid":\#(proc.processIdentifier),"label":"build"}"#))
        #expect(!watchRes.isError)
        let jobID = try #require(OhmJSON.parseObject(watchRes.contentJSON)?["id"] as? String)
        #expect(registeredIDs.withLock { $0 == [jobID] })
        let unwatchRes = await dispatcher.dispatch(
            AgentToolCall(name: "watch_job", argumentsJSON: #"{"action":"unwatch","id":"\#(jobID)"}"#))
        #expect(!unwatchRes.isError)
        #expect(unwatchedIDs.withLock { $0.map(\.uuidString) == [jobID] })

        // watch_pull_request: watch -> list -> unwatch by repo+number.
        let prRes = await dispatcher.dispatch(
            AgentToolCall(
                name: "watch_pull_request",
                argumentsJSON: #"{"action":"watch","repository":"ohm/ohm","prNumber":12,"until":"merged"}"#))
        #expect(!prRes.isError)
        #expect(prWatcher.activeWatchCount == 1)
        let prUnwatch = await dispatcher.dispatch(
            AgentToolCall(
                name: "watch_pull_request",
                argumentsJSON: #"{"action":"unwatch","repository":"ohm/ohm","prNumber":12}"#))
        #expect(!prUnwatch.isError)
        #expect(prWatcher.activeWatchCount == 0)

        // Thread lifecycle tools dispatch through AgentThreadLifecycleHost.
        let forkRes = await dispatcher.dispatch(
            AgentToolCall(
                name: "thread_fork", argumentsJSON: #"{"threadID":"\#(threadID.uuidString)","title":"Fork"}"#))
        #expect(!forkRes.isError)
        let mergeArgs =
            #"{"sourceThreadID":"\#(threadID.uuidString)","targetThreadID":"\#(UUID().uuidString)","summary":"done"}"#
        let mergeRes = await dispatcher.dispatch(
            AgentToolCall(name: "thread_merge_back", argumentsJSON: mergeArgs))
        #expect(!mergeRes.isError)
        let handoffRes = await dispatcher.dispatch(
            AgentToolCall(name: "worktree_handoff", argumentsJSON: #"{"branch":"feat/live"}"#))
        #expect(!handoffRes.isError)
        #expect(lifecycle.events.withLock { $0 == ["fork", "merge", "handoff:feat/live"] })

        // Compact MCP tools/list returns only coreToolNames while tools/call still runs secondary tools.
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
        func rpc(_ payload: [String: Any]) throws -> [String: Any] {
            var data = try JSONSerialization.data(withJSONObject: payload)
            data.append(0x0A)
            #expect(OhmMCPStdioBridge.writeAll(fd: fd, data: data))
            var buf = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(fd, &chunk, chunk.count)
                if n <= 0 { break }
                buf.append(contentsOf: chunk[0..<n])
                if let nl = buf.firstIndex(of: 0x0A) {
                    return try #require(OhmJSON.parseObject(String(decoding: buf[..<nl], as: UTF8.self)))
                }
            }
            throw CancellationError()
        }
        let listReply = try rpc(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let listedTools = ((listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        let listedNames = Set(listedTools.compactMap { $0["name"] as? String })
        #expect(listedNames == AgentToolCatalog.coreToolNames)

        let callReply = try rpc([
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "watch_pull_request", "arguments": ["action": "list"]],
        ])
        #expect(callReply["error"] == nil)
        #expect((callReply["result"] as? [String: Any])?["isError"] as? Bool == false)
    }
}

private final class StubLifecycleHost: AgentOrchestrationHost, AgentThreadLifecycleHost, @unchecked Sendable {
    let events = Mutex<[String]>([])
    func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
        throw AgentDelegationError.unavailable
    }
    func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskResult {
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
    func handoffThreadToWorktree(branch: String) async throws -> String {
        events.withLock { $0.append("handoff:\(branch)") }
        return "/tmp/worktree"
    }
    func registerBackgroundTask(id: String, source: String, title: String) async {}
    func completeBackgroundTask(id: String, outcome: String, summary: String, wakePrompt: String?) async {}
    func unregisterBackgroundTask(id: String) async {}
    func enqueueWake(source: String, outcome: String, summary: String, taskIDs: [String], prompt: String, mode: String)
        async
    {}
    func deliverScheduledWake(taskID: String, title: String, prompt: String, steerIfRunning: Bool) async {}
}
