import Darwin
import Foundation
import Synchronization

/// Transport A: Claude Code (`2.1.332`) NDJSON streaming subprocess adapter.
/// Spawns `claude` in its own process group (`POSIX_SPAWN_SETPGROUP`), passes `--mcp-config`
/// pointing to `ohm mcp` when browser tools are enabled, and supports `stop()` + 60s idle hibernation.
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
            // Ephemeral (--no-session-persistence) prewarmed sessions have zero prior state,
            // so any fresh non-persisted turn with matching config can claim them with 0 ms spawn latency.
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
            self.systemPrompt =
                request.isGuardBrowserTurn
                ? request.staticLeanBrowserInstructions
                : (request.systemPrompt ?? "")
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

    private let executablePath: String
    private let ohmBinaryPath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private var activePID: pid_t?
    private var mcpConfigTempDir: URL?
    private var streamTask: Task<Void, Never>?
    private var prewarmTask: Task<WarmSession?, Never>?
    private var prewarmKey: WarmKey?
    private var prewarmGeneration = 0
    private var turnGeneration = 0
    private var warmSession: WarmSession?
    private var idleReapTask: Task<Void, Never>?
    /// Persisted Claude Code session IDs that already have a session file on disk and must use `--resume`.
    private var startedSessionIDs: Set<UUID> = []
    public private(set) var warmSessionReuseCount: Int = 0
    public private(set) var spawnCount: Int = 0

    public init(
        executablePath: String,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        idleTimeoutSeconds: TimeInterval = 60.0
    ) {
        self.executablePath = executablePath
        self.ohmBinaryPath = ohmBinaryPath
        self.ohmMCPBaseArgs = ohmMCPBaseArgs
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
    }

    private static func spawnPersistentSession(
        execPath: String,
        ohmPath: String,
        baseMCPArgs: [String],
        request: HarnessRequest,
        key: WarmKey,
        overrideResumeID: String? = nil
    ) -> WarmSession? {
        var tempDir: URL?
        var mcpConfigPath: String?
        if let socketPath = request.mcpSocketPath, !socketPath.isEmpty {
            if let (dir, configFile) = try? Self.writeMCPConfig(
                ohmBinaryPath: ohmPath,
                ohmMCPBaseArgs: baseMCPArgs,
                socketPath: socketPath,
                nonce: request.mcpNonce
            ) {
                tempDir = dir
                mcpConfigPath = configFile.path
            }
        }
        let args = Self.buildArguments(
            executablePath: execPath,
            request: request,
            mcpConfigPath: mcpConfigPath,
            inputFormatStreamJSON: true,
            overrideResumeID: overrideResumeID
        )
        let envPairs = Self.environment(for: request)
        switch SubprocessLifecycle.spawnPersistentChild(
            arguments: args,
            environment: envPairs,
            workingDirectory: request.spawnDirectory
        ) {
        case .success(let child):
            return WarmSession(
                child: child,
                readBuffer: LineBuffer(),
                mcpConfigTempDir: tempDir,
                sessionID: request.sessionID,
                key: key
            )
        case .failure:
            if let tempDir { SubprocessLifecycle.removePrivateTempDir(tempDir) }
            return nil
        }
    }

    /// Pre-spawns a persistent `--input-format stream-json --output-format stream-json` child
    /// while the user types in Ask, so CLI startup and `ohm mcp` handshake finish off the critical path.
    /// Strictly no-op in Private Space.
    public func prewarm(request: HarnessRequest) async {
        guard !request.policyContext.isPrivateSpace else { return }
        if streamTask != nil { return }
        let key = WarmKey(request: request)
        if let existing = warmSession, existing.key == key, SubprocessLifecycle.isRunning(existing.child.pid) {
            scheduleIdleReap()
            return
        }
        if prewarmTask != nil, prewarmKey == key {
            return
        }
        cancelPrewarm()
        teardownWarmSession()

        prewarmGeneration &+= 1
        let myPrewarmGen = prewarmGeneration
        prewarmKey = key
        let execPath = executablePath
        let ohmPath = ohmBinaryPath
        let baseMCPArgs = ohmMCPBaseArgs
        let task = Task.detached(priority: .userInitiated) { () -> WarmSession? in
            Self.spawnPersistentSession(
                execPath: execPath,
                ohmPath: ohmPath,
                baseMCPArgs: baseMCPArgs,
                request: request,
                key: key
            )
        }
        prewarmTask = task
        let spawned = await task.value
        if prewarmGeneration == myPrewarmGen {
            prewarmTask = nil
            prewarmKey = nil
        }

        guard !Task.isCancelled, prewarmGeneration == myPrewarmGen, let spawned else {
            if let spawned {
                Self.cleanupWarm(spawned)
            }
            return
        }
        if streamTask != nil {
            Self.cleanupWarm(spawned)
            return
        }
        warmSession = spawned
        activePID = spawned.child.pid
        spawnCount += 1
        scheduleIdleReap()
    }

    private func cancelPrewarm() {
        prewarmGeneration &+= 1
        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmKey = nil
    }

    /// Tears down an idle pre-warmed / parked process without touching an actively streaming turn.
    public func teardownIdleWarmSession() {
        idleReapTask?.cancel()
        idleReapTask = nil
        cancelPrewarm()
        teardownWarmSession()
    }

    public var hasWarmSession: Bool {
        guard let warm = warmSession else { return false }
        return SubprocessLifecycle.isRunning(warm.child.pid)
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        idleReapTask?.cancel()
        idleReapTask = nil
        if streamTask != nil {
            await stop()
        }
        turnGeneration += 1
        let generation = turnGeneration

        let execPath = executablePath
        let ohmPath = ohmBinaryPath
        let baseMCPArgs = ohmMCPBaseArgs
        let idleTimeout = idleTimeoutSeconds

        let requestedKey = WarmKey(request: request)
        // If an in-flight prewarm matches this exact request, inherit it instead of spawning a second CLI process.
        if let inflight = prewarmTask, prewarmKey == requestedKey {
            let genBefore = prewarmGeneration
            let awaited = await inflight.value
            if prewarmGeneration == genBefore {
                prewarmTask = nil
                prewarmKey = nil
            }
            if let awaited, warmSession == nil, SubprocessLifecycle.isRunning(awaited.child.pid) {
                warmSession = awaited
                activePID = awaited.child.pid
                spawnCount += 1
            } else if let awaited {
                Self.cleanupWarm(awaited)
            }
        } else if prewarmTask != nil {
            cancelPrewarm()
        }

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

                // 1. Reuse a warm persistent stream-json session, or spawn one directly on cold Turn 1 when
                //    `persistSession` is enabled so Turn 2+ have zero CLI/MCP startup latency (like T3 Code).
                var persistentCandidate = resumed
                if persistentCandidate == nil && request.persistSession {
                    if let spawned = Self.spawnPersistentSession(
                        execPath: execPath,
                        ohmPath: ohmPath,
                        baseMCPArgs: baseMCPArgs,
                        request: request,
                        key: requestedKey,
                        overrideResumeID: effectiveResumeID
                    ) {
                        await self.recordSpawn(pid: spawned.child.pid)
                        persistentCandidate = spawned
                    }
                }
                if var warm = persistentCandidate {
                    let userPayload: [String: Any] = [
                        "type": "user",
                        "message": [
                            "role": "user",
                            "content": request.userMessageForPersistentTurn,
                        ],
                    ]
                    if SubprocessLifecycle.writeJSONLine(userPayload, to: warm.child.inWriteFD) {
                        let warmPID = warm.child.pid
                        await self.setActivePID(warmPID)
                        var finalText = ""
                        var toolNames: [String: String] = [:]
                        var sawThinkingDelta = false
                        var lastResolvedModel: String?
                        var sawFailure = false
                        var failureEvent: HarnessEvent?
                        var sawResult = false
                        var rawTail = ""
                        let lastActivity = ActivityClock()
                        let watchdog = lastActivity.startWatchdog(timeoutSeconds: idleTimeout) {
                            SubprocessLifecycle.terminateProcessGroup(pid: warmPID)
                        }
                        while !Task.isCancelled,
                            let line = warm.readBuffer.next(from: warm.child.outReadFD, clock: lastActivity)
                        {
                            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                                let raw = String(decoding: line, as: UTF8.self).trimmingCharacters(
                                    in: .whitespacesAndNewlines)
                                if !raw.isEmpty { rawTail = raw }
                                continue
                            }
                            for event in Self.events(
                                from: obj, finalText: &finalText, toolNames: &toolNames,
                                sawThinkingDelta: &sawThinkingDelta)
                            {
                                switch event {
                                case .usage(let input, let output, let sessionTotal):
                                    let turnCost = Self.turnCostMicros(sessionTotal: sessionTotal, request: request)
                                    continuation.yield(
                                        .usage(inputTokens: input, outputTokens: output, costMicros: turnCost))
                                case .modelResolved(let id):
                                    if lastResolvedModel != id {
                                        lastResolvedModel = id
                                        continuation.yield(.modelResolved(id))
                                    }
                                case .failed:
                                    sawFailure = true
                                    failureEvent = event
                                default:
                                    continuation.yield(event)
                                }
                            }
                            if sawFailure {
                                break
                            }
                            if (obj["type"] as? String) == "result" {
                                sawResult = true
                                break
                            }
                        }
                        watchdog.cancel()

                        if sawResult && !sawFailure && !Task.isCancelled && request.persistSession {
                            await self.markSessionStarted(request.sessionID)
                        }
                        if sawResult && !sawFailure && !Task.isCancelled && request.persistSession
                            && SubprocessLifecycle.isRunning(warm.child.pid)
                        {
                            let parked = await self.parkWarmSession(warm)
                            if !parked {
                                Self.cleanupWarm(warm)
                            }
                        } else {
                            Self.cleanupWarm(warm)
                            await self.clearProcessState(ifPID: warm.child.pid)
                        }
                        await self.clearStreamTask(generation: generation)

                        if !Task.isCancelled {
                            if let failureEvent {
                                continuation.yield(failureEvent)
                            } else if sawResult {
                                continuation.yield(.completed(finalText: finalText))
                            } else {
                                let terminalMsg =
                                    rawTail.isEmpty
                                    ? warm.child.stderr.annotate("claude exited without a result")
                                    : rawTail
                                if request.persistSession
                                    && terminalMsg.localizedCaseInsensitiveContains("already in use")
                                {
                                    await self.markSessionStarted(request.sessionID)
                                }
                                continuation.yield(.failed(message: terminalMsg))
                            }
                        }
                        continuation.finish()
                        return
                    } else {
                        Self.cleanupWarm(warm)
                        await self.clearProcessState(ifPID: warm.child.pid)
                    }
                }

                // 2. Cold one-shot spawn path.
                var tempConfigDir: URL?
                var mcpConfigPath: String?
                if let socketPath = request.mcpSocketPath, !socketPath.isEmpty {
                    if let (dir, configFile) = try? Self.writeMCPConfig(
                        ohmBinaryPath: ohmPath,
                        ohmMCPBaseArgs: baseMCPArgs,
                        socketPath: socketPath,
                        nonce: request.mcpNonce
                    ) {
                        tempConfigDir = dir
                        mcpConfigPath = configFile.path
                    }
                }
                let args = Self.buildArguments(
                    executablePath: execPath,
                    request: request,
                    mcpConfigPath: mcpConfigPath,
                    inputFormatStreamJSON: false
                )

                await self.setTempDir(tempConfigDir)

                let envPairs = Self.environment(for: request)

                let childPID: pid_t
                let handle: FileHandle
                switch SubprocessLifecycle.spawnJSONLChild(
                    arguments: args,
                    environment: envPairs,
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
                var finalText = ""
                var toolNames: [String: String] = [:]
                var sawThinkingDelta = false
                var lastResolvedModel: String?
                var sawFailure = false
                var rawTail = ""
                let lastActivity = ActivityClock()
                let watchdog = lastActivity.startWatchdog(timeoutSeconds: idleTimeout) {
                    SubprocessLifecycle.terminateProcessGroup(pid: childPID)
                }
                // `result` is Claude's final event: finish the stream immediately instead of waiting
                // for MCP teardown and process exit, then let the child exit on its own.
                let sawResult = SubprocessLifecycle.pumpLines(from: handle, clock: lastActivity) { line in
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                        // Merged stderr, e.g. "No conversation found with session ID: …" before Claude exits.
                        let raw = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !raw.isEmpty { rawTail = raw }
                        return false
                    }
                    for event in Self.events(
                        from: obj, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinkingDelta)
                    {
                        switch event {
                        case .usage(let input, let output, let sessionTotal):
                            let turnCost = Self.turnCostMicros(sessionTotal: sessionTotal, request: request)
                            continuation.yield(.usage(inputTokens: input, outputTokens: output, costMicros: turnCost))
                        case .modelResolved(let id):
                            if lastResolvedModel != id {
                                lastResolvedModel = id
                                continuation.yield(.modelResolved(id))
                            }
                        case .failed:
                            sawFailure = true
                            continuation.yield(event)
                        default:
                            continuation.yield(event)
                        }
                    }
                    return (obj["type"] as? String) == "result"
                }
                watchdog.cancel()

                // One terminal event: a turn that failed, or ended without Claude's `result`, must not also complete
                // (callers resume only completed turns, and a dead `--resume` ID would otherwise stick).
                if !Task.isCancelled, !sawFailure {
                    continuation.yield(
                        sawResult
                            ? .completed(finalText: finalText)
                            : .failed(message: rawTail.isEmpty ? "claude exited without a result" : rawTail))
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
        idleReapTask?.cancel()
        idleReapTask = nil
        cancelPrewarm()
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

    private func setActivePID(_ pid: pid_t) { activePID = pid }
    private func recordSpawn(pid: pid_t) {
        activePID = pid
        spawnCount += 1
    }
    private func setTempDir(_ dir: URL?) { mcpConfigTempDir = dir }
    private func clearStreamTask(generation: Int) {
        if generation == turnGeneration { streamTask = nil }
    }

    private func clearProcessState(ifPID pid: pid_t?) {
        guard activePID == pid else { return }
        activePID = nil
        cleanupTempDir()
    }

    private func parkWarmSession(_ session: WarmSession) -> Bool {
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
            await self?.teardownIdleWarmSession()
        }
    }

    private func teardownWarmSession() {
        if let warm = warmSession {
            warmSession = nil
            if activePID == warm.child.pid { activePID = nil }
            Self.cleanupWarm(warm)
        }
    }

    private static func cleanupWarm(_ warm: WarmSession) {
        SubprocessLifecycle.closeAndReap(warm.child)
        if let dir = warm.mcpConfigTempDir {
            SubprocessLifecycle.removePrivateTempDir(dir)
        }
    }

    private func markSessionStarted(_ id: UUID) {
        startedSessionIDs.insert(id)
    }

    private func cleanupTempDir() {
        if let dir = mcpConfigTempDir {
            SubprocessLifecycle.removePrivateTempDir(dir)
            mcpConfigTempDir = nil
        }
    }

    /// Claude Code (2.1.332) reports `total_cost_usd` on a `--resume` turn as the session's running total, while its
    /// `usage` tokens are per turn. Each resumable session's last total is kept per process, so a resumed turn settles
    /// only its own cost instead of re-charging every earlier turn.
    private static let sessionCostTotals = Mutex<[String: Int64]>([:])

    /// This turn's cost given the session total Claude reported, recording that total for the next resumed turn.
    /// A total below the recorded one (a fresh session behind a reused ID) passes through.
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
        var args: [String] = [
            executablePath,
            "-p",
            "--output-format", "stream-json",
        ]
        if inputFormatStreamJSON {
            args.append(contentsOf: ["--input-format", "stream-json"])
        }
        args.append(contentsOf: [
            "--verbose",
            "--include-partial-messages",
            "--effort", request.reasoningEffort.claudeFlag,
            "--settings", request.fastMode ? #"{"fastMode":true}"# : #"{"fastMode":false}"#,
        ])
        if let resume = overrideResumeID ?? request.resumeSessionID, !resume.isEmpty {
            args.append(contentsOf: ["--resume", resume])
        } else {
            args.append(contentsOf: ["--session-id", request.sessionID.uuidString])
        }
        if let model = request.model, !model.isEmpty {
            args.append(contentsOf: ["--model", model])
        }
        let isLeanBrowserTurn = request.isGuardBrowserTurn && !(mcpConfigPath ?? "").isEmpty
        if isLeanBrowserTurn {
            // Replaces Claude Code's ~2.2k-token coding-agent prompt, which only serves its (disabled) built-in tools.
            let instructions =
                inputFormatStreamJSON ? request.staticLeanBrowserInstructions : request.leanBrowserInstructions
            args.append(contentsOf: ["--system-prompt", instructions])
        } else if let systemPrompt = (inputFormatStreamJSON ? request.systemPrompt : request.combinedSystemPrompt),
            !systemPrompt.isEmpty
        {
            args.append(contentsOf: ["--append-system-prompt", systemPrompt])
        }
        if let mcpConfigPath, !mcpConfigPath.isEmpty {
            args.append(contentsOf: ["--mcp-config", mcpConfigPath, "--strict-mcp-config"])
        }
        if request.effectivePermissionMode == .fullAccess {
            args.append(contentsOf: ["--permission-mode", "bypassPermissions"])
            if let cwd = request.workingDirectory, !cwd.path.isEmpty {
                args.append(contentsOf: ["--add-dir", cwd.path])
            }
        } else if let mcpConfigPath, !mcpConfigPath.isEmpty {
            args.append(contentsOf: [
                "--allowedTools", "mcp__ohm__*",
                "--tools", "",
                "--disable-slash-commands",
            ])
        }
        if !request.persistSession && request.resumeSessionID == nil {
            args.append("--no-session-persistence")
        }
        if !inputFormatStreamJSON {
            args.append("--")
            args.append(request.prompt)
        }
        return args
    }

    /// Child environment. Guard browser turns also skip the user's coding CLAUDE.md files and Claude's
    /// auto-memory (~1.3k tokens per model call), so no user-global memory reaches Guard or Private Space turns.
    static func environment(
        for request: HarnessRequest,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        if let nonce = request.mcpNonce {
            env["OHM_MCP_NONCE"] = nonce
        }
        if request.mcpSocketPath != nil {
            env["ENABLE_TOOL_SEARCH"] = "false"
        }
        if request.isGuardBrowserTurn {
            env["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
            env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        }
        if request.reasoningEffort == .off {
            // True zero-thinking mode for rapid-fire conversational turns.
            env["MAX_THINKING_TOKENS"] = "0"
        }
        return env
    }

    public static func parseNDJSONLine(_ data: Data, finalText: inout String) -> HarnessEvent? {
        parseNDJSONEvents(data, finalText: &finalText).first
    }

    public static func parseNDJSONEvents(_ data: Data, finalText: inout String) -> [HarnessEvent] {
        guard !data.isEmpty,
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return []
        }
        var toolNames: [String: String] = [:]
        return events(from: obj, finalText: &finalText, toolNames: &toolNames)
    }

    /// `toolNames` maps tool-use IDs to names: Claude's `tool_result` blocks carry only the ID.
    /// `finalText` holds only text written after the last tool call: narration beside a `tool_use` is not the answer.
    static func events(
        from obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String]
    ) -> [HarnessEvent] {
        var sawThinkingDelta = false
        return events(from: obj, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinkingDelta)
    }

    static func events(
        from obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String],
        sawThinkingDelta: inout Bool
    ) -> [HarnessEvent] {
        let type = (obj["type"] as? String) ?? ""

        if type == "system",
            (obj["subtype"] as? String) == "init",
            let modelID = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !modelID.isEmpty
        {
            return [.modelResolved(modelID)]
        }

        if type == "content_block_delta",
            let delta = obj["delta"] as? [String: Any]
        {
            if let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                sawThinkingDelta = true
                return [.reasoningDelta(thinking)]
            }
            if let text = delta["text"] as? String, !text.isEmpty {
                finalText.append(text)
                return [.textDelta(text)]
            }
        }

        if type == "stream_event",
            let event = obj["event"] as? [String: Any],
            (event["type"] as? String) == "content_block_delta",
            let delta = event["delta"] as? [String: Any]
        {
            if let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                sawThinkingDelta = true
                return [.reasoningDelta(thinking)]
            }
            if let text = delta["text"] as? String, !text.isEmpty {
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
                if !thinking.isEmpty {
                    out.append(.reasoningDelta(thinking))
                }
            }
            sawThinkingDelta = false

            let toolUses: [(id: String, name: String, input: [String: Any]?)] = content.compactMap { item in
                guard (item["type"] as? String) == "tool_use", let name = item["name"] as? String else { return nil }
                return ((item["id"] as? String) ?? UUID().uuidString, name, item["input"] as? [String: Any])
            }
            guard toolUses.isEmpty else {
                finalText = ""
                for call in toolUses {
                    toolNames[call.id] = call.name
                    out.append(.toolCallStarted(name: call.name, callID: call.id))
                    let detail = Self.toolDetail(name: call.name, input: call.input)
                    out.append(
                        .toolCallDetail(callID: call.id, kind: detail.kind, target: detail.target, count: detail.count))
                }
                if let resolvedModel, !resolvedModel.isEmpty {
                    out.append(.modelResolved(resolvedModel))
                }
                return out
            }
            // Partial-message deltas already streamed this text; otherwise this message is its only delivery.
            let text = content.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined()
            if finalText.isEmpty, !text.isEmpty {
                finalText = text
                out.append(.textDelta(text))
            }
            if let resolvedModel, !resolvedModel.isEmpty {
                out.append(.modelResolved(resolvedModel))
            }
            return out
        }

        // Tool results come back as `tool_result` blocks inside the next `user` message.
        if type == "user",
            let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]]
        {
            return content.compactMap { item in
                guard (item["type"] as? String) == "tool_result" else { return nil }
                let callID = (item["tool_use_id"] as? String) ?? ""
                let isError = (item["is_error"] as? Bool) ?? false
                return .toolCallFinished(
                    name: toolNames.removeValue(forKey: callID) ?? "tool", callID: callID, isError: isError)
            }
        }

        if type == "result" {
            var events: [HarnessEvent] = []
            let resultText = obj["result"] as? String ?? ""
            // A dead `--resume` ID, an API error or a turn limit still ends in `result`, flagged `is_error`.
            let isError = (obj["is_error"] as? Bool) == true
            if !isError, !resultText.isEmpty {
                if finalText.isEmpty {
                    events.append(.textDelta(resultText))
                }
                finalText = resultText
            }
            if let costUSD = obj["total_cost_usd"] as? Double {
                let micros = Int64((costUSD * 1_000_000.0).rounded())
                let usage = obj["usage"] as? [String: Any]
                // Count cached prompt tokens too, matching Codex's `input_tokens` (which includes cached input).
                let inTok = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                    .reduce(0) { $0 + ((usage?[$1] as? Int) ?? 0) }
                let outTok = (usage?["output_tokens"] as? Int) ?? 0
                events.append(.usage(inputTokens: inTok, outputTokens: outTok, costMicros: micros))
            }
            if isError {
                let errors = (obj["errors"] as? [String] ?? []).joined(separator: "; ")
                let fallback = "Claude Code turn ended with \(obj["subtype"] as? String ?? "an error")"
                events.append(.failed(message: [resultText, errors].first { !$0.isEmpty } ?? fallback))
            }
            return events
        }

        if type == "error", let msg = (obj["error"] as? [String: Any])?["message"] as? String {
            return [.failed(message: msg)]
        }

        return []
    }

    static func toolDetail(name: String, input: [String: Any]?) -> (kind: HarnessToolKind, target: String?, count: Int?)
    {
        func str(_ key: String) -> String? {
            guard let raw = (input?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.isEmpty
            else { return nil }
            return raw
        }
        let lower = name.lowercased()
        if lower.hasPrefix("mcp__") {
            let target = (str("url") ?? str("file_path") ?? str("path") ?? str("query") ?? str("selector"))
                .map(HarnessToolKind.scrubURLTarget)
            return (.mcp, target, nil)
        }
        switch lower {
        case "read", "view", "read_file", "view_file":
            return (.read, str("file_path") ?? str("path") ?? str("target_file"), nil)
        case "edit", "write", "multiedit", "notebookedit", "edit_file", "write_file":
            let edits = input?["edits"] as? [[String: Any]]
            let primaryPath = str("file_path") ?? str("path") ?? str("notebook_path") ?? str("target_file")
            var firstEditPath: String?
            var distinctFiles = Set<String>()
            if let primaryPath {
                distinctFiles.insert(primaryPath)
            }
            if let edits {
                for edit in edits {
                    if let editPath =
                        (edit["file_path"] as? String ?? edit["path"] as? String ?? edit["target_file"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                        !editPath.isEmpty
                    {
                        if firstEditPath == nil { firstEditPath = editPath }
                        distinctFiles.insert(editPath)
                    }
                }
            }
            let count = distinctFiles.count > 1 ? distinctFiles.count : nil
            return (.edit, primaryPath ?? firstEditPath, count)
        case "bash", "execute_command", "run_command":
            let cmd = str("command") ?? str("cmd")
            let target = cmd.flatMap { HarnessToolKind.firstProgramToken(from: $0) }
            return (.command, target, nil)
        case "grep", "glob", "grep_search", "find_by_name":
            return (.codeSearch, str("pattern") ?? str("glob") ?? str("query") ?? str("path"), nil)
        case "websearch", "web_search", "search_web":
            return (.webSearch, str("query"), nil)
        case "webfetch", "web_fetch", "read_url_content":
            return (.fetch, str("url").map(HarnessToolKind.scrubURLTarget), nil)
        case "task", "agent", "invoke_subagent":
            return (.agent, str("description") ?? str("subagent_type") ?? str("role"), nil)
        default:
            let fallbackTarget = (str("file_path") ?? str("path") ?? str("url") ?? str("query"))
                .map(HarnessToolKind.scrubURLTarget)
            return (.other, fallbackTarget, nil)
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
            "mcpServers": [
                "ohm": [
                    "command": ohmBinaryPath,
                    "args": mcpArgs,
                    "env": env,
                ]
            ]
        ]
        let data = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        let fileURL = try SubprocessLifecycle.writePrivateFile(data, named: "mcp-config.json", in: dir)
        return (dir, fileURL)
    }
}
