import Darwin
import Foundation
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
/// and supports `stop()` (`killpg` + reap) and 60s idle hibernation.
public actor CodexHarness: HarnessTransport {
    public nonisolated let kind: HarnessKind = .codex

    private struct WarmKey: Equatable, Sendable {
        let permissionMode: HarnessPermissionMode
        let workingDirPath: String
        let mcpSocketPath: String?
        let mcpNonce: String?
        let model: String?
        let baseInstructions: String?
        let persistSession: Bool

        init(request: HarnessRequest) {
            self.permissionMode = request.effectivePermissionMode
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
        let resolvedModel: String?
        var nextRPCID: Int
        var threadUsage: CodexThreadUsage?
        let key: WarmKey
    }

    private struct CatalogCacheEntry: Sendable {
        let path: String
        let modifiedTime: TimeInterval
        let fileSize: Int64
        let catalogData: Data
    }

    // MARK: - Static Variables

    static let appServerFailureTTL: TimeInterval = 300
    private static let failedAppServerExecutables = Mutex<[String: Date]>([:])
    private static let catalogCache = Mutex<CatalogCacheEntry?>(nil)

    /// Codex features and context blocks that only serve a local coding agent.
    static let leanDisabledFeatures = [
        "shell_tool", "apps", "browser_use", "skill_search", "multi_agent",
        "sleep_tool", "view_image", "image_generation", "plugins",
    ]
    static let leanConfigOverrides = [
        "project_doc_max_bytes=0",
        "web_search=\"disabled\"",
        "skills.include_instructions=false",
        "include_permissions_instructions=false",
        "include_apps_instructions=false",
        "include_collaboration_mode_instructions=false",
    ]

    // MARK: - Variables

    private let executablePath: String
    private let nativePackageRoot: String?
    private let mode: CodexTransportMode
    private let ohmBinaryPath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private var activePID: pid_t?
    private let liveHandshakePID = LivePIDBox()
    private var profileTempDir: URL?
    private var streamTask: Task<Void, Never>?
    private var turnGeneration = 0
    private var warmSession: WarmAppServerSession?
    private var idleReapTask: Task<Void, Never>?
    /// Persisted Codex thread IDs per Ohm session so `exec --json` fallback preserves multi-turn continuity too.
    private var startedThreadIDs: [UUID: String] = [:]
    public private(set) var warmSessionReuseCount: Int = 0
    public private(set) var spawnCount: Int = 0
    public private(set) var lastThreadID: String?
    public private(set) var lastThreadUsage: CodexThreadUsage?
    private let priorThreadUsage: CodexThreadUsage?

    // MARK: - Initializers

    public init(
        executablePath: String,
        mode: CodexTransportMode = .execJSON,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        idleTimeoutSeconds: TimeInterval = 60.0,
        priorThreadUsage: CodexThreadUsage? = nil
    ) {
        let native = Self.resolveNativeExecutable(executablePath)
        self.executablePath = native?.binary ?? executablePath
        self.nativePackageRoot = native?.packageRoot
        self.mode = mode
        self.ohmBinaryPath = ohmBinaryPath
        self.ohmMCPBaseArgs = ohmMCPBaseArgs
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
        self.priorThreadUsage = priorThreadUsage
    }

    // MARK: - Actions - Lifecycle

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        idleReapTask?.cancel()
        idleReapTask = nil
        if streamTask != nil {
            await stop()
        }
        turnGeneration += 1
        let generation = turnGeneration

        let requestedKey = WarmKey(request: request)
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
                if activeWarm == nil,
                    transportMode == .appServer,
                    !Self.isAppServerUnavailable(forExecutable: execPath)
                {
                    activeWarm = Self.spawnAndStartAppServer(
                        executablePath: execPath,
                        packageRoot: packageRoot,
                        ohmBinaryPath: ohmPath,
                        ohmMCPBaseArgs: baseMCPArgs,
                        request: request,
                        key: requestedKey,
                        resumeThreadID: effectiveResumeID,
                        timeoutSeconds: min(idleTimeout, 15.0),
                        initialUsage: usageBaseline,
                        handshakePIDBox: self.liveHandshakePID
                    )
                    if activeWarm != nil {
                        await self.incrementSpawnCount()
                    } else if !Task.isCancelled {
                        Self.markAppServerUnavailable(forExecutable: execPath)
                    }
                }

                if var warm = activeWarm {
                    await self.setActivePID(warm.child.pid)
                    let turnResult = Self.runAppServerTurn(
                        warm: &warm,
                        request: request,
                        idleTimeout: idleTimeout,
                        continuation: continuation
                    )
                    if turnResult.didDispatch {
                        await self.recordThread(
                            sessionID: request.sessionID, persist: request.persistSession,
                            id: warm.threadID, usage: warm.threadUsage ?? usageBaseline)
                        if turnResult.succeeded && !Task.isCancelled && request.persistSession
                            && SubprocessLifecycle.isRunning(warm.child.pid)
                        {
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
                }

                // 2. One-shot `codex exec --json` path (also serves as seamless fallback).
                if Task.isCancelled {
                    continuation.finish()
                    await self.clearProcessState(ifPID: nil)
                    await self.clearStreamTask(generation: generation)
                    return
                }
                var profile: CodexLeanProfile?
                if request.isGuardBrowserTurn,
                    let (dir, written) = try? Self.writeLeanProfile(instructions: request.leanBrowserInstructions)
                {
                    profile = written
                    await self.setTempDir(dir)
                }
                let args = Self.buildArguments(
                    executablePath: execPath,
                    mode: .execJSON,
                    ohmBinaryPath: ohmPath,
                    ohmMCPBaseArgs: baseMCPArgs,
                    request: request,
                    leanProfile: profile,
                    overrideResumeID: effectiveResumeID
                )

                let childPID: pid_t
                let outHandle: FileHandle
                switch SubprocessLifecycle.spawnJSONLChild(
                    arguments: args,
                    environment: Self.childEnvironment(for: request, packageRoot: packageRoot),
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
                let watchdog = lastActivity.startWatchdog(timeoutSeconds: idleTimeout) {
                    SubprocessLifecycle.terminateProcessGroup(pid: childPID)
                }
                let sawTurnCompleted = SubprocessLifecycle.pumpLines(from: outHandle, clock: lastActivity) { line in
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
                watchdog.cancel()
                await self.recordThread(
                    sessionID: request.sessionID, persist: request.persistSession,
                    id: threadID ?? effectiveResumeID, usage: threadUsage ?? usageBaseline)

                if sawTurnCompleted && !Task.isCancelled {
                    continuation.yield(.completed(finalText: finalText))
                    continuation.finish()
                    SubprocessLifecycle.reapAfterGrace(pid: childPID)
                } else {
                    if !Task.isCancelled, !sawFailure {
                        var status: Int32 = 0
                        _ = waitpid(childPID, &status, 0)
                        let exitedNonZero = ((status & 0x7f) == 0) && (((status >> 8) & 0xff) != 0)
                        if exitedNonZero && finalText.isEmpty {
                            let detail =
                                stderrOrRawTail.isEmpty
                                ? "codex exited with status \((status >> 8) & 0xff)" : stderrOrRawTail
                            continuation.yield(.failed(message: detail))
                        } else {
                            continuation.yield(.completed(finalText: finalText))
                        }
                    }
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
        idleReapTask?.cancel()
        idleReapTask = nil
        liveHandshakePID.takeAndTerminate()
        let priorStream = streamTask
        streamTask?.cancel()
        streamTask = nil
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

    private func setActivePID(_ pid: pid_t) { activePID = pid }
    private func incrementSpawnCount() { spawnCount += 1 }
    private func recordSpawn(pid: pid_t) {
        activePID = pid
        spawnCount += 1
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

    private func clearProcessState(ifPID pid: pid_t?) {
        guard activePID == pid else { return }
        activePID = nil
        cleanupTempDir()
    }

    private func parkWarmSession(_ session: WarmAppServerSession) -> Bool {
        guard !Task.isCancelled else { return false }
        teardownWarmSession()
        warmSession = session
        activePID = session.child.pid
        scheduleIdleReap()
        return true
    }

    private func scheduleIdleReap() {
        idleReapTask?.cancel()
        let timeoutNs = UInt64(idleTimeoutSeconds * 1_000_000_000)
        idleReapTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNs)
            guard !Task.isCancelled else { return }
            await self?.stop()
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

    static func resetAppServerFailureCache() {
        failedAppServerExecutables.withLock { $0.removeAll() }
    }

    // MARK: - Actions - App-Server Lifecycle & Turn Execution

    private static func childEnvironment(
        for request: HarnessRequest,
        packageRoot: String?,
        base: [String: String]? = nil
    ) -> [String: String] {
        var envPairs = SubprocessLifecycle.loginEnvironment(base: base, nonce: request.mcpNonce)
        if let packageRoot {
            envPairs["CODEX_MANAGED_PACKAGE_ROOT"] = packageRoot
            if !envPairs.keys.contains(where: { $0.hasPrefix("CODEX_MANAGED_BY_") }) {
                envPairs["CODEX_MANAGED_BY_NPM"] = "1"
            }
        }
        return envPairs
    }

    private static func spawnAndStartAppServer(
        executablePath: String,
        packageRoot: String?,
        ohmBinaryPath: String,
        ohmMCPBaseArgs: [String],
        request: HarnessRequest,
        key: WarmKey,
        resumeThreadID: String? = nil,
        timeoutSeconds: TimeInterval,
        initialUsage: CodexThreadUsage? = nil,
        handshakePIDBox: LivePIDBox? = nil
    ) -> WarmAppServerSession? {
        var profileDir: URL?
        var catalogPath: String?
        if request.isGuardBrowserTurn,
            let (dir, written) = try? writeLeanProfile(
                instructions: key.baseInstructions ?? request.staticLeanBrowserInstructions)
        {
            profileDir = dir
            catalogPath = written.modelCatalogPath
        }
        func cleanupProfileDir() {
            if let profileDir { SubprocessLifecycle.removePrivateTempDir(profileDir) }
        }
        let args = appServerArguments(
            executablePath: executablePath, ohmBinaryPath: ohmBinaryPath,
            ohmMCPBaseArgs: ohmMCPBaseArgs, request: request, modelCatalogPath: catalogPath)
        let child: SubprocessLifecycle.PersistentChild
        switch SubprocessLifecycle.spawnPersistentChild(
            arguments: args,
            environment: childEnvironment(for: request, packageRoot: packageRoot),
            workingDirectory: request.spawnDirectory
        ) {
        case .success(let spawned):
            child = spawned
            handshakePIDBox?.set(spawned.pid)
        case .failure:
            cleanupProfileDir()
            return nil
        }
        defer { handshakePIDBox?.clear(ifMatching: child.pid) }

        func abortHandshake() -> WarmAppServerSession? {
            SubprocessLifecycle.closeAndReap(child)
            cleanupProfileDir()
            return nil
        }
        if Task.isCancelled { return abortHandshake() }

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
        else { return abortHandshake() }

        var initialized = false
        while !Task.isCancelled, let line = buffer.next(from: child.outReadFD, clock: clock) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let id = obj["id"] as? Int, id == 1 {
                if obj["error"] != nil { return abortHandshake() }
                initialized = true
                break
            }
        }
        guard initialized,
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "method": "initialized", "params": [:]], to: child.inWriteFD)
        else { return abortHandshake() }

        var threadParams: [String: Any] = [
            "cwd": request.spawnDirectory.path,
            "sandbox": request.effectivePermissionMode == .fullAccess ? "danger-full-access" : "read-only",
            "approvalPolicy": "never",
        ]
        if let model = request.model, !model.isEmpty { threadParams["model"] = model }
        if let base = key.baseInstructions, !base.isEmpty { threadParams["baseInstructions"] = base }
        let threadMethod: String
        if let resumeID = resumeThreadID, !resumeID.isEmpty {
            threadMethod = "thread/resume"
            threadParams["threadId"] = resumeID
        } else {
            threadMethod = "thread/start"
            threadParams["ephemeral"] = !request.persistSession
        }

        guard
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "id": 2, "method": threadMethod, "params": threadParams], to: child.inWriteFD)
        else { return abortHandshake() }

        var threadID = ""
        var resolvedModel: String?
        while !Task.isCancelled, let line = buffer.next(from: child.outReadFD, clock: clock) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let id = obj["id"] as? Int, id == 2 {
                if obj["error"] != nil { return abortHandshake() }
                let result = obj["result"] as? [String: Any]
                let thread = result?["thread"] as? [String: Any]
                threadID = (thread?["id"] as? String) ?? ""
                resolvedModel = ((result?["model"] as? String) ?? (thread?["model"] as? String))?.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                break
            }
        }
        guard !threadID.isEmpty else { return abortHandshake() }

        return WarmAppServerSession(
            child: child,
            readBuffer: buffer,
            profileTempDir: profileDir,
            threadID: threadID,
            resolvedModel: resolvedModel?.isEmpty == true ? nil : resolvedModel,
            nextRPCID: 3,
            threadUsage: initialUsage,
            key: key
        )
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

    /// Runs one `app-server` turn off the actor so `stop()` / Kill Switch never blocks behind `read()`.
    private nonisolated static func runAppServerTurn(
        warm: inout WarmAppServerSession,
        request: HarnessRequest,
        idleTimeout: TimeInterval,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) -> (didDispatch: Bool, succeeded: Bool) {
        let rpcID = warm.nextRPCID
        warm.nextRPCID += 1
        var turnParams: [String: Any] = [
            "threadId": warm.threadID,
            "input": [["type": "text", "text": request.userMessageForPersistentTurn]],
            "effort": request.reasoningEffort.codexValue,
            "serviceTierForTurn": request.fastMode ? (request.fastTierID ?? "priority") : "default",
        ]
        if let model = request.model, !model.isEmpty { turnParams["model"] = model }
        guard !Task.isCancelled,
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "id": rpcID, "method": "turn/start", "params": turnParams], to: warm.child.inWriteFD)
        else { return (false, false) }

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
        let watchdog = clock.startWatchdog(timeoutSeconds: idleTimeout) {
            SubprocessLifecycle.terminateProcessGroup(pid: warmPID)
        }
        defer { watchdog.cancel() }

        while !Task.isCancelled, let line = warm.readBuffer.next(from: warm.child.outReadFD, clock: clock) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }

            if let reqMethod = obj["method"] as? String, let reqID = obj["id"] {
                let reqParams = obj["params"] as? [String: Any]
                let accept = request.effectivePermissionMode == .fullAccess || isOhmMCPApproval(reqParams)
                let reply: [String: Any] =
                    reqMethod.contains("requestApproval")
                    ? ["jsonrpc": "2.0", "id": reqID, "result": ["decision": accept ? "accept" : "decline"]]
                    : [
                        "jsonrpc": "2.0", "id": reqID,
                        "error": ["code": -32601, "message": "Unsupported: \(reqMethod)"],
                    ]
                _ = SubprocessLifecycle.writeJSONLine(reply, to: warm.child.inWriteFD)
                continue
            }

            if let id = obj["id"] as? Int, id == rpcID, let err = obj["error"] as? [String: Any] {
                continuation.yield(
                    .failed(message: (err["message"] as? String) ?? "codex app-server turn/start failed"))
                return (true, false)
            }

            let method = (obj["method"] as? String) ?? ""
            let params = obj["params"] as? [String: Any]
            switch method {
            case "turn/started", "model/rerouted":
                let turn = params?["turn"] as? [String: Any]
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

        if Task.isCancelled { return (true, false) }
        if sawFailure {
            continuation.yield(.failed(message: turnErrorMessage ?? "codex turn failed"))
            return (true, false)
        }
        guard sawTurnCompleted else {
            continuation.yield(
                .failed(message: warm.child.stderr.annotate("codex app-server exited before turn.completed")))
            return (true, false)
        }
        continuation.yield(.completed(finalText: turnState.finalText))
        return (true, true)
    }

    struct AppServerTurnState {
        var finalText = ""
        var commentaryItemIDs: Set<String> = []
        var streamableItemIDs: Set<String> = []
        var streamedItemIDs: Set<String> = []
        var streamedReasoningItemIDs: Set<String> = []
        var bufferedDeltasByItemID: [String: String] = [:]
        var lastReasoningSummaryIndexByItemID: [String: Int] = [:]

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
                        .toolCallDetail(callID: itemID, kind: detail.kind, target: detail.target, count: detail.count),
                    ]
                } else if itemType == "agentMessage" {
                    let phase = item["phase"] as? String
                    if phase == "commentary" {
                        commentaryItemIDs.insert(itemID)
                        bufferedDeltasByItemID.removeValue(forKey: itemID)
                    } else if phase == nil || phase == "final_answer" || phase == "partial_answer" {
                        streamableItemIDs.insert(itemID)
                        if let buffered = bufferedDeltasByItemID.removeValue(forKey: itemID), !buffered.isEmpty {
                            let sep =
                                (!finalText.isEmpty && !finalText.hasSuffix("\n") && !buffered.hasPrefix("\n"))
                                ? "\n\n" : ""
                            let out = sep + buffered
                            streamedItemIDs.insert(itemID)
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
                return [.reasoningDelta(out)]

            case "item/agentMessage/delta":
                guard let delta = params?["delta"] as? String, !delta.isEmpty else { return [] }
                let itemID = (params?["itemId"] as? String) ?? ""
                if !itemID.isEmpty && commentaryItemIDs.contains(itemID) { return [] }
                if !itemID.isEmpty && !streamableItemIDs.contains(itemID) {
                    bufferedDeltasByItemID[itemID, default: ""].append(delta)
                    return []
                }
                let needsJoin =
                    !itemID.isEmpty && !streamedItemIDs.contains(itemID)
                    && !finalText.isEmpty && !finalText.hasSuffix("\n") && !delta.hasPrefix("\n")
                let out = needsJoin ? "\n\n\(delta)" : delta
                if !itemID.isEmpty { streamedItemIDs.insert(itemID) }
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
                        .toolCallFinished(name: detail.name, callID: itemID, isError: isFailed),
                        .toolCallDetail(callID: itemID, kind: detail.kind, target: detail.target, count: detail.count),
                    ]
                } else if itemType == "reasoning" {
                    if !streamedReasoningItemIDs.contains(itemID), let text = CodexHarness.reasoningText(from: item) {
                        return [.reasoningDelta(text)]
                    }
                } else if itemType == "agentMessage" {
                    let phase = item["phase"] as? String
                    let buffered = bufferedDeltasByItemID.removeValue(forKey: itemID) ?? ""
                    if phase == "commentary" || commentaryItemIDs.contains(itemID) { return [] }
                    if !streamedItemIDs.contains(itemID) {
                        let completedText = (item["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? buffered
                        if !completedText.isEmpty {
                            let delta = finalText.isEmpty ? completedText : "\n\n\(completedText)"
                            finalText.append(delta)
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

    private static func appendLeanGuardOverrides(to args: inout [String], modelCatalogPath: String?) {
        for feature in leanDisabledFeatures { args.append(contentsOf: ["--disable", feature]) }
        for override in leanConfigOverrides { args.append(contentsOf: ["-c", override]) }
        if let catalog = modelCatalogPath {
            args.append(contentsOf: ["-c", "model_catalog_json=\(tomlQuotedString(catalog))"])
        }
    }

    private static func appendMCPConfigOverrides(
        to args: inout [String],
        ohmBinaryPath: String,
        ohmMCPBaseArgs: [String],
        socketPath: String,
        nonce: String?
    ) {
        var mcpArgs = ohmMCPBaseArgs + ["--socket", socketPath]
        if let nonce, !nonce.isEmpty { mcpArgs.append(contentsOf: ["--nonce", nonce]) }
        for otherServer in configuredExternalMCPServerNames() {
            args.append(contentsOf: ["-c", "mcp_servers.\(otherServer).enabled=false"])
        }
        args.append(contentsOf: [
            "-c", "mcp_servers.ohm.command=\(tomlQuotedString(ohmBinaryPath))",
            "-c", "mcp_servers.ohm.args=\(jsonStringArray(mcpArgs))",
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
        modelCatalogPath: String? = nil
    ) -> [String] {
        var args = [executablePath, "app-server", "--listen", "stdio://"]
        if let socketPath = request.mcpSocketPath, !socketPath.isEmpty {
            if request.effectivePermissionMode != .fullAccess {
                appendLeanGuardOverrides(to: &args, modelCatalogPath: modelCatalogPath)
            }
            appendMCPConfigOverrides(
                to: &args, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                socketPath: socketPath, nonce: request.mcpNonce)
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
        overrideResumeID: String? = nil
    ) -> [String] {
        if mode == .appServer {
            return appServerArguments(
                executablePath: executablePath, ohmBinaryPath: ohmBinaryPath,
                ohmMCPBaseArgs: ohmMCPBaseArgs, request: request, modelCatalogPath: leanProfile?.modelCatalogPath)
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
            if let socketPath = request.mcpSocketPath, !socketPath.isEmpty {
                appendLeanGuardOverrides(to: &args, modelCatalogPath: leanProfile?.modelCatalogPath)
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
                socketPath: socketPath, nonce: request.mcpNonce)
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

    static func codexHomeURL() -> URL {
        if let home = ProcessInfo.processInfo.environment["CODEX_HOME"], !home.isEmpty {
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
                        .toolCallDetail(callID: id, kind: detail.kind, target: detail.target, count: detail.count),
                    ]
                }
                if type == "item.completed" || (type == "item.updated" && (status == "completed" || isFailed)) {
                    return [
                        .toolCallFinished(name: detail.name, callID: id, isError: isFailed),
                        .toolCallDetail(callID: id, kind: detail.kind, target: detail.target, count: detail.count),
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
            let tool = (item["tool"] as? String) ?? (item["name"] as? String) ?? itemType
            let server = (item["server"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let target: String? =
                if let server, !server.isEmpty { "\(server)/\(tool)" } else { tool == itemType ? nil : tool }
            return (tool, .mcp, target.map(HarnessToolKind.scrubURLTarget), nil)

        default:
            return nil
        }
    }
}
