import Darwin
import Foundation
import Synchronization

/// Transport A: Claude Code (`2.1.x`) NDJSON streaming subprocess adapter.
/// Spawns `claude` in its own process group (`POSIX_SPAWN_SETPGROUP`), passes `--mcp-config`
/// pointing to `ohm mcp` when browser tools are enabled, and supports `stop()` + warm-session idle hibernation.
public actor ClaudeCodeHarness: HarnessTransport {
    public nonisolated let kind: HarnessKind = .claudeCode

    private struct WarmKey: Equatable, Sendable {
        let sessionID: UUID
        let permissionMode: HarnessPermissionMode
        let workingDirPath: String
        let mcpSocketPath: String?
        let mcpNonce: String?
        let model: String?
        let reasoningEffort: HarnessReasoningEffort
        let fastMode: Bool
        let systemPrompt: String
        let persistSession: Bool

        init(request: HarnessRequest) {
            self.sessionID =
                request.persistSession
                ? request.sessionID : UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            self.permissionMode = request.effectivePermissionMode
            self.workingDirPath = request.spawnDirectory.path
            self.mcpSocketPath = request.mcpSocketPath
            self.mcpNonce = request.mcpNonce
            self.model = request.model
            self.reasoningEffort = request.reasoningEffort
            self.fastMode = request.fastMode
            self.systemPrompt = request.staticResolvedSystemInstructions ?? ""
            self.persistSession = request.persistSession
        }
    }

    private struct WarmSession: Sendable {
        let child: SubprocessLifecycle.PersistentChild
        var readBuffer: LineBuffer
        let mcpConfigTempDir: URL?
        let sessionID: UUID
        let key: WarmKey
    }

    private struct StreamState {
        var finalText = ""
        var toolNames: [String: String] = [:]
        var suppressedToolUseIDs: Set<String> = []
        var sawThinkingDelta = false
        var sawOutput = false
        var lastResolvedModel: String?
        var sawFailure = false
        var failureEvent: HarnessEvent?
        var rawTail = ""
    }

    private final class ActiveTurnBox: Sendable {
        private struct State {
            var pid: pid_t
            var inWriteFD: Int32
            var interrupted = false
            var settled = false
        }

        private let state: Mutex<State>

        init(pid: pid_t, inWriteFD: Int32) {
            self.state = Mutex(State(pid: pid, inWriteFD: inWriteFD))
        }

        func markInterrupted() -> Int32? {
            state.withLock {
                guard !$0.settled, $0.inWriteFD >= 0 else { return nil }
                $0.interrupted = true
                return $0.inWriteFD
            }
        }

        func wasInterrupted() -> Bool {
            state.withLock { $0.interrupted }
        }

        func markSettled() {
            state.withLock {
                $0.settled = true
                $0.inWriteFD = -1
            }
        }
    }

    // MARK: - Static Variables

    /// Claude Code reports `total_cost_usd` on a `--resume` turn as the session's running total, while its
    /// `usage` tokens are per turn. Each resumable session's last total is kept per process.
    private static let sessionCostTotals = Mutex<[String: Int64]>([:])
    private static let recognizedSessionEventTypes: Set<String> = [
        "system", "assistant", "user", "result", "stream_event",
    ]
    private static let interruptSettleTimeout: Duration = .seconds(2)
    /// How Claude Code's model list describes its small models.
    static let smallTier = HarnessSmallTier(
        signs: ["fastest", "quick", "affordable", "low-cost", "cheap", "small", "simple"],
        agingSigns: ["legacy", "previous"])
    /// Arguments and input that have Claude Code list its models and exit, asking no model anything.
    static let listModelsArguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--tools", "",
        "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
    ]
    static let listModelsInput = Data(
        (#"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n").utf8)

    // MARK: - Variables

    private let executablePath: String
    private let ohmBinaryPath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private let warmIdleTimeoutSeconds: TimeInterval
    private let spareWarmIdleTimeoutSeconds: TimeInterval
    private let extraEnvironment: [String: String]
    private var activePID: pid_t?
    private var activeTurnBox: ActiveTurnBox?
    private var mcpConfigTempDir: URL?
    private var streamTask: Task<Void, Never>?
    private var turnGeneration = 0
    private var prewarmTask: Task<Void, Never>?
    private var prewarmKey: WarmKey?
    private var prewarmSessionID: UUID?
    private var prewarmGeneration = 0
    private var warmSession: WarmSession?
    private var idleReapTask: Task<Void, Never>?
    private var idleReapGeneration = 0
    /// Persisted Claude Code session IDs that already have a session file on disk and must use `--resume`.
    private var startedSessionIDs: Set<UUID> = []
    /// The session a later run can go on with, once Claude Code has saved one.
    public private(set) var lastSessionID: String?
    public private(set) var warmSessionReuseCount: Int = 0
    public private(set) var spawnCount: Int = 0

    public var hasWarmSession: Bool {
        guard let warm = warmSession else { return false }
        return SubprocessLifecycle.isRunning(warm.child.pid)
    }

    public func canResumeSession(sessionID: UUID) async -> Bool {
        startedSessionIDs.contains(sessionID)
    }

    // MARK: - Initializers

    public init(
        executablePath: String,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        idleTimeoutSeconds: TimeInterval = 180.0,
        warmIdleTimeoutSeconds: TimeInterval = 600.0,
        spareWarmIdleTimeoutSeconds: TimeInterval = 90.0,
        extraEnvironment: [String: String] = [:]
    ) {
        self.executablePath = executablePath
        self.ohmBinaryPath = ohmBinaryPath
        self.ohmMCPBaseArgs = ohmMCPBaseArgs
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
        self.warmIdleTimeoutSeconds = max(1.0, warmIdleTimeoutSeconds)
        self.spareWarmIdleTimeoutSeconds = max(1.0, spareWarmIdleTimeoutSeconds)
        self.extraEnvironment = extraEnvironment
    }

    // MARK: - Actions - Lifecycle

    public func prewarm(request: HarnessRequest) async {
        guard request.persistSession, streamTask == nil else { return }
        let requestedKey = WarmKey(request: request)
        if let warm = warmSession,
            warm.key == requestedKey,
            warm.sessionID == request.sessionID,
            SubprocessLifecycle.isRunning(warm.child.pid)
        {
            return
        }
        if let pending = prewarmTask {
            if prewarmKey == requestedKey && prewarmSessionID == request.sessionID {
                await pending.value
                return
            }
            cancelPrewarm()
        }
        teardownWarmSession()
        prewarmGeneration += 1
        let generation = prewarmGeneration
        let execPath = executablePath
        let ohmPath = ohmBinaryPath
        let baseMCPArgs = ohmMCPBaseArgs
        let extraEnv = extraEnvironment
        let explicitResume = (request.resumeSessionID ?? "").isEmpty ? nil : request.resumeSessionID
        let effectiveResumeID =
            explicitResume ?? (startedSessionIDs.contains(request.sessionID) ? request.sessionID.uuidString : nil)

        prewarmKey = requestedKey
        prewarmSessionID = request.sessionID
        let task = Task.detached { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else {
                await self.finishPrewarm(generation: generation, session: nil)
                return
            }
            let spawned: WarmSession?
            switch Self.spawnPersistentSession(
                execPath: execPath, ohmPath: ohmPath, baseMCPArgs: baseMCPArgs,
                request: request, key: requestedKey, extraEnvironment: extraEnv,
                overrideResumeID: effectiveResumeID)
            {
            case .success(let session):
                if session != nil { await self.incrementSpawnCount() }
                spawned = session
            case .failure:
                spawned = nil
            }
            await self.finishPrewarm(generation: generation, session: spawned)
        }
        prewarmTask = task
        await task.value
    }

    public func interrupt() async -> Bool {
        guard let stream = streamTask, let box = activeTurnBox, let fd = box.markInterrupted() else {
            return false
        }
        let payload: [String: Any] = [
            "type": "control_request",
            "request_id": UUID().uuidString,
            "request": ["subtype": "interrupt"],
        ]
        guard SubprocessLifecycle.writeJSONLine(payload, to: fd) else {
            return false
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.interruptSettleTimeout)
        while streamTask != nil && clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if streamTask != nil {
            return false
        }
        await stream.value
        return hasWarmSession
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        cancelIdleReap()
        if streamTask != nil {
            await stop()
        }
        turnGeneration &+= 1
        let generation = turnGeneration

        let execPath = executablePath
        let ohmPath = ohmBinaryPath
        let baseMCPArgs = ohmMCPBaseArgs
        let idleTimeout = idleTimeoutSeconds
        let extraEnv = extraEnvironment
        let requestedKey = WarmKey(request: request)

        if let pending = prewarmTask {
            if prewarmKey == requestedKey && prewarmSessionID == request.sessionID
                && ((request.resumeSessionID ?? "").isEmpty
                    || request.resumeSessionID == request.sessionID.uuidString)
            {
                await pending.value
                guard generation == turnGeneration, !Task.isCancelled else {
                    return AsyncStream { $0.finish() }
                }
            } else {
                cancelPrewarm()
            }
        }
        cancelIdleReap()

        let resumeMatchesWarm =
            (request.resumeSessionID ?? "").isEmpty
            || request.resumeSessionID == warmSession?.sessionID.uuidString
        var reusableWarm: WarmSession?
        if let candidate = warmSession,
            candidate.key == requestedKey,
            candidate.sessionID == request.sessionID,
            resumeMatchesWarm,
            SubprocessLifecycle.isRunning(candidate.child.pid)
        {
            warmSession = nil
            reusableWarm = candidate
            warmSessionReuseCount += 1
        } else if warmSession != nil {
            teardownWarmSession()
        }

        let resumed = reusableWarm
        let effectiveResumeID: String? = {
            if let explicit = request.resumeSessionID, !explicit.isEmpty { return explicit }
            if request.persistSession && startedSessionIDs.contains(request.sessionID) {
                return request.sessionID.uuidString
            }
            return nil
        }()

        return AsyncStream { continuation in
            let task = Task.detached { [weak self] in
                guard let self else {
                    if let resumed { Self.cleanupWarm(resumed) }
                    continuation.finish()
                    return
                }

                // 1. Reuse a warm persistent stream-json session, or spawn one on Turn 1 when `persistSession` is on.
                var persistentCandidate = resumed
                var attemptResumeID = effectiveResumeID
                var activeRequest = request
                var retriedFreshSession = false
                if persistentCandidate == nil, activeRequest.persistSession {
                    switch Self.spawnPersistentSession(
                        execPath: execPath, ohmPath: ohmPath, baseMCPArgs: baseMCPArgs,
                        request: activeRequest, key: requestedKey, extraEnvironment: extraEnv,
                        overrideResumeID: attemptResumeID)
                    {
                    case .success(let spawned):
                        if let spawned {
                            await self.recordSpawn(pid: spawned.child.pid)
                            persistentCandidate = spawned
                        }
                    case .failure(let error):
                        continuation.yield(
                            .failed(message: "Failed to configure Claude MCP access: \(error.localizedDescription)"))
                        continuation.finish()
                        await self.clearProcessState(ifPID: nil)
                        await self.clearStreamTask(generation: generation)
                        return
                    }
                }

                while var warm = persistentCandidate {
                    persistentCandidate = nil
                    let userPayload: [String: Any] = [
                        "type": "user",
                        "message": ["role": "user", "content": activeRequest.userMessageForPersistentTurn],
                    ]
                    if SubprocessLifecycle.writeJSONLine(userPayload, to: warm.child.inWriteFD) {
                        let warmPID = warm.child.pid
                        let turnBox = ActiveTurnBox(pid: warmPID, inWriteFD: warm.child.inWriteFD)
                        await self.setActiveTurn(pid: warmPID, box: turnBox)
                        var state = StreamState()
                        var sawResult = false
                        var markedStarted = false
                        let lastActivity = ActivityClock()
                        let watchdog = lastActivity.startWatchdog(
                            timeoutSeconds: idleTimeout,
                            isBusy: activeRequest.isToolCallBusy,
                            isWaitingForPerson: activeRequest.isWaitingForPerson
                        ) {
                            SubprocessLifecycle.terminateProcessGroup(pid: warmPID)
                        }
                        while !Task.isCancelled,
                            let line = warm.readBuffer.next(from: warm.child.outReadFD, clock: lastActivity)
                        {
                            if !markedStarted, activeRequest.persistSession, Self.isRecognizedSessionEvent(line: line) {
                                markedStarted = true
                                await self.markSessionStarted(activeRequest.sessionID)
                            }
                            let isResult = Self.processLine(
                                line, request: activeRequest, state: &state, deferFailure: true,
                                continuation: continuation)
                            if state.sawFailure {
                                if isResult { sawResult = true }
                                break
                            }
                            if isResult {
                                sawResult = true
                                break
                            }
                        }
                        watchdog.cancel()
                        let wasInterrupted = turnBox.wasInterrupted()
                        turnBox.markSettled()

                        let failureMessage: String? = {
                            if case .failed(let msg) = state.failureEvent { return msg }
                            if !state.rawTail.isEmpty { return state.rawTail }
                            return nil
                        }()
                        if !retriedFreshSession, !wasInterrupted, !Task.isCancelled,
                            attemptResumeID != nil, !state.sawOutput,
                            let candidateMsg = failureMessage
                                ?? (sawResult ? nil : warm.child.stderr.annotate("claude exited without a result")),
                            Self.isResumeNotFoundError(candidateMsg)
                        {
                            retriedFreshSession = true
                            attemptResumeID = nil
                            activeRequest = request.withPrompt(request.fallbackPrompt)
                            await self.clearSessionStarted(activeRequest.sessionID)
                            Self.cleanupWarm(warm)
                            await self.clearProcessState(ifPID: warm.child.pid, clearingBox: turnBox)
                            switch Self.spawnPersistentSession(
                                execPath: execPath, ohmPath: ohmPath, baseMCPArgs: baseMCPArgs,
                                request: activeRequest, key: requestedKey, extraEnvironment: extraEnv,
                                overrideResumeID: "")
                            {
                            case .success(let fresh):
                                if let fresh {
                                    await self.recordSpawn(pid: fresh.child.pid)
                                    persistentCandidate = fresh
                                    continue
                                }
                            case .failure(let error):
                                await self.clearStreamTask(generation: generation)
                                if !Task.isCancelled {
                                    continuation.yield(
                                        .failed(
                                            message:
                                                "Failed to configure Claude MCP access: \(error.localizedDescription)"))
                                }
                                continuation.finish()
                                return
                            }
                            await self.clearStreamTask(generation: generation)
                            if !Task.isCancelled {
                                continuation.yield(
                                    .failed(message: Self.formatErrorMessage(failureMessage ?? candidateMsg)))
                            }
                            continuation.finish()
                            return
                        }

                        let canPark =
                            sawResult && (!state.sawFailure || wasInterrupted) && !Task.isCancelled
                            && activeRequest.persistSession
                        if canPark, !markedStarted { await self.markSessionStarted(activeRequest.sessionID) }
                        if canPark, SubprocessLifecycle.isRunning(warm.child.pid) {
                            if !(await self.parkWarmSession(warm, clearingBox: turnBox)) {
                                Self.cleanupWarm(warm)
                                await self.clearProcessState(ifPID: warm.child.pid, clearingBox: turnBox)
                            }
                        } else {
                            Self.cleanupWarm(warm)
                            await self.clearProcessState(ifPID: warm.child.pid, clearingBox: turnBox)
                        }
                        await self.clearStreamTask(generation: generation)

                        if !Task.isCancelled {
                            if let failureEvent = state.failureEvent {
                                continuation.yield(failureEvent)
                            } else if warm.readBuffer.didExceedLimit {
                                continuation.yield(
                                    .failed(
                                        message:
                                            "claude output line exceeded \(LineBuffer.maxIncompleteLineBytes) bytes"))
                            } else if sawResult {
                                continuation.yield(.completed(finalText: state.finalText))
                            } else if let timeoutReason = lastActivity.timeoutReason {
                                continuation.yield(
                                    .failed(
                                        message: ActivityClock.timeoutMessage(
                                            agentName: "Claude Code", reason: timeoutReason)))
                            } else {
                                let terminalMsg =
                                    state.rawTail.isEmpty
                                    ? warm.child.stderr.annotate("claude exited without a result")
                                    : state.rawTail
                                if request.persistSession,
                                    terminalMsg.localizedCaseInsensitiveContains("already in use")
                                {
                                    await self.markSessionStarted(request.sessionID)
                                }
                                continuation.yield(.failed(message: Self.formatErrorMessage(terminalMsg)))
                            }
                        }
                        continuation.finish()
                        return
                    }
                    Self.cleanupWarm(warm)
                    await self.clearProcessState(ifPID: warm.child.pid)
                }

                // 2. Cold one-shot spawn path.
                let tempConfigDir: URL?
                let mcpConfigPath: String?
                do {
                    (tempConfigDir, mcpConfigPath) = try Self.makeMCPConfig(
                        ohmPath: ohmPath, baseMCPArgs: baseMCPArgs, request: request)
                } catch {
                    continuation.yield(
                        .failed(message: "Failed to configure Claude MCP access: \(error.localizedDescription)"))
                    continuation.finish()
                    await self.clearProcessState(ifPID: nil)
                    await self.clearStreamTask(generation: generation)
                    return
                }
                let args = Self.buildArguments(
                    executablePath: execPath, request: request,
                    mcpConfigPath: mcpConfigPath, inputFormatStreamJSON: false)
                await self.setTempDir(tempConfigDir)

                let childPID: pid_t
                let handle: FileHandle
                switch SubprocessLifecycle.spawnJSONLChild(
                    arguments: args,
                    environment: Self.environment(for: request, extraEnvironment: extraEnv),
                    workingDirectory: request.spawnDirectory
                ) {
                case .success(let child):
                    (childPID, handle) = child
                case .failure(let error):
                    continuation.yield(.failed(message: "posix_spawn failed for claude (\(error.status))"))
                    continuation.finish()
                    await self.clearProcessState(ifPID: nil)
                    await self.clearStreamTask(generation: generation)
                    return
                }

                await self.recordSpawn(pid: childPID)
                var state = StreamState()
                let lastActivity = ActivityClock()
                let watchdog = lastActivity.startWatchdog(
                    timeoutSeconds: idleTimeout,
                    isBusy: request.isToolCallBusy,
                    isWaitingForPerson: request.isWaitingForPerson
                ) {
                    SubprocessLifecycle.terminateProcessGroup(pid: childPID)
                }
                var overflowBytes: Int?
                let sawResult = SubprocessLifecycle.pumpLines(
                    from: handle,
                    clock: lastActivity,
                    onOverflow: { overflowBytes = $0 }
                ) { line in
                    Self.processLine(
                        line, request: request, state: &state, deferFailure: false, continuation: continuation)
                }
                watchdog.cancel()

                if !Task.isCancelled, !state.sawFailure {
                    if let overflowBytes {
                        continuation.yield(.failed(message: "claude output line exceeded \(overflowBytes) bytes"))
                    } else if sawResult {
                        continuation.yield(.completed(finalText: state.finalText))
                    } else if let timeoutReason = lastActivity.timeoutReason {
                        continuation.yield(
                            .failed(
                                message: ActivityClock.timeoutMessage(
                                    agentName: "Claude Code", reason: timeoutReason)))
                    } else {
                        let terminalMsg = state.rawTail.isEmpty ? "claude exited without a result" : state.rawTail
                        continuation.yield(.failed(message: Self.formatErrorMessage(terminalMsg)))
                    }
                }
                continuation.finish()
                if sawResult && !Task.isCancelled {
                    SubprocessLifecycle.reapAfterGrace(pid: childPID)
                } else {
                    SubprocessLifecycle.terminateProcessGroup(pid: childPID)
                    SubprocessLifecycle.reap(pid: childPID)
                }
                await self.clearProcessState(ifPID: childPID)
                await self.clearStreamTask(generation: generation)
            }
            self.streamTask = task
        }
    }

    public func stop() async {
        turnGeneration &+= 1
        cancelPrewarm()
        cancelIdleReap()
        let priorStream = streamTask
        streamTask?.cancel()
        streamTask = nil
        activeTurnBox?.markSettled()
        activeTurnBox = nil
        teardownWarmSession()
        if let pid = activePID {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid)
            activePID = nil
        }
        await priorStream?.value
        cleanupTempDir()
    }

    // MARK: - Mutators

    private func setActiveTurn(pid: pid_t, box: ActiveTurnBox) {
        activePID = pid
        activeTurnBox = box
    }
    private func incrementSpawnCount() { spawnCount += 1 }
    private func recordSpawn(pid: pid_t) {
        activePID = pid
        spawnCount += 1
    }
    private func setTempDir(_ dir: URL?) { mcpConfigTempDir = dir }
    private func markSessionStarted(_ id: UUID) {
        startedSessionIDs.insert(id)
        lastSessionID = id.uuidString
    }
    private func clearSessionStarted(_ id: UUID) { startedSessionIDs.remove(id) }
    private func clearStreamTask(generation: Int) {
        if generation == turnGeneration { streamTask = nil }
    }

    private func cancelPrewarm() {
        prewarmGeneration += 1
        prewarmKey = nil
        prewarmSessionID = nil
        prewarmTask?.cancel()
        prewarmTask = nil
    }

    private func finishPrewarm(generation: Int, session: WarmSession?) {
        guard generation == prewarmGeneration else {
            if let session { Self.cleanupWarm(session) }
            return
        }
        prewarmTask = nil
        prewarmKey = nil
        prewarmSessionID = nil
        guard let session else { return }
        guard streamTask == nil, SubprocessLifecycle.isRunning(session.child.pid) else {
            Self.cleanupWarm(session)
            return
        }
        if !parkWarmSession(session, timeoutSeconds: spareWarmIdleTimeoutSeconds) {
            Self.cleanupWarm(session)
        }
    }

    private func clearProcessState(ifPID pid: pid_t?, clearingBox box: ActiveTurnBox? = nil) {
        if let box, activeTurnBox === box { activeTurnBox = nil }
        guard activePID == pid else { return }
        activePID = nil
        cleanupTempDir()
    }

    private func parkWarmSession(
        _ session: WarmSession,
        timeoutSeconds: TimeInterval? = nil,
        clearingBox box: ActiveTurnBox? = nil
    ) -> Bool {
        if let box, activeTurnBox === box { activeTurnBox = nil }
        guard !Task.isCancelled else { return false }
        teardownWarmSession()
        warmSession = session
        activePID = session.child.pid
        scheduleIdleReap(timeoutSeconds: timeoutSeconds ?? warmIdleTimeoutSeconds)
        return true
    }

    private func cancelIdleReap() {
        idleReapGeneration &+= 1
        idleReapTask?.cancel()
        idleReapTask = nil
    }

    private func reapWarmIfIdle(reapGeneration: Int, turnGeneration expectedTurnGeneration: Int) async {
        guard reapGeneration == idleReapGeneration,
            expectedTurnGeneration == turnGeneration,
            streamTask == nil,
            activeTurnBox == nil,
            prewarmTask == nil
        else { return }
        await stop()
    }

    private func scheduleIdleReap(timeoutSeconds: TimeInterval) {
        cancelIdleReap()
        let reapGeneration = idleReapGeneration
        let expectedTurnGeneration = turnGeneration
        let timeoutNs = UInt64(max(1.0, timeoutSeconds) * 1_000_000_000)
        idleReapTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNs)
            guard !Task.isCancelled else { return }
            await self?.reapWarmIfIdle(reapGeneration: reapGeneration, turnGeneration: expectedTurnGeneration)
        }
    }

    private func teardownWarmSession() {
        if let warm = warmSession {
            warmSession = nil
            if activePID == warm.child.pid { activePID = nil }
            Self.cleanupWarm(warm)
        }
    }

    private func cleanupTempDir() {
        if let dir = mcpConfigTempDir {
            SubprocessLifecycle.removePrivateTempDir(dir)
            mcpConfigTempDir = nil
        }
    }

    // MARK: - Actions - Spawning & Arguments

    static func makeMCPConfig(
        ohmPath: String,
        baseMCPArgs: [String],
        request: HarnessRequest,
        writer: (String, [String], String, String?) throws -> (URL, URL) = writeMCPConfig
    ) throws -> (URL?, String?) {
        guard let socketPath = request.mcpSocketPath else {
            return (nil, nil)
        }
        guard !socketPath.isEmpty else {
            throw CocoaError(
                .fileWriteInvalidFileName,
                userInfo: [NSLocalizedDescriptionKey: "Ohm MCP socket path is empty"])
        }
        let (dir, configFile) = try writer(ohmPath, baseMCPArgs, socketPath, request.mcpNonce)
        return (dir, configFile.path)
    }

    private static func spawnPersistentSession(
        execPath: String,
        ohmPath: String,
        baseMCPArgs: [String],
        request: HarnessRequest,
        key: WarmKey,
        extraEnvironment: [String: String] = [:],
        overrideResumeID: String? = nil
    ) -> Result<WarmSession?, Error> {
        let tempDir: URL?
        let mcpConfigPath: String?
        do {
            (tempDir, mcpConfigPath) = try makeMCPConfig(
                ohmPath: ohmPath, baseMCPArgs: baseMCPArgs, request: request)
        } catch {
            return .failure(error)
        }
        let args = buildArguments(
            executablePath: execPath, request: request, mcpConfigPath: mcpConfigPath,
            inputFormatStreamJSON: true, overrideResumeID: overrideResumeID)
        switch SubprocessLifecycle.spawnPersistentChild(
            arguments: args,
            environment: environment(for: request, extraEnvironment: extraEnvironment),
            workingDirectory: request.spawnDirectory
        ) {
        case .success(let child):
            return .success(
                WarmSession(
                    child: child, readBuffer: LineBuffer(), mcpConfigTempDir: tempDir,
                    sessionID: request.sessionID, key: key))
        case .failure:
            if let tempDir { SubprocessLifecycle.removePrivateTempDir(tempDir) }
            return .success(nil)
        }
    }

    private static func cleanupWarm(_ warm: WarmSession) {
        SubprocessLifecycle.closeAndReap(warm.child)
        if let dir = warm.mcpConfigTempDir {
            SubprocessLifecycle.removePrivateTempDir(dir)
        }
    }

    static func isRecognizedSessionEvent(line: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return false
        }
        if let type = obj["type"] as? String, recognizedSessionEventTypes.contains(type) {
            return true
        }
        if let sessionID = (obj["session_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !sessionID.isEmpty
        {
            return true
        }
        return false
    }

    static func isResumeNotFoundError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("no conversation found")
            || lower.contains("conversation not found")
            || lower.contains("no session found")
            || lower.contains("session not found")
            || lower.contains("could not find session")
    }

    private static func processLine(
        _ line: Data,
        request: HarnessRequest,
        state: inout StreamState,
        deferFailure: Bool,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            let raw = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { state.rawTail = raw }
            return false
        }
        for event in events(
            from: obj, finalText: &state.finalText, toolNames: &state.toolNames,
            sawThinkingDelta: &state.sawThinkingDelta, suppressedToolUseIDs: &state.suppressedToolUseIDs)
        {
            switch event {
            case .textDelta, .reasoningDelta, .toolCallStarted:
                state.sawOutput = true
                continuation.yield(event)
            case .usage(let input, let output, let sessionTotal):
                let turnCost = turnCostMicros(sessionTotal: sessionTotal, request: request)
                continuation.yield(.usage(inputTokens: input, outputTokens: output, costMicros: turnCost))
            case .modelResolved(let id):
                if state.lastResolvedModel != id {
                    state.lastResolvedModel = id
                    continuation.yield(.modelResolved(id))
                }
            case .failed:
                state.sawFailure = true
                if deferFailure {
                    state.failureEvent = event
                } else {
                    continuation.yield(event)
                }
            default:
                continuation.yield(event)
            }
        }
        return (obj["type"] as? String) == "result"
    }

    static func turnCostMicros(sessionTotal: Int64, request: HarnessRequest) -> Int64 {
        let resumeID = (request.resumeSessionID ?? "").isEmpty ? nil : request.resumeSessionID
        guard resumeID != nil || request.persistSession else { return sessionTotal }
        return sessionCostTotals.withLock { totals in
            let key = resumeID ?? request.sessionID.uuidString
            let baseline = resumeID == nil ? nil : totals[key]
            totals[key] = sessionTotal
            guard let baseline, sessionTotal >= baseline else { return sessionTotal }
            return sessionTotal - baseline
        }
    }

    public static func buildArguments(
        executablePath: String,
        request: HarnessRequest,
        mcpConfigPath: String?,
        inputFormatStreamJSON: Bool = false,
        overrideResumeID: String? = nil
    ) -> [String] {
        var args: [String] = [executablePath, "-p", "--output-format", "stream-json"]
        if inputFormatStreamJSON {
            args.append(contentsOf: ["--input-format", "stream-json"])
        }
        args.append(contentsOf: [
            "--verbose",
            "--include-partial-messages",
            "--effort", request.reasoningEffort.claudeFlag,
            "--settings",
            request.fastMode
                ? #"{"fastMode":true,"showThinkingSummaries":true}"#
                : #"{"fastMode":false,"showThinkingSummaries":true}"#,
        ])
        if let resume = overrideResumeID ?? request.resumeSessionID, !resume.isEmpty {
            args.append(contentsOf: ["--resume", resume])
        } else {
            args.append(contentsOf: ["--session-id", request.sessionID.uuidString])
        }
        if let model = request.model, !model.isEmpty {
            args.append(contentsOf: ["--model", model])
        }
        let hasMCP = !(mcpConfigPath ?? "").isEmpty
        if request.isGuardBrowserTurn && hasMCP {
            let instructions =
                inputFormatStreamJSON ? request.staticLeanBrowserInstructions : request.leanBrowserInstructions
            args.append(contentsOf: ["--system-prompt", instructions])
        } else {
            let instructions =
                hasMCP
                ? (inputFormatStreamJSON
                    ? request.staticResolvedSystemInstructions : request.resolvedSystemInstructions)
                : (inputFormatStreamJSON ? request.systemPrompt : request.combinedSystemPrompt)
            if let instructions, !instructions.isEmpty {
                args.append(contentsOf: [
                    request.forbidsTools ? "--system-prompt" : "--append-system-prompt", instructions,
                ])
            }
        }
        if let mcpConfigPath, !mcpConfigPath.isEmpty {
            args.append(contentsOf: ["--mcp-config", mcpConfigPath, "--strict-mcp-config"])
        }
        if request.effectivePermissionMode == .fullAccess {
            args.append(contentsOf: ["--permission-mode", "bypassPermissions"])
            if let cwd = request.workingDirectory, !cwd.path.isEmpty {
                args.append(contentsOf: ["--add-dir", cwd.path])
            }
        } else if hasMCP {
            args.append(contentsOf: ["--allowedTools", "mcp__ohm__*", "--tools", "", "--disable-slash-commands"])
        } else {
            args.append(contentsOf: ["--tools", "", "--strict-mcp-config", "--disable-slash-commands"])
        }
        if !request.persistSession && request.resumeSessionID == nil {
            args.append("--no-session-persistence")
        }
        if !inputFormatStreamJSON {
            args.append(contentsOf: ["--", request.prompt])
        }
        return args
    }

    /// Child environment. Guard browser turns skip user CLAUDE.md and auto-memory so no user-global memory
    /// leaks into Guard or Private Space turns.
    static func environment(
        for request: HarnessRequest,
        extraEnvironment: [String: String] = [:],
        base: [String: String]? = nil
    ) -> [String: String] {
        var env = SubprocessLifecycle.loginEnvironment(base: base, nonce: request.mcpNonce)
        for (key, value) in extraEnvironment {
            env[key] = value
        }
        if request.mcpSocketPath != nil {
            env["ENABLE_TOOL_SEARCH"] = "false"
            // A tool call can wait a day for the person's answer.
            env["MCP_TOOL_TIMEOUT"] = "86400000"
        }
        if request.usesLeanProfile {
            env["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
            env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        }
        if request.reasoningEffort == .off {
            env["MAX_THINKING_TOKENS"] = "0"
        }
        return env
    }

    // MARK: - Actions - Model List

    /// The models Claude Code offers this account, from its answer to `listModelsInput`.
    static func listedModels(from output: String) -> [HarnessListedModel] {
        struct Answer: Decodable {
            struct Outer: Decodable { let response: Inner? }
            struct Inner: Decodable { let models: [Model]? }
            struct Model: Decodable {
                let value: String
                let resolvedModel: String?
                let displayName: String?
                let description: String?
                let supportedEffortLevels: [String]?
                let supportsThinkingOff: Bool?
                let supportsFastMode: Bool?
            }
            let response: Outer?
        }
        let models = output.split(whereSeparator: \.isNewline).lazy.compactMap {
            try? JSONDecoder().decode(Answer.self, from: Data($0.utf8)).response?.response?.models
        }.first
        // "default" repeats one of the others. A description reads "Name 5.5 · What it is for".
        return (models ?? []).filter { $0.value != "default" }.map { model in
            let parts = (model.description ?? "").components(separatedBy: " · ")
            let name = parts.count > 1 ? parts[0] : model.displayName ?? model.value
            return HarnessListedModel(
                id: model.value, name: name, summary: parts.dropFirst(parts.count > 1 ? 1 : 0).joined(separator: " · "),
                fullName: model.resolvedModel,
                efforts: (model.supportsThinkingOff == true ? ["off"] : []) + (model.supportedEffortLevels ?? []),
                supportsFast: model.supportsFastMode)
        }
    }

    // MARK: - Actions - Stream Parsing

    public static func parseNDJSONEvents(_ data: Data, finalText: inout String) -> [HarnessEvent] {
        guard !data.isEmpty, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var toolNames: [String: String] = [:]
        return events(from: obj, finalText: &finalText, toolNames: &toolNames)
    }

    static func events(
        from obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String]
    ) -> [HarnessEvent] {
        var sawThinkingDelta = false
        var suppressedToolUseIDs: Set<String> = []
        return events(
            from: obj, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinkingDelta,
            suppressedToolUseIDs: &suppressedToolUseIDs)
    }

    static func events(
        from obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String],
        sawThinkingDelta: inout Bool
    ) -> [HarnessEvent] {
        var suppressedToolUseIDs: Set<String> = []
        return events(
            from: obj, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinkingDelta,
            suppressedToolUseIDs: &suppressedToolUseIDs)
    }

    static func events(
        from obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String],
        sawThinkingDelta: inout Bool,
        suppressedToolUseIDs: inout Set<String>
    ) -> [HarnessEvent] {
        let type = (obj["type"] as? String) ?? ""

        if type == "system",
            (obj["subtype"] as? String) == "init",
            let modelID = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !modelID.isEmpty
        {
            return [.modelResolved(modelID)]
        }

        let deltaObj: [String: Any]? =
            if type == "content_block_delta" {
                obj["delta"] as? [String: Any]
            } else if type == "stream_event",
                let event = obj["event"] as? [String: Any],
                (event["type"] as? String) == "content_block_delta"
            {
                event["delta"] as? [String: Any]
            } else {
                nil
            }
        if let deltaObj {
            if let thinking = deltaObj["thinking"] as? String, !thinking.isEmpty {
                sawThinkingDelta = true
                return [.reasoningDelta(thinking)]
            }
            if let text = deltaObj["text"] as? String, !text.isEmpty {
                finalText.append(text)
                return [.textDelta(text)]
            }
        }

        if type == "assistant",
            let message = obj["message"] as? [String: Any],
            let content = message["content"] as? [[String: Any]]
        {
            let isSubagentMessage = (obj["parent_tool_use_id"] as? String).map { !$0.isEmpty } ?? false
            let resolvedModel =
                isSubagentMessage
                ? nil
                : (message["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

            var out: [HarnessEvent] = []
            if !sawThinkingDelta {
                let thinking = content.compactMap { item -> String? in
                    guard (item["type"] as? String) == "thinking" else { return nil }
                    let val = (item["thinking"] as? String) ?? (item["text"] as? String)
                    return (val?.isEmpty == false) ? val : nil
                }.joined()
                if !thinking.isEmpty { out.append(.reasoningDelta(thinking)) }
            }
            sawThinkingDelta = false

            let toolUses: [(id: String, name: String, input: [String: Any]?)] = content.compactMap { item in
                guard (item["type"] as? String) == "tool_use", let name = item["name"] as? String else { return nil }
                return ((item["id"] as? String) ?? UUID().uuidString, name, item["input"] as? [String: Any])
            }
            var visibleToolUses: [(id: String, canonicalName: String, input: [String: Any]?)] = []
            for call in toolUses {
                let canonicalName = HarnessToolKind.canonicalOhmToolName(call.name)
                let loweredName = canonicalName.lowercased()
                if loweredName == "toolsearch" {
                    suppressedToolUseIDs.insert(call.id)
                } else {
                    let normalizedName =
                        (loweredName == "todowrite" || loweredName == "todo_write")
                        ? "TodoWrite" : canonicalName
                    visibleToolUses.append((call.id, normalizedName, call.input))
                }
            }
            guard toolUses.isEmpty else {
                finalText = ""
                for call in visibleToolUses {
                    toolNames[call.id] = call.canonicalName
                    out.append(.toolCallStarted(name: call.canonicalName, callID: call.id))
                    let detail = toolDetail(name: call.canonicalName, input: call.input)
                    out.append(
                        .toolCallDetail(
                            callID: call.id, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: call.input)))
                }
                if let resolvedModel, !resolvedModel.isEmpty { out.append(.modelResolved(resolvedModel)) }
                return out
            }
            let text = content.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined()
            if finalText.isEmpty, !text.isEmpty {
                finalText = text
                out.append(.textDelta(text))
            }
            if let resolvedModel, !resolvedModel.isEmpty { out.append(.modelResolved(resolvedModel)) }
            return out
        }

        if type == "user",
            let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]]
        {
            return content.compactMap { item in
                guard (item["type"] as? String) == "tool_result" else { return nil }
                let callID = (item["tool_use_id"] as? String) ?? ""
                if suppressedToolUseIDs.remove(callID) != nil {
                    return nil
                }
                let isError = (item["is_error"] as? Bool) ?? false
                return .toolCallFinished(
                    name: toolNames.removeValue(forKey: callID) ?? "tool", callID: callID, isError: isError,
                    failure: isError ? HarnessEvent.failureText(item["content"]) : nil)
            }
        }

        if type == "result" {
            var events: [HarnessEvent] = []
            let resultText = obj["result"] as? String ?? ""
            let isError = (obj["is_error"] as? Bool) == true
            if !isError, !resultText.isEmpty {
                if finalText.isEmpty { events.append(.textDelta(resultText)) }
                finalText = resultText
            }
            if let costUSD = obj["total_cost_usd"] as? Double {
                let micros = Int64((costUSD * 1_000_000.0).rounded())
                let usage = obj["usage"] as? [String: Any]
                let inTok = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                    .reduce(0) { $0 + ((usage?[$1] as? Int) ?? 0) }
                let outTok = (usage?["output_tokens"] as? Int) ?? 0
                events.append(.usage(inputTokens: inTok, outputTokens: outTok, costMicros: micros))
            }
            if isError {
                let errors = (obj["errors"] as? [String] ?? []).joined(separator: "; ")
                let fallback = Self.resultErrorFallback(subtype: obj["subtype"] as? String)
                let raw = [resultText, errors].first { !$0.isEmpty } ?? fallback
                events.append(.failed(message: Self.formatErrorMessage(raw)))
            }
            return events
        }

        if type == "error", let msg = (obj["error"] as? [String: Any])?["message"] as? String {
            return [.failed(message: Self.formatErrorMessage(msg))]
        }
        return []
    }

    static func isAuthError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("please run /login")
            || lower.contains("not logged in")
            || lower.contains("invalid api key")
            || lower.contains("api key is invalid")
            || lower.contains("invalid x-api-key")
            || lower.contains("authentication_error")
            || lower.contains("authentication required")
            || lower.contains("not authenticated")
            || lower.contains("unauthenticated")
            || lower.contains("oauth token has expired")
            || lower.contains("oauth token revoked")
            || lower.contains("failed to refresh oauth token")
    }

    static func formatErrorMessage(_ message: String) -> String {
        if isAuthError(message) {
            return "Sign in to Claude Code with `claude auth login` or check Settings → Providers."
        }
        return message
    }

    static func resultErrorFallback(subtype: String?) -> String {
        switch subtype?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "error_max_turns":
            return "Claude Code reached the maximum number of tool steps before finishing."
        case "error_during_execution":
            return "Claude Code hit an error while running the turn."
        case "error_max_budget_usd":
            return "Claude Code reached the configured spending limit for this turn."
        case "error_max_structured_output_retries":
            return "Claude Code could not produce a valid structured response after retrying."
        case let raw? where !raw.isEmpty:
            return "Claude Code turn ended with \(raw.replacingOccurrences(of: "_", with: " "))."
        default:
            return "Claude Code turn ended with an error."
        }
    }

    static func toolDetail(name: String, input: [String: Any]?) -> (kind: HarnessToolKind, target: String?, count: Int?)
    {
        if let ohmKind = HarnessToolKind.ohmToolKind(for: name) {
            let extracted = HarnessToolKind.extractTarget(
                from: input, keys: ["url", "urls", "file_path", "path", "query", "selector"])
            return (ohmKind, extracted.target, extracted.count)
        }
        let lower = name.lowercased()
        if lower.hasPrefix("mcp__") {
            let extracted = HarnessToolKind.extractTarget(
                from: input, keys: ["url", "urls", "file_path", "path", "query", "selector"])
            return (.mcp, extracted.target, extracted.count)
        }
        switch lower {
        case "read", "view", "read_file", "view_file":
            return (
                .read, HarnessToolKind.extractTarget(from: input, keys: ["file_path", "path", "target_file"]).target,
                nil
            )
        case "edit", "write", "multiedit", "notebookedit", "edit_file", "write_file":
            let primaryPath = HarnessToolKind.extractTarget(
                from: input, keys: ["file_path", "path", "notebook_path", "target_file"]
            ).target
            var firstEditPath: String?
            var distinctFiles = Set<String>()
            if let primaryPath { distinctFiles.insert(primaryPath) }
            for edit in (input?["edits"] as? [[String: Any]]) ?? [] {
                if let editPath = HarnessToolKind.extractTarget(
                    from: edit, keys: ["file_path", "path", "target_file"]
                ).target {
                    if firstEditPath == nil { firstEditPath = editPath }
                    distinctFiles.insert(editPath)
                }
            }
            return (.edit, primaryPath ?? firstEditPath, distinctFiles.count > 1 ? distinctFiles.count : nil)
        case "bash", "execute_command", "run_command":
            let cmd = HarnessToolKind.extractTarget(from: input, keys: ["command", "cmd"]).target
            return (.command, cmd.flatMap(HarnessToolKind.firstProgramToken), nil)
        case "grep", "glob", "grep_search", "find_by_name":
            return (
                .codeSearch,
                HarnessToolKind.extractTarget(from: input, keys: ["pattern", "glob", "query", "path"]).target, nil
            )
        case "websearch", "web_search", "search_web":
            return (.webSearch, HarnessToolKind.extractTarget(from: input, keys: ["query"]).target, nil)
        case "webfetch", "web_fetch", "read_url_content":
            return (.fetch, HarnessToolKind.extractTarget(from: input, keys: ["url"]).target, nil)
        case "todowrite", "todo_write":
            return (.reasoning, nil, nil)
        case "task", "agent", "invoke_subagent":
            return (
                .agent,
                HarnessToolKind.extractTarget(from: input, keys: ["description", "subagent_type", "role"]).target,
                nil
            )
        default:
            let fallback = HarnessToolKind.extractTarget(from: input, keys: ["file_path", "path", "url", "query"])
            return (.other, fallback.target, fallback.count)
        }
    }

    static func writeMCPConfig(
        ohmBinaryPath: String,
        ohmMCPBaseArgs: [String] = ["mcp"],
        socketPath: String,
        nonce: String?
    ) throws -> (URL, URL) {
        let dir = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-claude-mcp")
        var mcpArgs = ohmMCPBaseArgs + ["--socket", socketPath]
        var env: [String: String] = [:]
        if let nonce, !nonce.isEmpty {
            env["OHM_MCP_NONCE"] = nonce
            mcpArgs.append(contentsOf: ["--nonce", nonce])
        }
        let payload: [String: Any] = [
            "mcpServers": ["ohm": ["command": ohmBinaryPath, "args": mcpArgs, "env": env]]
        ]
        let data = try JSONSerialization.data(
            withJSONObject: payload, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let fileURL = try SubprocessLifecycle.writePrivateFile(data, named: "mcp-config.json", in: dir)
        return (dir, fileURL)
    }
}
