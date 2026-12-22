import Darwin
import Foundation
import OhmCore
import Synchronization

public enum CodexTransportMode: String, Sendable, Codable {
    case execJSON
    case appServer
}

/// Per-run files that replace Codex's coding-agent defaults for Ohm browser turns.
public struct CodexLeanProfile: Sendable, Equatable {
    /// Ohm system prompt passed as `model_instructions_file` (replaces Codex's ~28 KB base prompt).
    public let instructionsPath: String
    /// Rewritten model catalog (`tool_mode = "direct"`, no tool search) passed as `model_catalog_json`.
    public let modelCatalogPath: String?

    public init(instructionsPath: String, modelCatalogPath: String?) {
        self.instructionsPath = instructionsPath
        self.modelCatalogPath = modelCatalogPath
    }
}

/// Cumulative token usage of a Codex thread. `codex exec resume` reports `turn.completed` usage as the
/// running total for the whole thread, so per-turn usage is the difference from the previous total.
public struct CodexThreadUsage: Sendable, Equatable {
    public var inputTokens: Int
    public var outputTokens: Int

    public init(inputTokens: Int, outputTokens: Int) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    public static func turnDelta(reported: CodexThreadUsage, baseline: CodexThreadUsage?) -> CodexThreadUsage {
        guard let baseline,
            reported.inputTokens >= baseline.inputTokens,
            reported.outputTokens >= baseline.outputTokens
        else { return reported }
        return CodexThreadUsage(
            inputTokens: reported.inputTokens - baseline.inputTokens,
            outputTokens: reported.outputTokens - baseline.outputTokens
        )
    }
}

/// Transport B: Codex adapter supporting persistent `app-server` (`stdio://`) and `exec --json` fallback.
/// Spawns `codex` in its own process group (`POSIX_SPAWN_SETPGROUP`), parses JSONL events,
/// and supports `stop()` (`killpg` + reap) and warm-session idle hibernation.
public actor CodexHarness: HarnessTransport {
    public nonisolated let kind: HarnessKind = .codex

    private struct WarmKey: Equatable, Sendable {
        let permissionMode: HarnessPermissionMode
        let approvalPolicy: String
        let workingDirPath: String
        let mcpSocketPath: String?
        let mcpNonce: String?
        let model: String?
        let baseInstructions: String?
        let persistSession: Bool

        init(request: HarnessRequest) {
            self.permissionMode = request.effectivePermissionMode
            self.approvalPolicy = CodexHarness.desiredApprovalPolicy(for: request)
            self.workingDirPath = request.spawnDirectory.path
            self.mcpSocketPath = request.mcpSocketPath
            self.mcpNonce = request.mcpNonce
            self.model = request.model
            self.baseInstructions = request.staticResolvedSystemInstructions
            self.persistSession = request.persistSession
        }
    }

    private struct WarmAppServerSession: Sendable {
        let child: SubprocessLifecycle.PersistentChild
        var readBuffer: LineBuffer
        let profileTempDir: URL?
        let threadID: String
        let approvalPolicy: String
        let resolvedModel: String?
        var nextRPCID: Int
        var threadUsage: CodexThreadUsage?
        let key: WarmKey
        var didFallbackFromResume: Bool = false
    }

    private struct CatalogCacheEntry: Sendable {
        let path: String
        let modifiedTime: TimeInterval
        let fileSize: Int64
        let catalogData: Data
    }

    private enum AppServerStartResult: Sendable {
        case started(WarmAppServerSession)
        case resumeFailed(String)
        case unsupported(String)
        case failed(String)
    }

    private final class ActiveTurnBox: Sendable {
        private struct State {
            var inWriteFD: Int32
            var threadID: String
            var turnID: String?
            var rpcID: Int
            var interrupted = false
            var settled = false
        }

        private let state: Mutex<State>

        init(inWriteFD: Int32, threadID: String, interruptRPCID: Int) {
            self.state = Mutex(State(inWriteFD: inWriteFD, threadID: threadID, rpcID: interruptRPCID))
        }

        func setTurnID(_ turnID: String) {
            state.withLock { if $0.turnID == nil { $0.turnID = turnID } }
        }

        var threadID: String? {
            state.withLock { $0.threadID.isEmpty ? nil : $0.threadID }
        }

        func prepareInterrupt() -> (fd: Int32, rpcID: Int, threadID: String, turnID: String)? {
            state.withLock {
                guard !$0.settled, $0.inWriteFD >= 0, !$0.threadID.isEmpty, let turnID = $0.turnID, !turnID.isEmpty
                else { return nil }
                $0.interrupted = true
                return ($0.inWriteFD, $0.rpcID, $0.threadID, turnID)
            }
        }

        func hasTurnIDOrSettled() -> Bool {
            state.withLock { $0.settled || ($0.turnID?.isEmpty == false) }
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

    private enum CachedFeatures: Sendable {
        case advertised(Set<String>)
        case unavailable
    }

    static let appServerFailureTTL: TimeInterval = 30.0
    static let unsupportedApprovalsMessage =
        "This version of Codex does not support interactive approvals via app-server. Update Codex CLI or switch Ask to Read only or Full Access."
    private static let interruptSettleTimeout: Duration = .seconds(2)
    private static let failedAppServerExecutables = Mutex<[String: Date]>([:])
    private static let catalogCache = Mutex<CatalogCacheEntry?>(nil)
    private static let supportedFeaturesCache = Mutex<[String: CachedFeatures]>([:])

    /// Codex features and context blocks that only serve a local coding agent.
    /// How Codex's model catalog describes its small models.
    static let smallTier = HarnessSmallTier(
        signs: ["affordable", "low-cost", "cheap", "small", "easier", "simple"], agingSigns: ["legacy", "previous"])
    static let leanDisabledFeatures = [
        "shell_tool", "apps", "browser_use", "skill_search", "multi_agent",
        "sleep_tool", "view_image", "image_generation", "plugins",
        "hooks", "codex_hooks", "connectors",
    ]
    /// Long-standing feature flags safe to disable when `codex features list` is unavailable.
    static let fallbackLeanDisabledFeatures = [
        "shell_tool", "apps", "browser_use", "multi_agent", "plugins",
    ]
    static let leanConfigOverrides = [
        "project_doc_max_bytes=0",
        "web_search=\"disabled\"",
        "skills.include_instructions=false",
        "include_permissions_instructions=false",
        "include_apps_instructions=false",
        "include_collaboration_mode_instructions=false",
        "model_reasoning_summary=\"auto\"",
    ]
    static let optionalAppServerConfigOverrides = [
        "thread_unload_delay_secs=0"
    ]

    // MARK: - Variables

    private let executablePath: String
    private let nativePackageRoot: String?
    private let mode: CodexTransportMode
    private let ohmBinaryPath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private let warmIdleTimeoutSeconds: TimeInterval
    private let spareWarmIdleTimeoutSeconds: TimeInterval
    private let extraEnvironment: [String: String]
    private var activePID: pid_t?
    private var activeTurnBox: ActiveTurnBox?
    private let liveHandshakePID = LivePIDBox()
    private var profileTempDir: URL?
    private var streamTask: Task<Void, Never>?
    private var turnGeneration = 0
    private var prewarmTask: Task<Void, Never>?
    private var prewarmKey: WarmKey?
    private var prewarmGeneration = 0
    private var warmSession: WarmAppServerSession?
    private var idleReapTask: Task<Void, Never>?
    private var idleReapGeneration = 0
    /// Persisted Codex thread IDs per Ohm session so `exec --json` fallback preserves multi-turn continuity too.
    private var startedThreadIDs: [UUID: String] = [:]
    public private(set) var warmSessionReuseCount: Int = 0
    public private(set) var spawnCount: Int = 0
    public private(set) var lastThreadID: String?
    public private(set) var lastThreadUsage: CodexThreadUsage?
    private let priorThreadUsage: CodexThreadUsage?

    public var hasWarmSession: Bool {
        guard let warm = warmSession else { return false }
        return !warm.threadID.isEmpty && SubprocessLifecycle.isRunning(warm.child.pid)
    }

    /// The thread a later run can go on with: the running turn's, or the last one's.
    public var lastSessionID: String? { activeTurnBox?.threadID ?? lastThreadID }

    public func canResumeSession(sessionID: UUID) async -> Bool {
        activeTurnBox != nil || startedThreadIDs[sessionID] != nil
    }

    // MARK: - Initializers

    public init(
        executablePath: String,
        mode: CodexTransportMode = .execJSON,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        idleTimeoutSeconds: TimeInterval = 180.0,
        warmIdleTimeoutSeconds: TimeInterval = 600.0,
        spareWarmIdleTimeoutSeconds: TimeInterval = 90.0,
        priorThreadUsage: CodexThreadUsage? = nil,
        extraEnvironment: [String: String] = [:]
    ) {
        let native = Self.resolveNativeExecutable(executablePath)
        self.executablePath = native?.binary ?? executablePath
        self.nativePackageRoot = native?.packageRoot
        self.mode = mode
        self.ohmBinaryPath = ohmBinaryPath
        self.ohmMCPBaseArgs = ohmMCPBaseArgs
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
        self.warmIdleTimeoutSeconds = max(1.0, warmIdleTimeoutSeconds)
        self.spareWarmIdleTimeoutSeconds = max(1.0, spareWarmIdleTimeoutSeconds)
        self.priorThreadUsage = priorThreadUsage
        self.extraEnvironment = extraEnvironment
    }

    // MARK: - Actions - Lifecycle

    public func prewarm(request: HarnessRequest) async {
        guard mode == .appServer,
            request.persistSession,
            streamTask == nil,
            !Self.isAppServerUnavailable(forExecutable: executablePath)
        else { return }
        let requestedKey = WarmKey(request: request)
        let explicitResume = (request.resumeSessionID ?? "").isEmpty ? nil : request.resumeSessionID
        let resumeMatchesWarm = explicitResume == nil || explicitResume == warmSession?.threadID
        if let warm = warmSession,
            warm.key == requestedKey,
            resumeMatchesWarm,
            SubprocessLifecycle.isRunning(warm.child.pid)
        {
            return
        }
        if let pending = prewarmTask {
            if prewarmKey == requestedKey {
                await pending.value
                return
            }
            cancelPrewarm()
        }
        teardownWarmSession()
        prewarmGeneration += 1
        let generation = prewarmGeneration
        let effectiveResumeID = explicitResume ?? startedThreadIDs[request.sessionID]
        let execPath = executablePath
        let packageRoot = nativePackageRoot
        let ohmPath = ohmBinaryPath
        let baseMCPArgs = ohmMCPBaseArgs
        let idleTimeout = idleTimeoutSeconds
        let extraEnv = extraEnvironment
        let codexHome = Self.codexHomeURL(extraEnvironment: extraEnv)

        prewarmKey = requestedKey
        let task = Task.detached { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else {
                await self.finishPrewarm(generation: generation, session: nil)
                return
            }
            var result = Self.spawnAndStartAppServer(
                executablePath: execPath,
                packageRoot: packageRoot,
                extraEnvironment: extraEnv,
                codexHome: codexHome,
                ohmBinaryPath: ohmPath,
                ohmMCPBaseArgs: baseMCPArgs,
                request: request,
                key: requestedKey,
                resumeThreadID: effectiveResumeID,
                timeoutSeconds: min(idleTimeout, 20.0),
                initialUsage: nil,
                handshakePIDBox: self.liveHandshakePID
            )
            if case .resumeFailed = result, !Task.isCancelled {
                await self.clearThreadID(for: request.sessionID)
                result = Self.spawnAndStartAppServer(
                    executablePath: execPath,
                    packageRoot: packageRoot,
                    extraEnvironment: extraEnv,
                    codexHome: codexHome,
                    ohmBinaryPath: ohmPath,
                    ohmMCPBaseArgs: baseMCPArgs,
                    request: request,
                    key: requestedKey,
                    resumeThreadID: nil,
                    timeoutSeconds: min(idleTimeout, 20.0),
                    initialUsage: nil,
                    handshakePIDBox: self.liveHandshakePID
                )
                if case .started(var fresh) = result {
                    fresh.didFallbackFromResume = effectiveResumeID != nil
                    result = .started(fresh)
                }
            }
            if case .started(let session) = result {
                await self.incrementSpawnCount()
                await self.finishPrewarm(generation: generation, session: session)
            } else {
                if case .unsupported = result, !Task.isCancelled {
                    Self.markAppServerUnavailable(forExecutable: execPath)
                }
                await self.finishPrewarm(generation: generation, session: nil)
            }
        }
        prewarmTask = task
        await task.value
    }

    public func interrupt() async -> Bool {
        guard let stream = streamTask, let box = activeTurnBox else { return false }
        let clock = ContinuousClock()
        let turnIDDeadline = clock.now.advanced(by: .milliseconds(300))
        while !box.hasTurnIDOrSettled() && clock.now < turnIDDeadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        guard let info = box.prepareInterrupt() else { return false }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": info.rpcID,
            "method": "turn/interrupt",
            "params": ["threadId": info.threadID, "turnId": info.turnID],
        ]
        guard SubprocessLifecycle.writeJSONLine(payload, to: info.fd) else { return false }
        let settleDeadline = clock.now.advanced(by: Self.interruptSettleTimeout)
        while streamTask != nil && clock.now < settleDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if streamTask != nil { return false }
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

        let requestedKey = WarmKey(request: request)
        if let pending = prewarmTask {
            if prewarmKey == requestedKey {
                await pending.value
                guard generation == turnGeneration, !Task.isCancelled else {
                    return AsyncStream { $0.finish() }
                }
            } else {
                cancelPrewarm()
            }
        }
        cancelIdleReap()

        let explicitResume = (request.resumeSessionID ?? "").isEmpty ? nil : request.resumeSessionID
        let effectiveResumeID = explicitResume ?? (request.persistSession ? startedThreadIDs[request.sessionID] : nil)
        let usageBaseline = explicitResume == nil ? lastThreadUsage : priorThreadUsage
        lastThreadID = nil
        lastThreadUsage = nil

        let execPath = executablePath
        let packageRoot = nativePackageRoot
        let ohmPath = ohmBinaryPath
        let baseMCPArgs = ohmMCPBaseArgs
        let idleTimeout = idleTimeoutSeconds
        let transportMode = mode
        let extraEnv = extraEnvironment
        let codexHome = Self.codexHomeURL(extraEnvironment: extraEnv)

        let resumeMatchesWarm = explicitResume == nil || explicitResume == warmSession?.threadID
        var reusableWarm: WarmAppServerSession?
        if let candidate = warmSession,
            candidate.key == requestedKey,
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

        return AsyncStream { continuation in
            let task = Task.detached { [weak self] in
                guard let self else {
                    if let resumed { Self.cleanupWarm(resumed) }
                    continuation.finish()
                    return
                }

                // 1. Reuse warm app-server (or cold-spawn app-server when mode == .appServer).
                var activeWarm = resumed
                var attemptResumeID = effectiveResumeID
                var activeRequest =
                    (resumed?.didFallbackFromResume == true) ? request.withPrompt(request.fallbackPrompt) : request
                let approvalsRequired = Self.desiredApprovalPolicy(for: activeRequest) == "on-request"
                if activeWarm == nil, transportMode == .appServer {
                    if Self.isAppServerUnavailable(forExecutable: execPath) {
                        if approvalsRequired {
                            if !Task.isCancelled {
                                continuation.yield(.failed(message: Self.unsupportedApprovalsMessage))
                            }
                            await self.clearProcessState(ifPID: nil)
                            await self.clearStreamTask(generation: generation)
                            continuation.finish()
                            return
                        }
                    } else {
                        var startResult = Self.spawnAndStartAppServer(
                            executablePath: execPath,
                            packageRoot: packageRoot,
                            extraEnvironment: extraEnv,
                            codexHome: codexHome,
                            ohmBinaryPath: ohmPath,
                            ohmMCPBaseArgs: baseMCPArgs,
                            request: activeRequest,
                            key: requestedKey,
                            resumeThreadID: attemptResumeID,
                            timeoutSeconds: min(idleTimeout, 20.0),
                            initialUsage: usageBaseline,
                            handshakePIDBox: self.liveHandshakePID
                        )
                        if case .resumeFailed = startResult, attemptResumeID != nil, !Task.isCancelled {
                            attemptResumeID = nil
                            activeRequest = request.withPrompt(request.fallbackPrompt)
                            await self.clearThreadID(for: request.sessionID)
                            startResult = Self.spawnAndStartAppServer(
                                executablePath: execPath,
                                packageRoot: packageRoot,
                                extraEnvironment: extraEnv,
                                codexHome: codexHome,
                                ohmBinaryPath: ohmPath,
                                ohmMCPBaseArgs: baseMCPArgs,
                                request: activeRequest,
                                key: requestedKey,
                                resumeThreadID: nil,
                                timeoutSeconds: min(idleTimeout, 20.0),
                                initialUsage: nil,
                                handshakePIDBox: self.liveHandshakePID
                            )
                        }
                        switch startResult {
                        case .started(let session):
                            activeWarm = session
                            await self.incrementSpawnCount()
                        case .unsupported:
                            if !Task.isCancelled {
                                Self.markAppServerUnavailable(forExecutable: execPath)
                            }
                            if approvalsRequired {
                                if !Task.isCancelled {
                                    continuation.yield(.failed(message: Self.unsupportedApprovalsMessage))
                                }
                                await self.clearProcessState(ifPID: nil)
                                await self.clearStreamTask(generation: generation)
                                continuation.finish()
                                return
                            }
                        case .failed(let message), .resumeFailed(let message):
                            if !Task.isCancelled {
                                continuation.yield(.failed(message: Self.formatAppServerFailureMessage(message)))
                            }
                            await self.clearProcessState(ifPID: nil)
                            await self.clearStreamTask(generation: generation)
                            continuation.finish()
                            return
                        }
                    }
                }

                if var warm = activeWarm {
                    warm.didFallbackFromResume = false
                    let turnBox = ActiveTurnBox(
                        inWriteFD: warm.child.inWriteFD, threadID: warm.threadID,
                        interruptRPCID: warm.nextRPCID + 1)
                    await self.setActiveTurn(pid: warm.child.pid, box: turnBox)
                    let turnResult = await Self.runAppServerTurn(
                        warm: &warm,
                        request: activeRequest,
                        idleTimeout: idleTimeout,
                        turnBox: turnBox,
                        continuation: continuation
                    )
                    let wasInterrupted = turnBox.wasInterrupted()
                    turnBox.markSettled()
                    await self.clearActiveTurnBox(turnBox)
                    if turnResult.didDispatch {
                        await self.recordThread(
                            sessionID: request.sessionID, persist: request.persistSession,
                            id: warm.threadID, usage: warm.threadUsage ?? usageBaseline)
                        let canPark =
                            (turnResult.succeeded || (wasInterrupted && turnResult.sawTurnCompleted))
                            && !Task.isCancelled && request.persistSession
                            && SubprocessLifecycle.isRunning(warm.child.pid)
                        if canPark {
                            if !(await self.parkWarmSession(warm)) { Self.cleanupWarm(warm) }
                        } else {
                            Self.cleanupWarm(warm)
                            await self.clearProcessState(ifPID: warm.child.pid)
                        }
                        await self.clearStreamTask(generation: generation)
                        continuation.finish()
                        return
                    }
                    Self.cleanupWarm(warm)
                    await self.clearProcessState(ifPID: warm.child.pid)
                    if transportMode == .appServer {
                        if !Task.isCancelled {
                            let message = warm.child.stderr.annotate(
                                "Codex app-server exited before starting the turn")
                            continuation.yield(.failed(message: Self.formatAppServerFailureMessage(message)))
                        }
                        await self.clearStreamTask(generation: generation)
                        continuation.finish()
                        return
                    }
                }

                // 2. One-shot `codex exec --json` path (also serves as seamless fallback).
                if Task.isCancelled {
                    continuation.finish()
                    await self.clearProcessState(ifPID: nil)
                    await self.clearStreamTask(generation: generation)
                    return
                }
                var profile: CodexLeanProfile?
                if request.usesLeanProfile,
                    let (dir, written) = try? Self.writeLeanProfile(
                        instructions: request.resolvedSystemInstructions ?? "",
                        codexHome: codexHome
                    )
                {
                    profile = written
                    await self.setTempDir(dir)
                }
                let args = Self.buildArguments(
                    executablePath: execPath,
                    mode: .execJSON,
                    ohmBinaryPath: ohmPath,
                    ohmMCPBaseArgs: baseMCPArgs,
                    request: activeRequest,
                    leanProfile: profile,
                    overrideResumeID: attemptResumeID ?? "",
                    packageRoot: packageRoot,
                    extraEnvironment: extraEnv,
                    codexHome: codexHome
                )

                let childPID: pid_t
                let outHandle: FileHandle
                switch SubprocessLifecycle.spawnJSONLChild(
                    arguments: args,
                    environment: Self.childEnvironment(
                        for: request, packageRoot: packageRoot, extraEnvironment: extraEnv),
                    workingDirectory: request.spawnDirectory
                ) {
                case .success(let child):
                    (childPID, outHandle) = child
                case .failure(let error):
                    continuation.yield(.failed(message: "posix_spawn failed for codex (\(error.status))"))
                    continuation.finish()
                    await self.clearProcessState(ifPID: nil)
                    await self.clearStreamTask(generation: generation)
                    return
                }

                await self.recordSpawn(pid: childPID)
                var finalText = ""
                var threadID: String?
                var threadUsage: CodexThreadUsage?
                var stderrOrRawTail = ""
                var sawFailure = false
                let lastActivity = ActivityClock()
                let watchdog = lastActivity.startWatchdog(
                    timeoutSeconds: idleTimeout,
                    isBusy: request.isToolCallBusy,
                    isWaitingForPerson: request.isWaitingForPerson
                ) {
                    SubprocessLifecycle.terminateProcessGroup(pid: childPID)
                }
                var overflowBytes: Int?
                let sawTurnCompleted = SubprocessLifecycle.pumpLines(
                    from: outHandle,
                    clock: lastActivity,
                    onOverflow: { overflowBytes = $0 }
                ) { line in
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                        if let raw = String(data: line, encoding: .utf8)?.trimmingCharacters(
                            in: .whitespacesAndNewlines),
                            !raw.isEmpty, !raw.hasPrefix("{")
                        {
                            stderrOrRawTail = raw
                        }
                        return false
                    }
                    if let id = Self.threadID(from: obj) { threadID = id }
                    for event in Self.events(from: obj, finalText: &finalText) {
                        switch event {
                        case .usage(let input, let output, let cost):
                            let total = CodexThreadUsage(inputTokens: input, outputTokens: output)
                            threadUsage = total
                            let turn = CodexThreadUsage.turnDelta(reported: total, baseline: usageBaseline)
                            continuation.yield(
                                .usage(inputTokens: turn.inputTokens, outputTokens: turn.outputTokens, costMicros: cost)
                            )
                        default:
                            if case .failed = event { sawFailure = true }
                            continuation.yield(event)
                        }
                    }
                    return (obj["type"] as? String) == "turn.completed"
                }

                if let overflowBytes, !Task.isCancelled, !sawFailure {
                    sawFailure = true
                    continuation.yield(.failed(message: "codex output line exceeded \(overflowBytes) bytes"))
                }

                if sawTurnCompleted && !Task.isCancelled && !sawFailure {
                    watchdog.cancel()
                    await self.recordThread(
                        sessionID: request.sessionID, persist: request.persistSession,
                        id: threadID ?? attemptResumeID, usage: threadUsage ?? usageBaseline)
                    continuation.yield(.completed(finalText: finalText))
                    continuation.finish()
                    SubprocessLifecycle.reapAfterGrace(pid: childPID)
                } else {
                    if !Task.isCancelled, !sawFailure {
                        var status: Int32 = 0
                        var waitRes: pid_t
                        repeat {
                            waitRes = waitpid(childPID, &status, 0)
                        } while waitRes < 0 && errno == EINTR
                        let waitErrno = errno
                        watchdog.cancel()
                        if let timeoutReason = lastActivity.timeoutReason {
                            continuation.yield(
                                .failed(
                                    message: ActivityClock.timeoutMessage(agentName: "Codex", reason: timeoutReason)))
                        } else if let message = Self.exitFailureMessage(
                            waitResult: waitRes, status: status, waitErrno: waitErrno, stderrTail: stderrOrRawTail)
                        {
                            continuation.yield(.failed(message: message))
                        } else {
                            continuation.yield(.completed(finalText: finalText))
                        }
                    } else {
                        watchdog.cancel()
                    }
                    await self.recordThread(
                        sessionID: request.sessionID, persist: request.persistSession,
                        id: threadID ?? attemptResumeID, usage: threadUsage ?? usageBaseline)
                    continuation.finish()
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
        liveHandshakePID.takeAndTerminate()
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

    static func exitFailureMessage(
        waitResult: pid_t,
        status: Int32,
        waitErrno: Int32,
        stderrTail: String
    ) -> String? {
        if waitResult < 0 {
            return stderrTail.isEmpty ? "codex waitpid failed (errno \(waitErrno))" : stderrTail
        }
        let signal = status & 0x7f
        let exitedNormally = signal == 0
        let signaled = signal != 0 && signal != 0x7f
        if signaled {
            return stderrTail.isEmpty ? "codex terminated by signal \(signal)" : stderrTail
        }
        if exitedNormally {
            let code = (status >> 8) & 0xff
            if code != 0 {
                return stderrTail.isEmpty ? "codex exited with status \(code)" : stderrTail
            }
        }
        return nil
    }

    // MARK: - Mutators

    private func setActiveTurn(pid: pid_t, box: ActiveTurnBox) {
        activePID = pid
        activeTurnBox = box
    }
    private func clearActiveTurnBox(_ box: ActiveTurnBox) {
        if activeTurnBox === box { activeTurnBox = nil }
    }
    private func incrementSpawnCount() { spawnCount += 1 }
    private func recordSpawn(pid: pid_t) {
        activePID = pid
        spawnCount += 1
    }

    private func clearThreadID(for sessionID: UUID) {
        startedThreadIDs.removeValue(forKey: sessionID)
    }

    private func recordThread(sessionID: UUID, persist: Bool, id: String?, usage: CodexThreadUsage?) {
        if let id {
            lastThreadID = id
            if persist { startedThreadIDs[sessionID] = id }
        }
        if let usage { lastThreadUsage = usage }
    }

    private func setTempDir(_ dir: URL) { profileTempDir = dir }
    private func clearStreamTask(generation: Int) {
        if generation == turnGeneration { streamTask = nil }
    }

    private func cancelPrewarm() {
        prewarmGeneration += 1
        prewarmKey = nil
        prewarmTask?.cancel()
        prewarmTask = nil
    }

    private func finishPrewarm(generation: Int, session: WarmAppServerSession?) {
        guard generation == prewarmGeneration else {
            if let session { Self.cleanupWarm(session) }
            return
        }
        prewarmTask = nil
        prewarmKey = nil
        guard let session else { return }
        guard streamTask == nil, SubprocessLifecycle.isRunning(session.child.pid) else {
            Self.cleanupWarm(session)
            return
        }
        if !parkWarmSession(session, timeoutSeconds: spareWarmIdleTimeoutSeconds) {
            Self.cleanupWarm(session)
        }
    }

    private func clearProcessState(ifPID pid: pid_t?) {
        guard activePID == pid else { return }
        activePID = nil
        cleanupTempDir()
    }

    private func parkWarmSession(_ session: WarmAppServerSession, timeoutSeconds: TimeInterval? = nil) -> Bool {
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

    private static func cleanupWarm(_ warm: WarmAppServerSession) {
        SubprocessLifecycle.closeAndReap(warm.child)
        if let dir = warm.profileTempDir { SubprocessLifecycle.removePrivateTempDir(dir) }
    }

    private func cleanupTempDir() {
        if let dir = profileTempDir {
            SubprocessLifecycle.removePrivateTempDir(dir)
            profileTempDir = nil
        }
    }

    // MARK: - Actions - App-Server Failure Cache

    public static func resolvedExecutablePath(_ path: String) -> String {
        resolveNativeExecutable(path)?.binary ?? path
    }

    public static func isAppServerUnavailable(forExecutable path: String, now: Date = Date()) -> Bool {
        let resolved = resolvedExecutablePath(path)
        return failedAppServerExecutables.withLock { cache in
            var active = false
            for key in [path, resolved] {
                if let expiresAt = cache[key] {
                    if expiresAt > now { active = true } else { cache.removeValue(forKey: key) }
                }
            }
            return active
        }
    }

    static func markAppServerUnavailable(
        forExecutable path: String,
        ttl: TimeInterval = appServerFailureTTL,
        now: Date = Date()
    ) {
        let resolved = resolvedExecutablePath(path)
        let expiresAt = now.addingTimeInterval(ttl)
        failedAppServerExecutables.withLock {
            $0[path] = expiresAt
            $0[resolved] = expiresAt
        }
    }

    static func parseSupportedFeatures(from output: String) -> Set<String> {
        var features: Set<String> = []
        for rawLine in output.components(separatedBy: .newlines) {
            let parts = rawLine.split(whereSeparator: \.isWhitespace)
            guard let name = parts.first, !name.isEmpty else { continue }
            if parts.count >= 2, parts[1].lowercased() == "removed" {
                continue
            }
            features.insert(String(name))
        }
        return features
    }

    static func effectiveDisabledFeatures(supportedFeatures: Set<String>?) -> [String] {
        guard let supportedFeatures, !supportedFeatures.isEmpty else {
            return fallbackLeanDisabledFeatures
        }
        return leanDisabledFeatures.filter { supportedFeatures.contains($0) }
    }

    static func supportedFeatures(
        forExecutable executablePath: String,
        packageRoot: String? = nil,
        extraEnvironment: [String: String] = [:]
    ) -> Set<String>? {
        let resolved = resolvedExecutablePath(executablePath)
        guard let expanded = HarnessDiscovery.expandTildePath(resolved),
            FileManager.default.isExecutableFile(atPath: expanded)
        else {
            return nil
        }
        let cacheKey = SubprocessLifecycle.fileStatStamp(expanded) ?? expanded
        if let cached = supportedFeaturesCache.withLock({ $0[cacheKey] }) {
            switch cached {
            case .advertised(let features): return features
            case .unavailable: return nil
            }
        }
        var env = SubprocessLifecycle.loginEnvironment(base: nil, nonce: nil)
        for (key, value) in extraEnvironment {
            env[key] = value
        }
        if let packageRoot {
            env["CODEX_MANAGED_PACKAGE_ROOT"] = packageRoot
            if !env.keys.contains(where: { $0.hasPrefix("CODEX_MANAGED_BY_") }) {
                env["CODEX_MANAGED_BY_NPM"] = "1"
            }
        }
        let parsed: Set<String>? = {
            guard
                case .success(let child) = SubprocessLifecycle.spawnChild(
                    arguments: [expanded, "features", "list"],
                    environment: env,
                    workingDirectory: nil,
                    pipeStdin: false,
                    separateStderr: true
                )
            else { return nil }
            if let errFD = child.stderr { close(errFD) }
            let handle = FileHandle(fileDescriptor: child.stdout, closeOnDealloc: true)
            let deadline = Date().addingTimeInterval(2.0)
            var data = Data()
            while Date() < deadline {
                var pfd = pollfd(fd: child.stdout, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, 100)
                if ready < 0 { break }
                if ready == 0 { continue }
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
            }
            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
            guard !data.isEmpty else { return nil }
            let output = String(decoding: data, as: UTF8.self)
            let features = parseSupportedFeatures(from: output)
            return features.isEmpty ? nil : features
        }()
        supportedFeaturesCache.withLock {
            $0[cacheKey] = parsed.map(CachedFeatures.advertised) ?? .unavailable
        }
        return parsed
    }

    // MARK: - Actions - App-Server Lifecycle & Turn Execution

    private static func childEnvironment(
        for request: HarnessRequest,
        packageRoot: String?,
        extraEnvironment: [String: String] = [:],
        base: [String: String]? = nil
    ) -> [String: String] {
        var envPairs = SubprocessLifecycle.loginEnvironment(base: base, nonce: request.mcpNonce)
        for (key, value) in extraEnvironment {
            envPairs[key] = value
        }
        if let packageRoot {
            envPairs["CODEX_MANAGED_PACKAGE_ROOT"] = packageRoot
            if !envPairs.keys.contains(where: { $0.hasPrefix("CODEX_MANAGED_BY_") }) {
                envPairs["CODEX_MANAGED_BY_NPM"] = "1"
            }
        }
        return envPairs
    }

    static func isUnsupportedAppServerError(_ message: String) -> Bool {
        let lower = message.lowercased()
        let hasAppServer = lower.contains("app-server")
        guard hasAppServer else { return false }
        return lower.contains("unrecognized subcommand")
            || lower.contains("unknown subcommand")
            || lower.contains("unknown command")
            || lower.contains("invalid choice")
            || lower.contains("invalid subcommand")
            || lower.contains("no such subcommand")
            || lower.contains("unexpected argument")
    }

    static func isAuthError(_ message: String) -> Bool {
        let primary: String
        let stderr: String?
        if let marker = message.range(of: ". stderr: ") {
            primary = String(message[..<marker.lowerBound]).lowercased()
            stderr = String(message[marker.upperBound...]).lowercased()
        } else {
            primary = message.lowercased()
            stderr = nil
        }
        if primary.contains("not logged in")
            || primary.contains("authentication required")
            || primary.contains("not authenticated")
            || primary.contains("unauthenticated")
            || primary.contains("invalid api key")
            || primary.contains("api key is invalid")
            || primary.contains("unauthorized")
        {
            return true
        }
        guard let stderr else { return false }
        return stderr.contains("codex login")
            || stderr.contains("not logged in")
            || stderr.contains("invalid openai api key")
            || stderr.contains("invalid api key")
            || stderr.contains("api key is invalid")
    }

    static func formatAppServerFailureMessage(_ message: String) -> String {
        if isAuthError(message) {
            return "Sign in to Codex with `codex login` or check Settings → Providers."
        }
        return message
    }

    private static func spawnAndStartAppServer(
        executablePath: String,
        packageRoot: String?,
        extraEnvironment: [String: String] = [:],
        codexHome: URL = codexHomeURL(),
        ohmBinaryPath: String,
        ohmMCPBaseArgs: [String],
        request: HarnessRequest,
        key: WarmKey,
        resumeThreadID: String? = nil,
        timeoutSeconds: TimeInterval,
        initialUsage: CodexThreadUsage? = nil,
        handshakePIDBox: LivePIDBox? = nil
    ) -> AppServerStartResult {
        var profileDir: URL?
        var catalogPath: String?
        if request.usesLeanProfile,
            let (dir, path) = writeLeanModelCatalog(codexHome: codexHome)
        {
            profileDir = dir
            catalogPath = path
        }
        func cleanupProfileDir() {
            if let profileDir { SubprocessLifecycle.removePrivateTempDir(profileDir) }
        }
        let args = appServerArguments(
            executablePath: executablePath, ohmBinaryPath: ohmBinaryPath,
            ohmMCPBaseArgs: ohmMCPBaseArgs, request: request, modelCatalogPath: catalogPath,
            packageRoot: packageRoot, extraEnvironment: extraEnvironment, codexHome: codexHome)
        let child: SubprocessLifecycle.PersistentChild
        switch SubprocessLifecycle.spawnPersistentChild(
            arguments: args,
            environment: childEnvironment(for: request, packageRoot: packageRoot, extraEnvironment: extraEnvironment),
            workingDirectory: request.spawnDirectory
        ) {
        case .success(let spawned):
            child = spawned
            handshakePIDBox?.set(spawned.pid)
        case .failure(let error):
            cleanupProfileDir()
            return .failed("posix_spawn failed for codex (\(error.status))")
        }
        defer { handshakePIDBox?.clear(ifMatching: child.pid) }

        func abortHandshake(_ result: AppServerStartResult) -> AppServerStartResult {
            SubprocessLifecycle.closeAndReap(child)
            cleanupProfileDir()
            return result
        }
        func abortWithStderr(
            _ fallback: String,
            clock: ActivityClock,
            classifyUnsupported: Bool = false
        ) -> AppServerStartResult {
            SubprocessLifecycle.closeAndReap(child)
            cleanupProfileDir()
            if let timeoutReason = clock.timeoutReason {
                return .failed(ActivityClock.timeoutMessage(agentName: "Codex", reason: timeoutReason))
            }
            let message = child.stderr.annotate(fallback)
            if classifyUnsupported && isUnsupportedAppServerError(message) {
                return .unsupported(message)
            }
            return .failed(message)
        }
        if Task.isCancelled { return abortHandshake(.failed("Cancelled")) }

        var buffer = LineBuffer()
        let clock = ActivityClock()
        let watchdog = clock.startWatchdog(timeoutSeconds: timeoutSeconds) {
            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
        }
        defer { watchdog.cancel() }

        guard
            SubprocessLifecycle.writeJSONLine(
                [
                    "jsonrpc": "2.0", "id": 1, "method": "initialize",
                    "params": [
                        "clientInfo": ["name": "ohm", "title": "Ohm", "version": "1.0.0"],
                        "capabilities": ["experimentalApi": true],
                    ],
                ], to: child.inWriteFD)
        else {
            return abortWithStderr(
                "codex app-server exited before initialize response", clock: clock, classifyUnsupported: true)
        }

        var initialized = false
        while !Task.isCancelled, let line = buffer.next(from: child.outReadFD, clock: clock) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let id = obj["id"] as? Int, id == 1 {
                if let err = obj["error"] as? [String: Any] {
                    let message = (err["message"] as? String) ?? "codex app-server initialize failed"
                    return abortWithStderr(message, clock: clock, classifyUnsupported: true)
                }
                if obj["error"] != nil {
                    return abortWithStderr(
                        "codex app-server initialize failed", clock: clock, classifyUnsupported: true)
                }
                initialized = true
                break
            }
        }
        guard initialized else {
            return abortWithStderr(
                "codex app-server exited before initialize response", clock: clock, classifyUnsupported: true)
        }
        guard
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "method": "initialized", "params": [:]], to: child.inWriteFD)
        else {
            return abortWithStderr("codex app-server exited after initialize", clock: clock)
        }

        let (threadMethod, threadParams) = appServerThreadParams(
            request: request,
            baseInstructions: key.baseInstructions,
            resumeThreadID: resumeThreadID
        )

        guard
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "id": 2, "method": threadMethod, "params": threadParams], to: child.inWriteFD)
        else {
            return abortWithStderr("codex app-server exited before \(threadMethod) response", clock: clock)
        }

        var threadID = ""
        var resolvedModel: String?
        while !Task.isCancelled, let line = buffer.next(from: child.outReadFD, clock: clock) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let id = obj["id"] as? Int, id == 2 {
                if let err = obj["error"] as? [String: Any] {
                    let message = (err["message"] as? String) ?? "\(threadMethod) failed"
                    if threadMethod == "thread/resume" {
                        return abortHandshake(.resumeFailed(message))
                    }
                    return abortWithStderr(message, clock: clock)
                }
                let result = obj["result"] as? [String: Any]
                let thread = result?["thread"] as? [String: Any]
                threadID = (thread?["id"] as? String) ?? ""
                resolvedModel = ((result?["model"] as? String) ?? (thread?["model"] as? String))?.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                break
            }
        }
        guard !threadID.isEmpty else {
            return abortWithStderr("codex app-server exited before \(threadMethod) response", clock: clock)
        }

        return .started(
            WarmAppServerSession(
                child: child,
                readBuffer: buffer,
                profileTempDir: profileDir,
                threadID: threadID,
                approvalPolicy: key.approvalPolicy,
                resolvedModel: resolvedModel?.isEmpty == true ? nil : resolvedModel,
                nextRPCID: 3,
                threadUsage: initialUsage,
                key: key
            ))
    }

    static let supportedApprovalMethods: Set<String> = [
        "item/commandExecution/requestApproval",
        "item/fileChange/requestApproval",
    ]

    static func desiredApprovalPolicy(for request: HarnessRequest) -> String {
        if request.effectivePermissionMode == .guardMode,
            !request.policyContext.isPrivateSpace,
            request.policyContext.trustDialMode != .look,
            request.policyContext.approvalHandler != nil
        {
            return "on-request"
        }
        return "never"
    }

    private static func isOhmMCPApproval(_ params: [String: Any]?) -> Bool {
        guard let params else { return false }
        for key in ["server", "serverName", "ServerName"] {
            if let v = (params[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                v == "ohm"
            {
                return true
            }
        }
        return false
    }

    private static func sanitizedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = ApprovalTextSanitizer.sanitize(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private static func extractCommand(from params: [String: Any]?) -> String? {
        guard let params else { return nil }
        if let command = sanitizedNonEmpty(params["command"] as? String) {
            return command
        }
        if let args = params["command"] as? [String],
            let joined = sanitizedNonEmpty(args.joined(separator: " "))
        {
            return joined
        }
        if let argv = params["argv"] as? [String],
            let joined = sanitizedNonEmpty(argv.joined(separator: " "))
        {
            return joined
        }
        if let parsed = params["parsedCmd"] as? String,
            let clean = sanitizedNonEmpty(parsed)
        {
            return clean
        }
        if let parsedArgs = params["parsedCmd"] as? [String],
            let joined = sanitizedNonEmpty(parsedArgs.joined(separator: " "))
        {
            return joined
        }
        if let parsedDict = params["parsedCmd"] as? [String: Any] {
            if let cmd = sanitizedNonEmpty((parsedDict["cmd"] as? String) ?? (parsedDict["command"] as? String)) {
                return cmd
            }
            if let argv = parsedDict["argv"] as? [String],
                let joined = sanitizedNonEmpty(argv.joined(separator: " "))
            {
                return joined
            }
        }
        if let parsedList = params["parsedCmd"] as? [[String: Any]] {
            let parts = parsedList.compactMap { entry in
                sanitizedNonEmpty((entry["cmd"] as? String) ?? (entry["command"] as? String))
            }
            if !parts.isEmpty {
                return parts.joined(separator: " && ")
            }
        }
        return nil
    }

    private static func extractFileChanges(from params: [String: Any]?) -> [String] {
        guard let params else { return [] }
        var items: [String] = []
        var seen: Set<String> = []
        func appendUnique(_ value: String?) {
            guard let clean = sanitizedNonEmpty(value), seen.insert(clean).inserted else { return }
            items.append(clean)
        }
        func appendPathEntry(_ entry: [String: Any]) {
            guard let path = sanitizedNonEmpty((entry["path"] as? String) ?? (entry["filePath"] as? String)) else {
                return
            }
            if let kind = sanitizedNonEmpty((entry["kind"] as? String) ?? (entry["type"] as? String)) {
                appendUnique("\(kind) \(path)")
            } else {
                appendUnique(path)
            }
        }
        if let changes = params["changes"] as? [[String: Any]] {
            for entry in changes { appendPathEntry(entry) }
        } else if let changesMap = params["changes"] as? [String: Any] {
            for key in changesMap.keys.sorted() { appendUnique(key) }
        } else if let changesList = params["changes"] as? [String] {
            for item in changesList { appendUnique(item) }
        }
        if let files = params["files"] as? [String] {
            for item in files { appendUnique(item) }
        } else if let fileDicts = params["files"] as? [[String: Any]] {
            for entry in fileDicts { appendPathEntry(entry) }
        }
        appendUnique(params["path"] as? String)
        appendUnique(params["filePath"] as? String)
        appendUnique(params["grantRoot"] as? String)
        return items
    }

    private static func makeApprovalRequest(method: String, params: [String: Any]?) -> AgentApprovalRequest? {
        guard supportedApprovalMethods.contains(method) else { return nil }
        let explicitTool = ["toolName", "tool"].compactMap { key in
            sanitizedNonEmpty(params?[key] as? String)
        }.first

        switch method {
        case "item/commandExecution/requestApproval":
            guard let command = extractCommand(from: params) else { return nil }
            let toolName = String((explicitTool ?? "command").prefix(64))
            let summary = "Run command (outside sandbox): \(ApprovalTextSanitizer.bounded(command, limit: 180))"
            let cwd = sanitizedNonEmpty(params?["cwd"] as? String)
            let detailSource = cwd.map { "\(command)\ncwd: \($0)" } ?? command
            return AgentApprovalRequest(
                toolName: toolName,
                domain: "",
                actionSummary: summary,
                reversibility: .irreversible,
                detail: ApprovalTextSanitizer.bounded(detailSource, limit: 16_000),
                kind: .command, isSwitchedOff: true
            )

        case "item/fileChange/requestApproval":
            let changes = extractFileChanges(from: params)
            guard !changes.isEmpty else { return nil }
            let toolName = String((explicitTool ?? "file_change").prefix(64))
            let headline =
                changes.count == 1
                ? changes[0]
                : "\(changes.count) files: \(changes.joined(separator: ", "))"
            let summary = "Modify files: \(ApprovalTextSanitizer.bounded(headline, limit: 180))"
            return AgentApprovalRequest(
                toolName: toolName,
                domain: "",
                actionSummary: summary,
                reversibility: .irreversible,
                detail: ApprovalTextSanitizer.bounded(changes.joined(separator: "\n"), limit: 16_000),
                kind: .command, isSwitchedOff: true
            )

        default:
            return nil
        }
    }

    /// Runs one `app-server` turn off the actor so `stop()` / Kill Switch never blocks behind `read()`.
    private nonisolated static func runAppServerTurn(
        warm: inout WarmAppServerSession,
        request: HarnessRequest,
        idleTimeout: TimeInterval,
        turnBox: ActiveTurnBox,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async -> (didDispatch: Bool, succeeded: Bool, sawTurnCompleted: Bool) {
        let rpcID = warm.nextRPCID
        // Reserve rpcID + 1 for a potential turn/interrupt request.
        warm.nextRPCID += 2
        let turnParams = appServerTurnStartParams(threadID: warm.threadID, request: request)
        guard !Task.isCancelled,
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "id": rpcID, "method": "turn/start", "params": turnParams], to: warm.child.inWriteFD)
        else { return (false, false, false) }

        var emittedModel = (request.model?.isEmpty == false ? request.model : nil) ?? warm.resolvedModel
        if let emittedModel, !emittedModel.isEmpty { continuation.yield(.modelResolved(emittedModel)) }

        let warmPID = warm.child.pid
        var turnBaseline = warm.threadUsage
        var latestLastUsage: CodexThreadUsage?
        var latestTotalUsage: CodexThreadUsage?
        var turnState = AppServerTurnState()
        var sawFailure = false
        var sawTurnCompleted = false
        var turnErrorMessage: String?

        let clock = ActivityClock()
        let watchdog = clock.startWatchdog(
            timeoutSeconds: idleTimeout,
            isBusy: request.isToolCallBusy,
            isWaitingForPerson: request.isWaitingForPerson
        ) {
            SubprocessLifecycle.terminateProcessGroup(pid: warmPID)
        }
        defer { watchdog.cancel() }

        while !Task.isCancelled, let line = warm.readBuffer.next(from: warm.child.outReadFD, clock: clock) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }

            if let reqMethod = obj["method"] as? String, let reqID = obj["id"] {
                let reply: [String: Any]
                if reqMethod.contains("requestApproval") {
                    let reqParams = obj["params"] as? [String: Any]
                    let accept: Bool
                    if request.effectivePermissionMode == .fullAccess {
                        accept = true
                    } else if !Self.supportedApprovalMethods.contains(reqMethod) {
                        accept = reqMethod.lowercased().contains("mcp") && isOhmMCPApproval(reqParams)
                    } else if !request.policyContext.isPrivateSpace,
                        request.policyContext.trustDialMode != .look,
                        let handler = request.policyContext.approvalHandler,
                        let approval = Self.makeApprovalRequest(method: reqMethod, params: reqParams)
                    {
                        let allowed = await clock.withWatchdogPaused { await handler(approval) }
                        accept = allowed && !Task.isCancelled
                    } else {
                        accept = false
                    }
                    reply = ["jsonrpc": "2.0", "id": reqID, "result": ["decision": accept ? "accept" : "decline"]]
                } else {
                    reply = [
                        "jsonrpc": "2.0", "id": reqID,
                        "error": ["code": -32601, "message": "Unsupported: \(reqMethod)"],
                    ]
                }
                _ = SubprocessLifecycle.writeJSONLine(reply, to: warm.child.inWriteFD)
                continue
            }

            if let id = obj["id"] as? Int, id == rpcID {
                if let err = obj["error"] as? [String: Any] {
                    continuation.yield(
                        .failed(message: (err["message"] as? String) ?? "codex app-server turn/start failed"))
                    return (true, false, false)
                }
                if let result = obj["result"] as? [String: Any],
                    let turn = result["turn"] as? [String: Any],
                    let turnID = (turn["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !turnID.isEmpty
                {
                    turnBox.setTurnID(turnID)
                }
                continue
            }

            let method = (obj["method"] as? String) ?? ""
            let params = obj["params"] as? [String: Any]
            switch method {
            case "turn/started", "model/rerouted":
                let turn = params?["turn"] as? [String: Any]
                if method == "turn/started",
                    let turnID = ((turn?["id"] as? String) ?? (params?["turnId"] as? String))?.trimmingCharacters(
                        in: .whitespacesAndNewlines),
                    !turnID.isEmpty
                {
                    turnBox.setTurnID(turnID)
                }
                let rawModel =
                    (params?["toModel"] as? String) ?? (turn?["model"] as? String) ?? (params?["model"] as? String)
                if let model = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !model.isEmpty, model != emittedModel
                {
                    emittedModel = model
                    continuation.yield(.modelResolved(model))
                }
            case "item/started", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta",
                "item/agentMessage/delta", "item/completed":
                for event in turnState.processNotification(method: method, params: params) {
                    continuation.yield(event)
                }
            case "thread/tokenUsage/updated":
                if let tokenUsage = params?["tokenUsage"] as? [String: Any] {
                    var stepLast: CodexThreadUsage?
                    if let last = tokenUsage["last"] as? [String: Any] {
                        stepLast = CodexThreadUsage(
                            inputTokens: (last["inputTokens"] as? Int) ?? 0,
                            outputTokens: (last["outputTokens"] as? Int) ?? 0)
                        latestLastUsage = stepLast
                    }
                    if let total = tokenUsage["total"] as? [String: Any] {
                        let totalUsage = CodexThreadUsage(
                            inputTokens: (total["inputTokens"] as? Int) ?? 0,
                            outputTokens: (total["outputTokens"] as? Int) ?? 0)
                        latestTotalUsage = totalUsage
                        if turnBaseline == nil, let stepLast {
                            turnBaseline = CodexThreadUsage(
                                inputTokens: max(0, totalUsage.inputTokens - stepLast.inputTokens),
                                outputTokens: max(0, totalUsage.outputTokens - stepLast.outputTokens))
                        }
                    }
                }
            case "turn/completed":
                sawTurnCompleted = true
                if let turn = params?["turn"] as? [String: Any],
                    let status = turn["status"] as? String,
                    status == "failed" || status == "interrupted"
                {
                    sawFailure = true
                    let fallback = status == "interrupted" ? "codex turn interrupted" : "codex turn failed"
                    turnErrorMessage = ((turn["error"] as? [String: Any])?["message"] as? String) ?? fallback
                }
            case "error":
                if let msg = (params?["error"] as? [String: Any])?["message"] as? String, !msg.isEmpty {
                    turnErrorMessage = msg
                }
            default:
                break
            }
            if sawTurnCompleted { break }
        }

        if let latestTotalUsage {
            warm.threadUsage = latestTotalUsage
            let turnDelta = CodexThreadUsage.turnDelta(reported: latestTotalUsage, baseline: turnBaseline)
            continuation.yield(
                .usage(inputTokens: turnDelta.inputTokens, outputTokens: turnDelta.outputTokens, costMicros: 0))
        } else if let latestLastUsage {
            continuation.yield(
                .usage(
                    inputTokens: latestLastUsage.inputTokens, outputTokens: latestLastUsage.outputTokens, costMicros: 0)
            )
        }

        if Task.isCancelled { return (true, false, sawTurnCompleted) }
        if sawFailure {
            continuation.yield(.failed(message: turnErrorMessage ?? "codex turn failed"))
            return (true, false, sawTurnCompleted)
        }
        guard sawTurnCompleted else {
            let message =
                if let timeoutReason = clock.timeoutReason {
                    ActivityClock.timeoutMessage(agentName: "Codex", reason: timeoutReason)
                } else {
                    warm.child.stderr.annotate("codex app-server exited before turn.completed")
                }
            continuation.yield(.failed(message: message))
            return (true, false, false)
        }
        continuation.yield(.completed(finalText: turnState.finalText))
        return (true, true, true)
    }

    struct AppServerTurnState {
        var finalText = ""
        var commentaryItemIDs: Set<String> = []
        var streamableItemIDs: Set<String> = []
        var streamedItemIDs: Set<String> = []
        var streamedAnswerTextByItemID: [String: String] = [:]
        var streamedReasoningItemIDs: Set<String> = []
        var streamedCommentaryByItemID: [String: String] = [:]
        var bufferedDeltasByItemID: [String: String] = [:]
        var lastReasoningSummaryIndexByItemID: [String: Int] = [:]
        private var hasEmittedReasoning = false
        private var reasoningEndsWithNewline = false

        private mutating func emitCommentary(_ text: String, itemID: String) -> [HarnessEvent] {
            guard !text.isEmpty else { return [] }
            let prev = streamedCommentaryByItemID[itemID, default: ""]
            let out =
                (prev.isEmpty && hasEmittedReasoning && !reasoningEndsWithNewline && !text.hasPrefix("\n"))
                ? "\n\n\(text)" : text
            streamedCommentaryByItemID[itemID, default: ""].append(text)
            if !itemID.isEmpty { streamedReasoningItemIDs.insert(itemID) }
            hasEmittedReasoning = true
            reasoningEndsWithNewline = out.hasSuffix("\n")
            return [.reasoningDelta(out)]
        }

        mutating func processNotification(method: String, params: [String: Any]?) -> [HarnessEvent] {
            switch method {
            case "item/started":
                guard let item = params?["item"] as? [String: Any] else { return [] }
                let itemType = (item["type"] as? String) ?? ""
                let itemID = (item["id"] as? String) ?? UUID().uuidString
                if let detail = CodexHarness.codexToolDetail(itemType: itemType, item: item) {
                    finalText = ""
                    bufferedDeltasByItemID.removeAll()
                    return [
                        .toolCallStarted(name: detail.name, callID: itemID),
                        .toolCallDetail(
                            callID: itemID, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: item)),
                    ]
                } else if itemType == "agentMessage" {
                    let phase = item["phase"] as? String
                    if phase == "commentary" {
                        commentaryItemIDs.insert(itemID)
                        if let buffered = bufferedDeltasByItemID.removeValue(forKey: itemID), !buffered.isEmpty {
                            return emitCommentary(buffered, itemID: itemID)
                        }
                    } else if phase == nil || phase == "final_answer" || phase == "partial_answer" {
                        streamableItemIDs.insert(itemID)
                        if let buffered = bufferedDeltasByItemID.removeValue(forKey: itemID), !buffered.isEmpty {
                            let sep =
                                (!finalText.isEmpty && !finalText.hasSuffix("\n") && !buffered.hasPrefix("\n"))
                                ? "\n\n" : ""
                            let out = sep + buffered
                            streamedItemIDs.insert(itemID)
                            streamedAnswerTextByItemID[itemID, default: ""].append(buffered)
                            finalText.append(out)
                            return [.textDelta(out)]
                        }
                    }
                }
                return []

            case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
                guard let delta = params?["delta"] as? String, !delta.isEmpty else { return [] }
                let itemID = (params?["itemId"] as? String) ?? ""
                if !itemID.isEmpty { streamedReasoningItemIDs.insert(itemID) }
                var out = delta
                if method == "item/reasoning/summaryTextDelta",
                    let summaryIndex = (params?["summaryIndex"] as? Int) ?? (params?["summary_index"] as? Int)
                {
                    let key = itemID.isEmpty ? "__default__" : itemID
                    if let prev = lastReasoningSummaryIndexByItemID[key], summaryIndex > prev, !delta.hasPrefix("\n") {
                        out = "\n\n\(delta)"
                    }
                    lastReasoningSummaryIndexByItemID[key] = summaryIndex
                }
                hasEmittedReasoning = true
                reasoningEndsWithNewline = out.hasSuffix("\n")
                return [.reasoningDelta(out)]

            case "item/agentMessage/delta":
                guard let delta = params?["delta"] as? String, !delta.isEmpty else { return [] }
                let itemID = (params?["itemId"] as? String) ?? ""
                if !itemID.isEmpty && commentaryItemIDs.contains(itemID) {
                    return emitCommentary(delta, itemID: itemID)
                }
                if !itemID.isEmpty && !streamableItemIDs.contains(itemID) {
                    bufferedDeltasByItemID[itemID, default: ""].append(delta)
                    return []
                }
                let needsJoin =
                    !itemID.isEmpty && !streamedItemIDs.contains(itemID)
                    && !finalText.isEmpty && !finalText.hasSuffix("\n") && !delta.hasPrefix("\n")
                let out = needsJoin ? "\n\n\(delta)" : delta
                if !itemID.isEmpty {
                    streamedItemIDs.insert(itemID)
                    streamedAnswerTextByItemID[itemID, default: ""].append(delta)
                }
                finalText.append(out)
                return [.textDelta(out)]

            case "item/completed":
                guard let item = params?["item"] as? [String: Any] else { return [] }
                let itemType = (item["type"] as? String) ?? ""
                let itemID = (item["id"] as? String) ?? ""
                if let detail = CodexHarness.codexToolDetail(itemType: itemType, item: item) {
                    let status = ((item["status"] as? String) ?? "").lowercased()
                    let exitCode = (item["exitCode"] as? Int) ?? (item["exit_code"] as? Int) ?? 0
                    let isFailed = status == "failed" || exitCode != 0 || CodexHarness.codexItemHasError(item)
                    return [
                        .toolCallFinished(
                            name: detail.name, callID: itemID, isError: isFailed,
                            failure: isFailed ? HarnessEvent.failureText(item["error"] ?? item["result"]) : nil),
                        .toolCallDetail(
                            callID: itemID, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: item)),
                    ]
                } else if itemType == "reasoning" {
                    if !streamedReasoningItemIDs.contains(itemID), let text = CodexHarness.reasoningText(from: item) {
                        hasEmittedReasoning = true
                        reasoningEndsWithNewline = text.hasSuffix("\n")
                        return [.reasoningDelta(text)]
                    }
                } else if itemType == "agentMessage" {
                    let phase = item["phase"] as? String
                    let buffered = bufferedDeltasByItemID.removeValue(forKey: itemID) ?? ""
                    if phase == "commentary" || commentaryItemIDs.contains(itemID) {
                        let commentaryText =
                            (item["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? buffered
                        // Already streamed into `finalText` because `item/started` omitted `phase`:
                        // append any unseen suffix once without duplicating already-streamed text.
                        if !itemID.isEmpty, let streamedAnswer = streamedAnswerTextByItemID[itemID] {
                            guard !commentaryText.isEmpty, commentaryText.hasPrefix(streamedAnswer) else { return [] }
                            let suffix = String(commentaryText.dropFirst(streamedAnswer.count))
                            guard !suffix.isEmpty else { return [] }
                            streamedAnswerTextByItemID[itemID] = commentaryText
                            finalText.append(suffix)
                            return [.textDelta(suffix)]
                        }
                        guard !commentaryText.isEmpty else { return [] }
                        let streamed = streamedCommentaryByItemID[itemID, default: ""]
                        if streamed.isEmpty {
                            return emitCommentary(commentaryText, itemID: itemID)
                        } else if commentaryText.hasPrefix(streamed) {
                            let suffix = String(commentaryText.dropFirst(streamed.count))
                            return emitCommentary(suffix, itemID: itemID)
                        }
                        return []
                    }
                    if !streamedItemIDs.contains(itemID) {
                        let completedText = (item["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? buffered
                        if !completedText.isEmpty {
                            let delta = finalText.isEmpty ? completedText : "\n\n\(completedText)"
                            finalText.append(delta)
                            if !itemID.isEmpty { streamedAnswerTextByItemID[itemID] = completedText }
                            return [.textDelta(delta)]
                        }
                    }
                }
                return []

            default:
                return []
            }
        }
    }

    // MARK: - Actions - Arguments & Lean Profile

    public static func combinedPrompt(for request: HarnessRequest) -> String {
        if let systemPrompt = request.resolvedSystemInstructions?.trimmingCharacters(in: .whitespacesAndNewlines),
            !systemPrompt.isEmpty
        {
            return "\(systemPrompt)\n\n\(request.prompt)"
        }
        return request.prompt
    }

    private static func appendLeanGuardOverrides(
        to args: inout [String],
        modelCatalogPath: String?,
        executablePath: String,
        packageRoot: String?,
        extraEnvironment: [String: String],
        isAppServer: Bool
    ) {
        let supported = supportedFeatures(
            forExecutable: executablePath,
            packageRoot: packageRoot,
            extraEnvironment: extraEnvironment
        )
        for feature in effectiveDisabledFeatures(supportedFeatures: supported) {
            args.append(contentsOf: ["--disable", feature])
        }
        for override in leanConfigOverrides { args.append(contentsOf: ["-c", override]) }
        if isAppServer, supported != nil {
            for override in optionalAppServerConfigOverrides { args.append(contentsOf: ["-c", override]) }
        }
        if let catalog = modelCatalogPath {
            args.append(contentsOf: ["-c", "model_catalog_json=\(tomlQuotedString(catalog))"])
        }
    }

    private static func appendExternalMCPServersOff(to args: inout [String], codexHome: URL) {
        for server in configuredExternalMCPServerNames(configURL: codexHome.appendingPathComponent("config.toml")) {
            args.append(contentsOf: ["-c", "mcp_servers.\(server).enabled=false"])
        }
    }

    private static func appendMCPConfigOverrides(
        to args: inout [String],
        ohmBinaryPath: String,
        ohmMCPBaseArgs: [String],
        socketPath: String,
        nonce: String?,
        codexHome: URL = codexHomeURL()
    ) {
        var mcpArgs = ohmMCPBaseArgs + ["--socket", socketPath]
        if let nonce, !nonce.isEmpty { mcpArgs.append(contentsOf: ["--nonce", nonce]) }
        appendExternalMCPServersOff(to: &args, codexHome: codexHome)
        args.append(contentsOf: [
            "-c", "mcp_servers.ohm.command=\(tomlQuotedString(ohmBinaryPath))",
            "-c", "mcp_servers.ohm.args=\(jsonStringArray(mcpArgs))",
            // A tool call can wait a day for the person's answer.
            "-c", "mcp_servers.ohm.tool_timeout_sec=86400",
        ])
        for tool in AgentToolCatalog.askMCPTools {
            args.append(contentsOf: ["-c", "mcp_servers.ohm.tools.\(tool.name).approval_mode=\"approve\""])
        }
    }

    public static func appServerArguments(
        executablePath: String,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        request: HarnessRequest,
        modelCatalogPath: String? = nil,
        packageRoot: String? = nil,
        extraEnvironment: [String: String] = [:],
        codexHome: URL? = nil
    ) -> [String] {
        let resolvedCodexHome = codexHome ?? codexHomeURL(extraEnvironment: extraEnvironment)
        var args = [executablePath, "app-server", "--listen", "stdio://"]
        if request.usesLeanProfile {
            appendLeanGuardOverrides(
                to: &args,
                modelCatalogPath: modelCatalogPath,
                executablePath: executablePath,
                packageRoot: packageRoot,
                extraEnvironment: extraEnvironment,
                isAppServer: true
            )
        }
        if request.forbidsTools {
            appendExternalMCPServersOff(to: &args, codexHome: resolvedCodexHome)
        } else if let socketPath = request.mcpSocketPath, !socketPath.isEmpty {
            appendMCPConfigOverrides(
                to: &args, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                socketPath: socketPath, nonce: request.mcpNonce, codexHome: resolvedCodexHome)
        }
        return args
    }

    public static func buildArguments(
        executablePath: String,
        mode: CodexTransportMode = .execJSON,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        request: HarnessRequest,
        leanProfile: CodexLeanProfile? = nil,
        overrideResumeID: String? = nil,
        packageRoot: String? = nil,
        extraEnvironment: [String: String] = [:],
        codexHome: URL? = nil
    ) -> [String] {
        let resolvedCodexHome = codexHome ?? codexHomeURL(extraEnvironment: extraEnvironment)
        if mode == .appServer {
            return appServerArguments(
                executablePath: executablePath, ohmBinaryPath: ohmBinaryPath,
                ohmMCPBaseArgs: ohmMCPBaseArgs, request: request, modelCatalogPath: leanProfile?.modelCatalogPath,
                packageRoot: packageRoot, extraEnvironment: extraEnvironment, codexHome: resolvedCodexHome)
        }
        let resumeID = overrideResumeID ?? request.resumeSessionID
        let isResuming = !(resumeID ?? "").isEmpty
        var args = [executablePath, "exec"]
        if isResuming { args.append("resume") }
        args.append(contentsOf: [
            "--json", "--skip-git-repo-check",
            "-c", "model_reasoning_effort=\(tomlQuotedString(request.reasoningEffort.codexValue))",
        ])
        if request.fastMode {
            args.append(contentsOf: ["-c", "service_tier=\"\(request.fastTierID ?? "priority")\""])
        }
        if !request.persistSession && !isResuming { args.append("--ephemeral") }
        if request.effectivePermissionMode == .fullAccess {
            args.append("--dangerously-bypass-approvals-and-sandbox")
        } else {
            args.append(contentsOf: isResuming ? ["-c", "sandbox_mode=\"read-only\""] : ["--sandbox", "read-only"])
            if request.usesLeanProfile {
                appendLeanGuardOverrides(
                    to: &args,
                    modelCatalogPath: leanProfile?.modelCatalogPath,
                    executablePath: executablePath,
                    packageRoot: packageRoot,
                    extraEnvironment: extraEnvironment,
                    isAppServer: false
                )
                if let leanProfile {
                    args.append(contentsOf: [
                        "-c", "model_instructions_file=\(tomlQuotedString(leanProfile.instructionsPath))",
                    ])
                }
            }
        }
        if let model = request.model, !model.isEmpty { args.append(contentsOf: ["--model", model]) }
        if !isResuming { args.append(contentsOf: ["-C", request.spawnDirectory.path]) }
        if let socketPath = request.mcpSocketPath, !socketPath.isEmpty {
            appendMCPConfigOverrides(
                to: &args, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                socketPath: socketPath, nonce: request.mcpNonce, codexHome: resolvedCodexHome)
        } else if request.forbidsTools {
            appendExternalMCPServersOff(to: &args, codexHome: resolvedCodexHome)
        }
        if let resumeID, !resumeID.isEmpty {
            args.append(contentsOf: [resumeID, request.prompt])
        } else {
            args.append(leanProfile == nil ? combinedPrompt(for: request) : request.prompt)
        }
        return args
    }

    private static func cachedLeanModelCatalog(codexHome: URL) -> Data? {
        let cacheURL = codexHome.appendingPathComponent("models_cache.json")
        var st = stat()
        guard stat(cacheURL.path, &st) == 0 else { return nil }
        let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        let size = Int64(st.st_size)

        if let hit = catalogCache.withLock({ entry -> Data? in
            guard let entry, entry.path == cacheURL.path, entry.modifiedTime == mtime, entry.fileSize == size else {
                return nil
            }
            return entry.catalogData
        }) {
            return hit
        }

        guard let cache = try? Data(contentsOf: cacheURL), let catalog = leanModelCatalog(fromCache: cache) else {
            return nil
        }
        catalogCache.withLock {
            $0 = CatalogCacheEntry(path: cacheURL.path, modifiedTime: mtime, fileSize: size, catalogData: catalog)
        }
        return catalog
    }

    static func appServerThreadParams(
        request: HarnessRequest,
        baseInstructions: String?,
        resumeThreadID: String?
    ) -> (method: String, params: [String: Any]) {
        var threadParams: [String: Any] = [
            "cwd": request.spawnDirectory.path,
            "sandbox": request.effectivePermissionMode == .fullAccess ? "danger-full-access" : "read-only",
            "approvalPolicy": desiredApprovalPolicy(for: request),
        ]
        if let model = request.model, !model.isEmpty { threadParams["model"] = model }
        if let base = baseInstructions, !base.isEmpty { threadParams["baseInstructions"] = base }
        if let resumeID = resumeThreadID, !resumeID.isEmpty {
            threadParams["threadId"] = resumeID
            return ("thread/resume", threadParams)
        }
        threadParams["ephemeral"] = !request.persistSession
        threadParams["config"] = [
            "features.concurrent_reasoning_summaries": true,
            "model_reasoning_summary": "auto",
        ]
        return ("thread/start", threadParams)
    }

    static func appServerTurnStartParams(threadID: String, request: HarnessRequest) -> [String: Any] {
        var turnParams: [String: Any] = [
            "threadId": threadID,
            "input": [["type": "text", "text": request.userMessageForPersistentTurn]],
            "effort": request.reasoningEffort.codexValue,
            "summary": "auto",
        ]
        if request.fastMode {
            turnParams["serviceTierForTurn"] = request.fastTierID ?? "priority"
        }
        if let model = request.model, !model.isEmpty {
            turnParams["model"] = model
        }
        return turnParams
    }

    private static func writeLeanModelCatalog(codexHome: URL = codexHomeURL()) -> (URL, String)? {
        guard let catalog = cachedLeanModelCatalog(codexHome: codexHome),
            let dir = try? SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-codex")
        else { return nil }
        guard let fileURL = try? SubprocessLifecycle.writePrivateFile(catalog, named: "model-catalog.json", in: dir)
        else {
            SubprocessLifecycle.removePrivateTempDir(dir)
            return nil
        }
        return (dir, fileURL.path)
    }

    static func writeLeanProfile(
        instructions: String,
        codexHome: URL = codexHomeURL()
    ) throws -> (URL, CodexLeanProfile) {
        let dir = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-codex")
        let instructionsURL = try SubprocessLifecycle.writePrivateFile(
            Data(instructions.utf8), named: "instructions.md", in: dir)
        var catalogPath: String?
        if let catalog = cachedLeanModelCatalog(codexHome: codexHome) {
            catalogPath = try? SubprocessLifecycle.writePrivateFile(catalog, named: "model-catalog.json", in: dir).path
        }
        return (dir, CodexLeanProfile(instructionsPath: instructionsURL.path, modelCatalogPath: catalogPath))
    }

    /// The models Codex offers this account, from the catalog it keeps in its own folder.
    static func listedModels(codexHome: URL = codexHomeURL()) -> [HarnessListedModel] {
        struct Catalog: Decodable {
            struct Model: Decodable {
                enum CodingKeys: String, CodingKey {
                    case slug, description, visibility
                    case displayName = "display_name"
                    case inputs = "input_modalities"
                    case efforts = "supported_reasoning_levels"
                    case defaultEffort = "default_reasoning_level"
                    case speeds = "additional_speed_tiers"
                }
                struct Effort: Decodable { let effort: String }

                let slug: String
                let displayName: String?
                let description: String?
                let visibility: String?
                let inputs: [String]?
                let efforts: [Effort]?
                let defaultEffort: String?
                let speeds: [String]?
            }
            let models: [Model]
        }
        guard let data = try? Data(contentsOf: codexHome.appendingPathComponent("models_cache.json")),
            let catalog = try? JSONDecoder().decode(Catalog.self, from: data)
        else { return [] }
        return catalog.models
            .filter { $0.visibility ?? "list" == "list" && $0.inputs?.contains("text") != false }
            .map { model in
                // Codex writes "GPT-6.1-Sol" beside "GPT-6.1 Terra".
                let name = (model.displayName ?? model.slug).replacing(/(\d)-([A-Z])/) { "\($0.output.1) \($0.output.2)" }
                return HarnessListedModel(
                    id: model.slug, name: name, summary: model.description ?? "",
                    efforts: model.efforts?.map(\.effort) ?? [], defaultEffort: model.defaultEffort,
                    supportsFast: model.speeds?.contains("fast"))
            }
    }

    static func leanModelCatalog(fromCache data: Data) -> Data? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let models = root["models"] as? [[String: Any]], !models.isEmpty
        else { return nil }
        let lean: [[String: Any]] = models.map { model in
            var model = model
            model["tool_mode"] = "direct"
            model["supports_search_tool"] = false
            model["experimental_supported_tools"] = [String]()
            model.removeValue(forKey: "multi_agent_version")
            model.removeValue(forKey: "apply_patch_tool_type")
            return model
        }
        return try? JSONSerialization.data(withJSONObject: ["models": lean], options: [.withoutEscapingSlashes])
    }

    static func codexHomeURL(extraEnvironment: [String: String] = [:]) -> URL {
        if let home = HarnessDiscovery.expandTildePath(extraEnvironment["CODEX_HOME"]) {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        if let home = HarnessDiscovery.expandTildePath(ProcessInfo.processInfo.environment["CODEX_HOME"]) {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    static func resolveNativeExecutable(_ path: String) -> (binary: String, packageRoot: String)? {
        guard let real = realpath(path, nil) else { return nil }
        let resolved = String(cString: real)
        free(real)
        guard resolved.hasSuffix("/bin/codex.js") else { return nil }
        let packageRoot = URL(fileURLWithPath: resolved).deletingLastPathComponent().deletingLastPathComponent()
        #if arch(arm64)
            let (platformPackage, triple) = ("codex-darwin-arm64", "aarch64-apple-darwin")
        #else
            let (platformPackage, triple) = ("codex-darwin-x64", "x86_64-apple-darwin")
        #endif
        let candidates = [
            packageRoot.appendingPathComponent("node_modules/@openai/\(platformPackage)/vendor/\(triple)/bin/codex"),
            packageRoot.deletingLastPathComponent().appendingPathComponent(
                "\(platformPackage)/vendor/\(triple)/bin/codex"),
            packageRoot.appendingPathComponent("vendor/\(triple)/codex/codex"),
        ]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            return nil
        }
        return (binary.path, packageRoot.path)
    }

    public static func configuredExternalMCPServerNames(configURL: URL? = nil) -> [String] {
        let resolvedURL = configURL ?? codexHomeURL().appendingPathComponent("config.toml")
        guard let raw = try? String(contentsOf: resolvedURL, encoding: .utf8) else { return [] }
        var seen: Set<String> = []
        var names: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[mcp_servers."), trimmed.hasSuffix("]") else { continue }
            let inner = String(trimmed.dropFirst("[mcp_servers.".count).dropLast())
            let serverName =
                inner.split(separator: ".").first.map(String.init)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) ?? ""
            guard !serverName.isEmpty, serverName != "ohm",
                serverName.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
                seen.insert(serverName).inserted
            else { continue }
            names.append(serverName)
        }
        return names
    }

    private static func tomlQuotedString(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func jsonStringArray(_ values: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.withoutEscapingSlashes]),
            let json = String(data: data, encoding: .utf8)
        else { return "[]" }
        return json
    }

    // MARK: - Actions - Stream Parsing

    public static func parseJSONLEvents(_ data: Data, finalText: inout String) -> [HarnessEvent] {
        guard !data.isEmpty, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        return events(from: obj, finalText: &finalText)
    }

    static func threadID(from obj: [String: Any]) -> String? {
        guard (obj["type"] as? String) == "thread.started", let id = obj["thread_id"] as? String, !id.isEmpty else {
            return nil
        }
        return id
    }

    static func events(from obj: [String: Any], finalText: inout String) -> [HarnessEvent] {
        let type = (obj["type"] as? String) ?? (obj["method"] as? String) ?? ""

        if type == "thread.started" || type == "session.configured",
            let model = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty
        {
            return [.modelResolved(model)]
        }

        if type == "item.started" || type == "item.updated" || type == "item.completed",
            let item = obj["item"] as? [String: Any]
        {
            let itemType = (item["type"] as? String) ?? ""
            if type == "item.completed" || type == "item.updated",
                itemType == "agent_message" || itemType == "message"
            {
                if let text = item["text"] as? String, !text.isEmpty {
                    if (item["phase"] as? String) == "commentary" {
                        return [.reasoningDelta(text)]
                    }
                    let delta = finalText.isEmpty ? text : "\n\n\(text)"
                    finalText.append(delta)
                    return [.textDelta(delta)]
                }
            } else if type == "item.completed" && itemType == "reasoning" {
                if let text = reasoningText(from: item) { return [.reasoningDelta(text)] }
            } else if let detail = codexToolDetail(itemType: itemType, item: item) {
                let id = (item["id"] as? String) ?? UUID().uuidString
                let status = ((item["status"] as? String) ?? "").lowercased()
                let exitCode = (item["exitCode"] as? Int) ?? (item["exit_code"] as? Int) ?? 0
                let isFailed = status == "failed" || exitCode != 0 || codexItemHasError(item)
                if type == "item.started" {
                    finalText = ""
                    return [
                        .toolCallStarted(name: detail.name, callID: id),
                        .toolCallDetail(
                            callID: id, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: item)),
                    ]
                }
                if type == "item.completed" || (type == "item.updated" && (status == "completed" || isFailed)) {
                    return [
                        .toolCallFinished(
                            name: detail.name, callID: id, isError: isFailed,
                            failure: isFailed ? HarnessEvent.failureText(item["error"] ?? item["result"]) : nil),
                        .toolCallDetail(
                            callID: id, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: item)),
                    ]
                }
                return []
            }
        }

        if type == "item/reasoning/summaryTextDelta" || type == "item/reasoning/textDelta",
            let delta = (obj["params"] as? [String: Any])?["delta"] as? String, !delta.isEmpty
        {
            return [.reasoningDelta(delta)]
        }
        if type == "item/agentMessage/delta",
            let delta = (obj["params"] as? [String: Any])?["delta"] as? String, !delta.isEmpty
        {
            finalText.append(delta)
            return [.textDelta(delta)]
        }
        if type == "turn.completed", let usage = obj["usage"] as? [String: Any] {
            return [
                .usage(
                    inputTokens: (usage["input_tokens"] as? Int) ?? 0,
                    outputTokens: (usage["output_tokens"] as? Int) ?? 0,
                    costMicros: 0)
            ]
        }
        if type == "error" || type == "turn.failed",
            let msg = (obj["message"] as? String) ?? ((obj["error"] as? [String: Any])?["message"] as? String)
        {
            return [.failed(message: msg)]
        }
        return []
    }

    static func reasoningText(from item: [String: Any]) -> String? {
        if let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text
        }
        if let summary = item["summary"] as? [String] {
            let joined = summary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .joined(separator: "\n")
            if !joined.isEmpty { return joined }
        }
        if let summaryObjs = item["summary"] as? [[String: Any]] {
            let joined = summaryObjs.compactMap {
                ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }.joined(separator: "\n")
            if !joined.isEmpty { return joined }
        }
        return nil
    }

    static func codexItemHasError(_ item: [String: Any]) -> Bool {
        (item["error"] as? [String: Any]) != nil || (item["error"] as? String)?.isEmpty == false
    }

    static func codexToolDetail(
        itemType: String,
        item: [String: Any]
    ) -> (name: String, kind: HarnessToolKind, target: String?, count: Int?)? {
        switch itemType {
        case "command_execution", "commandExecution":
            let cmd = ((item["command"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = !cmd.isEmpty ? cmd : ((item["name"] as? String) ?? itemType)
            if let action = (item["commandActions"] as? [[String: Any]])?.first {
                let actionType = (action["type"] as? String) ?? ""
                switch actionType {
                case "read":
                    return (name, .read, HarnessToolKind.extractTarget(from: action, keys: ["path"]).target, nil)
                case "search":
                    return (
                        name, .codeSearch,
                        HarnessToolKind.extractTarget(from: action, keys: ["query", "pattern", "path"]).target, nil
                    )
                case "listFiles":
                    return (
                        "Listed files", .read, HarnessToolKind.extractTarget(from: action, keys: ["path"]).target, nil
                    )
                default:
                    let actionCmd = HarnessToolKind.extractTarget(from: action, keys: ["command"]).target ?? cmd
                    return (
                        name, .command, actionCmd.isEmpty ? nil : HarnessToolKind.firstProgramToken(from: actionCmd),
                        nil
                    )
                }
            }
            return (name, .command, cmd.isEmpty ? nil : HarnessToolKind.firstProgramToken(from: cmd), nil)

        case "file_change", "fileChange":
            let changes = item["changes"] as? [[String: Any]]
            let firstPath =
                changes?.compactMap { ($0["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
                ?? HarnessToolKind.extractTarget(from: item, keys: ["path", "file_path"]).target
            return (firstPath ?? "file_change", .edit, firstPath, (changes?.count ?? 0) > 1 ? changes?.count : nil)

        case "web_search", "webSearch":
            let query =
                HarnessToolKind.extractTarget(from: item, keys: ["query"]).target
                ?? HarnessToolKind.extractTarget(from: item["action"] as? [String: Any], keys: ["query"]).target
            return (query ?? "web_search", .webSearch, query, nil)

        case "mcp_tool_call", "mcpToolCall":
            let rawTool = (item["tool"] as? String) ?? (item["name"] as? String) ?? itemType
            let server = (item["server"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let isOhm = HarnessToolKind.isOhmToolName(rawTool, server: server)
            let tool =
                isOhm
                ? HarnessToolKind.canonicalOhmToolName(rawTool)
                : rawTool.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = HarnessToolKind.ohmToolKind(for: rawTool, server: server) ?? .mcp
            let arguments: [String: Any]? =
                if let dict = item["arguments"] as? [String: Any] {
                    dict
                } else if let raw = item["arguments"] as? String,
                    let data = raw.data(using: .utf8),
                    let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                {
                    dict
                } else {
                    nil
                }
            let extracted = HarnessToolKind.extractTarget(
                from: arguments,
                keys: ["url", "urls", "query", "file_path", "path", "pattern", "command", "cmd", "selector"]
            )
            let target: String? =
                if let extractedTarget = extracted.target {
                    extractedTarget
                } else if let server, !server.isEmpty, server.lowercased() != "ohm" {
                    "\(server)/\(tool)"
                } else {
                    nil
                }
            return (tool, kind, target.map(HarnessToolKind.scrubURLTarget), extracted.count)

        default:
            return nil
        }
    }
}
