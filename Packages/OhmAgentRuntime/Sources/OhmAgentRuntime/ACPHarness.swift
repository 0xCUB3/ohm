import Darwin
import Foundation
import OhmCore
import Synchronization

/// Transport C: Standard Agent Client Protocol (ACP) JSON-RPC 2.0 stdio subprocess adapter.
/// Supports `agy`, `antigravity-acp`, `opencode acp`, `gemini --experimental-acp`, `goose acp`,
/// or any custom ACP-compliant agent binary, attaching Ohm's `AF_UNIX` MCP server via `session/new`.
public actor ACPHarness: HarnessTransport {
    public nonisolated let kind: HarnessKind = .acp

    private struct WarmKey: Equatable, Sendable {
        let workingDirectoryPath: String
        let mcpSocketPath: String?
        let mcpNonce: String?
        let permissionMode: HarnessPermissionMode
        let persistSession: Bool

        init(request: HarnessRequest) {
            self.workingDirectoryPath = request.spawnDirectory.path
            self.mcpSocketPath = request.mcpSocketPath
            self.mcpNonce = request.mcpNonce
            self.permissionMode = request.effectivePermissionMode
            self.persistSession = request.persistSession
        }
    }

    private struct WarmSession: Sendable {
        let child: SubprocessLifecycle.PersistentChild
        var readBuffer: LineBuffer
        let sessionID: String
        var nextRPCID: Int
        let key: WarmKey
        let hasSentTurn: Bool
        let didLoadExisting: Bool
        let didFallbackFromResume: Bool
        let supportsLoadSession: Bool
        var initialModelID: String?
        var resolvedModelID: String?
        var effortConfigID: String?
        var appliedEffortValue: String?
    }

    private final class ActiveTurnBox: Sendable {
        private struct State {
            var inWriteFD: Int32
            var sessionID: String
            var interrupted = false
            var settled = false
        }

        private let state: Mutex<State>

        init(inWriteFD: Int32, sessionID: String) {
            self.state = Mutex(State(inWriteFD: inWriteFD, sessionID: sessionID))
        }

        func setSessionID(_ sessionID: String) {
            state.withLock { $0.sessionID = sessionID }
        }

        func prepareInterrupt() -> (fd: Int32, sessionID: String)? {
            state.withLock {
                guard !$0.settled, $0.inWriteFD >= 0, !$0.sessionID.isEmpty else { return nil }
                $0.interrupted = true
                return ($0.inWriteFD, $0.sessionID)
            }
        }

        func hasSessionOrSettled() -> Bool {
            state.withLock { $0.settled || !$0.sessionID.isEmpty }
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

    struct CallError: Error {
        let code: Int?
        let message: String

        init(code: Int? = nil, message: String) {
            self.code = code
            self.message = message
        }
    }

    // MARK: - Static Variables

    private static let interruptSettleTimeout: Duration = .seconds(2)

    // MARK: - Variables

    private let executablePath: String
    private let arguments: [String]
    public nonisolated let displayName: String
    private let ohmExecutablePath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private let warmIdleTimeoutSeconds: TimeInterval
    private let spareWarmIdleTimeoutSeconds: TimeInterval
    private let authMethodID: String?
    private let extraEnvironment: [String: String]
    private let strippedEnvironmentKeys: Set<String>
    private var activePID: pid_t?
    private var activeTurnBox: ActiveTurnBox?
    private var streamTask: Task<Void, Never>?
    /// Bumped per turn so a cancelled turn finishing late can't clear the next turn's `streamTask`.
    private var turnGeneration = 0
    private var prewarmTask: Task<Void, Never>?
    private var prewarmKey: WarmKey?
    private var prewarmGeneration = 0
    private var warmSession: WarmSession?
    private var idleReapTask: Task<Void, Never>?
    private var idleReapGeneration = 0
    private var supportsLoadSession = false
    private var startedSessionIDs: [UUID: String] = [:]
    public private(set) var lastSessionID: String?
    public private(set) var warmSessionReuseCount: Int = 0
    /// Agent processes spawned by this harness (turn 2+ on a warm session spawns none).
    public private(set) var spawnCount: Int = 0

    public var hasWarmSession: Bool {
        guard let warm = warmSession else { return false }
        return !warm.sessionID.isEmpty && SubprocessLifecycle.isRunning(warm.child.pid)
    }

    public func canResumeSession(sessionID: UUID) async -> Bool {
        supportsLoadSession && startedSessionIDs[sessionID] != nil
    }

    // MARK: - Initializers

    public init(
        executablePath: String,
        arguments: [String] = [],
        displayName: String = "ACP",
        ohmExecutablePath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        idleTimeoutSeconds: TimeInterval = 180.0,
        warmIdleTimeoutSeconds: TimeInterval = 600.0,
        spareWarmIdleTimeoutSeconds: TimeInterval = 90.0,
        authMethodID: String? = nil,
        extraEnvironment: [String: String] = [:],
        strippedEnvironmentKeys: Set<String> = []
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.displayName = displayName
        self.ohmExecutablePath = ohmExecutablePath
        self.ohmMCPBaseArgs = ohmMCPBaseArgs
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
        self.warmIdleTimeoutSeconds = max(1.0, warmIdleTimeoutSeconds)
        self.spareWarmIdleTimeoutSeconds = max(1.0, spareWarmIdleTimeoutSeconds)
        self.authMethodID = authMethodID
        self.extraEnvironment = extraEnvironment
        self.strippedEnvironmentKeys = strippedEnvironmentKeys
    }

    // MARK: - Actions - Lifecycle

    public func prewarm(request: HarnessRequest) async {
        guard request.persistSession, streamTask == nil else { return }
        let requestedKey = WarmKey(request: request)
        if let warm = warmSession,
            warm.key == requestedKey,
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
        let execPath = executablePath
        let args = arguments
        let agentName = displayName
        let ohmPath = ohmExecutablePath
        let baseMCPArgs = ohmMCPBaseArgs
        let idleTimeout = idleTimeoutSeconds
        let configuredAuthMethod = authMethodID
        let extraEnv = extraEnvironment
        let strippedEnv = strippedEnvironmentKeys
        let explicitResume = (request.resumeSessionID ?? "").isEmpty ? nil : request.resumeSessionID
        let effectiveResumeID = explicitResume ?? startedSessionIDs[request.sessionID]

        prewarmKey = requestedKey
        let task = Task.detached { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else {
                await self.finishPrewarm(generation: generation, session: nil)
                return
            }
            let environment = Self.childEnvironment(
                nonce: request.mcpNonce,
                extraEnvironment: extraEnv,
                strippedEnvironmentKeys: strippedEnv
            )
            let child: SubprocessLifecycle.PersistentChild
            switch SubprocessLifecycle.spawnPersistentChild(
                arguments: [execPath] + args,
                environment: environment,
                workingDirectory: request.spawnDirectory
            ) {
            case .success(let spawned):
                child = spawned
                await self.incrementSpawnCount()
            case .failure:
                await self.finishPrewarm(generation: generation, session: nil)
                return
            }
            let clock = ActivityClock()
            let watchdog = clock.startWatchdog(timeoutSeconds: min(idleTimeout, 20.0)) {
                SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
            }
            defer { watchdog.cancel() }
            var readBuffer = LineBuffer()
            var deniedPermission = false
            do throws(CallError) {
                var session = try await Self.prepareSession(
                    child: child,
                    readBuffer: &readBuffer,
                    clock: clock,
                    request: request,
                    key: requestedKey,
                    agentName: agentName,
                    execPath: execPath,
                    ohmPath: ohmPath,
                    baseMCPArgs: baseMCPArgs,
                    configuredAuthMethod: configuredAuthMethod,
                    resumeSessionID: effectiveResumeID,
                    deniedPermission: &deniedPermission,
                    onResumeCleared: { await self.clearSessionID(for: request.sessionID) }
                )
                try await Self.applyModelAndEffort(
                    session: &session,
                    request: request,
                    agentName: agentName,
                    clock: clock,
                    deniedPermission: &deniedPermission
                )
                await self.recordSessionMetadata(
                    requestSessionID: request.sessionID,
                    acpSessionID: session.sessionID,
                    supportsLoadSession: session.supportsLoadSession,
                    persist: request.persistSession
                )
                await self.finishPrewarm(generation: generation, session: session)
            } catch {
                SubprocessLifecycle.closeAndReap(child)
                await self.finishPrewarm(generation: generation, session: nil)
            }
        }
        prewarmTask = task
        await task.value
    }

    public func interrupt() async -> Bool {
        guard let stream = streamTask, let box = activeTurnBox else { return false }
        let clock = ContinuousClock()
        let readyDeadline = clock.now.advanced(by: .milliseconds(300))
        while !box.hasSessionOrSettled() && clock.now < readyDeadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        guard let info = box.prepareInterrupt() else { return false }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "session/cancel",
            "params": ["sessionId": info.sessionID],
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

        let agentName = displayName
        let idleTimeout = idleTimeoutSeconds
        let explicitResume = (request.resumeSessionID ?? "").isEmpty ? nil : request.resumeSessionID
        let effectiveResumeID = explicitResume ?? (request.persistSession ? startedSessionIDs[request.sessionID] : nil)

        var warm: WarmSession?
        let resumeMatchesWarm = explicitResume == nil || explicitResume == warmSession?.sessionID
        if request.persistSession,
            let candidate = warmSession,
            candidate.key == requestedKey,
            resumeMatchesWarm,
            SubprocessLifecycle.isRunning(candidate.child.pid)
        {
            warmSession = nil
            warm = candidate
            warmSessionReuseCount += 1
        } else if warmSession != nil {
            teardownWarmSession()
        }

        let child: SubprocessLifecycle.PersistentChild
        if let warm {
            child = warm.child
        } else {
            let environment = Self.childEnvironment(
                nonce: request.mcpNonce,
                extraEnvironment: extraEnvironment,
                strippedEnvironmentKeys: strippedEnvironmentKeys
            )
            switch SubprocessLifecycle.spawnPersistentChild(
                arguments: [executablePath] + arguments,
                environment: environment,
                workingDirectory: request.spawnDirectory
            ) {
            case .success(let spawned):
                child = spawned
                spawnCount += 1
            case .failure(let error):
                return AsyncStream { continuation in
                    continuation.yield(.failed(message: "posix_spawn failed for \(agentName) (\(error.status))"))
                    continuation.finish()
                }
            }
        }
        // The actor knows the PID before any blocking read, so stop() can always kill a child that hangs mid-handshake.
        let turnBox = ActiveTurnBox(inWriteFD: child.inWriteFD, sessionID: warm?.sessionID ?? "")
        activePID = child.pid
        activeTurnBox = turnBox
        let ohmPath = ohmExecutablePath
        let resumed = warm
        let baseMCPArgs = ohmMCPBaseArgs
        let execPath = executablePath
        let configuredAuthMethod = authMethodID

        return AsyncStream { continuation in
            let task = Task.detached {
                let clock = ActivityClock()
                let watchdog = clock.startWatchdog(
                    timeoutSeconds: idleTimeout,
                    isBusy: request.isToolCallBusy,
                    isWaitingForPerson: request.isWaitingForPerson
                ) {
                    SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                }
                var keepWarm = false
                defer {
                    watchdog.cancel()
                    turnBox.markSettled()
                    Task { await self.clearActiveTurnBox(turnBox) }
                    if !keepWarm {
                        SubprocessLifecycle.closeAndReap(child)
                        Task { await self.clearActivePID(matching: child.pid) }
                    }
                }

                var readBuffer = resumed?.readBuffer ?? LineBuffer()
                var finalText = ""
                var toolNames: [String: String] = [:]
                var toolKinds: [String: HarnessToolKind] = [:]
                var suppressedToolCallIDs: Set<String> = []
                var ohmMCPCallIDs: Set<String> = []
                var deniedPermissionInTurn = false
                let hasOhmMCP = !(request.mcpSocketPath ?? "").isEmpty

                do throws(CallError) {
                    var session: WarmSession
                    if let resumed {
                        session = resumed
                    } else {
                        session = try await Self.prepareSession(
                            child: child,
                            readBuffer: &readBuffer,
                            clock: clock,
                            request: request,
                            key: requestedKey,
                            agentName: agentName,
                            execPath: execPath,
                            ohmPath: ohmPath,
                            baseMCPArgs: baseMCPArgs,
                            configuredAuthMethod: configuredAuthMethod,
                            resumeSessionID: effectiveResumeID,
                            deniedPermission: &deniedPermissionInTurn,
                            onResumeCleared: { await self.clearSessionID(for: request.sessionID) }
                        )
                    }
                    turnBox.setSessionID(session.sessionID)
                    await self.recordSessionMetadata(
                        requestSessionID: request.sessionID,
                        acpSessionID: session.sessionID,
                        supportsLoadSession: session.supportsLoadSession,
                        persist: request.persistSession
                    )
                    if resumed != nil {
                        // Sync readBuffer back into local session before applying model/effort.
                        session.readBuffer = readBuffer
                    }
                    try await Self.applyModelAndEffort(
                        session: &session,
                        request: request,
                        agentName: agentName,
                        clock: clock,
                        deniedPermission: &deniedPermissionInTurn
                    )
                    readBuffer = session.readBuffer
                    if let resolvedModelID = session.resolvedModelID, !resolvedModelID.isEmpty {
                        continuation.yield(.modelResolved(resolvedModelID))
                    }

                    let usePersistentPrompt = session.hasSentTurn || session.didLoadExisting
                    let promptRequest =
                        (!usePersistentPrompt && session.didFallbackFromResume)
                        ? request.withPrompt(request.fallbackPrompt) : request
                    let promptText =
                        usePersistentPrompt
                        ? promptRequest.userMessageForPersistentTurn : Self.combinedPrompt(for: promptRequest)
                    let promptID = session.nextRPCID
                    let result = try await Self.call(
                        "session/prompt",
                        params: [
                            "sessionId": session.sessionID,
                            "prompt": [["type": "text", "text": promptText]],
                        ],
                        id: promptID,
                        child: child,
                        agentName: agentName,
                        buffer: &readBuffer,
                        clock: clock,
                        permissionMode: request.effectivePermissionMode,
                        policyContext: request.policyContext,
                        hasOhmMCP: hasOhmMCP,
                        deniedPermission: &deniedPermissionInTurn
                    ) { obj in
                        for event in Self.parseSessionUpdates(
                            obj, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                            suppressedToolCallIDs: &suppressedToolCallIDs, ohmMCPCallIDs: &ohmMCPCallIDs)
                        {
                            continuation.yield(event)
                        }
                    }
                    let wasInterrupted = turnBox.wasInterrupted()
                    if finalText.isEmpty, let resultText = result["text"] as? String, !resultText.isEmpty {
                        finalText = resultText
                        continuation.yield(.textDelta(resultText))
                    }
                    let isEmptyFinalText = finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let stopReason = (result["stopReason"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    if isEmptyFinalText, deniedPermissionInTurn {
                        let failureMessage =
                            request.policyContext.approvalHandler != nil
                            ? "\(agentName)'s local action was denied in Guard Mode."
                            : "\(agentName) tried to run a blocked local command in Guard Mode. Ask it to use Ohm's browser tools, or bind a project folder with Full Access."
                        continuation.yield(.failed(message: failureMessage))
                    } else if isEmptyFinalText, let stopReason, !stopReason.isEmpty, stopReason != "end_turn" {
                        continuation.yield(
                            .failed(
                                message: Self.emptyResponseFailureMessage(
                                    stopReason: stopReason, agentName: agentName)))
                    } else {
                        continuation.yield(.completed(finalText: finalText))
                    }

                    if request.persistSession, !Task.isCancelled || wasInterrupted,
                        SubprocessLifecycle.isRunning(child.pid)
                    {
                        keepWarm = await self.parkWarmSession(
                            WarmSession(
                                child: child,
                                readBuffer: readBuffer,
                                sessionID: session.sessionID,
                                nextRPCID: promptID + 1,
                                key: requestedKey,
                                hasSentTurn: true,
                                didLoadExisting: session.didLoadExisting,
                                didFallbackFromResume: false,
                                supportsLoadSession: session.supportsLoadSession,
                                initialModelID: session.initialModelID,
                                resolvedModelID: session.resolvedModelID,
                                effortConfigID: session.effortConfigID,
                                appliedEffortValue: session.appliedEffortValue
                            ),
                            allowWhileCancelled: wasInterrupted
                        )
                    }
                } catch {
                    if !Task.isCancelled {
                        // Reap first so the stderr pipe hits EOF and the tail is complete.
                        SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                        SubprocessLifecycle.reap(pid: child.pid, blocking: true)
                        let message =
                            if let timeoutReason = clock.timeoutReason {
                                ActivityClock.timeoutMessage(agentName: agentName, reason: timeoutReason)
                            } else {
                                child.stderr.annotate(error.message)
                            }
                        continuation.yield(.failed(message: message))
                    }
                }
                await self.clearStreamTask(generation: generation)
                continuation.finish()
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
            activePID = nil
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid, blocking: true)
        }
        await priorStream?.value
    }

    // MARK: - Mutators

    private func incrementSpawnCount() { spawnCount += 1 }

    private func clearActiveTurnBox(_ box: ActiveTurnBox) {
        if activeTurnBox === box { activeTurnBox = nil }
    }

    private func clearSessionID(for requestSessionID: UUID) {
        startedSessionIDs.removeValue(forKey: requestSessionID)
    }

    private func recordSessionMetadata(
        requestSessionID: UUID,
        acpSessionID: String,
        supportsLoadSession: Bool,
        persist: Bool
    ) {
        if supportsLoadSession {
            self.supportsLoadSession = true
        }
        if !acpSessionID.isEmpty {
            lastSessionID = acpSessionID
            if persist && supportsLoadSession {
                startedSessionIDs[requestSessionID] = acpSessionID
            }
        }
    }

    private func cancelPrewarm() {
        prewarmGeneration += 1
        prewarmKey = nil
        prewarmTask?.cancel()
        prewarmTask = nil
    }

    private func finishPrewarm(generation: Int, session: WarmSession?) {
        guard generation == prewarmGeneration else {
            if let session { SubprocessLifecycle.closeAndReap(session.child) }
            return
        }
        prewarmTask = nil
        prewarmKey = nil
        guard let session else { return }
        guard streamTask == nil, SubprocessLifecycle.isRunning(session.child.pid) else {
            SubprocessLifecycle.closeAndReap(session.child)
            return
        }
        if !parkWarmSession(session, timeoutSeconds: spareWarmIdleTimeoutSeconds) {
            SubprocessLifecycle.closeAndReap(session.child)
        }
    }

    private func parkWarmSession(
        _ session: WarmSession,
        timeoutSeconds: TimeInterval? = nil,
        allowWhileCancelled: Bool = false
    ) -> Bool {
        guard allowWhileCancelled || !Task.isCancelled else { return false }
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
            SubprocessLifecycle.closeAndReap(warm.child)
        }
    }

    private func clearStreamTask(generation: Int) {
        if generation == turnGeneration { streamTask = nil }
    }

    private func clearActivePID(matching pid: pid_t) {
        if activePID == pid { activePID = nil }
    }

    // MARK: - Actions - Session Setup

    private static func prepareSession(
        child: SubprocessLifecycle.PersistentChild,
        readBuffer: inout LineBuffer,
        clock: ActivityClock,
        request: HarnessRequest,
        key: WarmKey,
        agentName: String,
        execPath: String,
        ohmPath: String,
        baseMCPArgs: [String],
        configuredAuthMethod: String?,
        resumeSessionID: String?,
        deniedPermission: inout Bool,
        onResumeCleared: () async -> Void
    ) async throws(CallError) -> WarmSession {
        let hasOhmMCP = !(request.mcpSocketPath ?? "").isEmpty
        var rpcID = 1
        func call(_ method: String, _ params: [String: Any]) async throws(CallError) -> [String: Any] {
            let currentID = rpcID
            rpcID += 1
            return try await Self.call(
                method, params: params, id: currentID, child: child, agentName: agentName,
                buffer: &readBuffer, clock: clock, permissionMode: request.effectivePermissionMode,
                policyContext: request.policyContext, hasOhmMCP: hasOhmMCP,
                deniedPermission: &deniedPermission, onNotification: { _ in }
            )
        }

        let initResult = try await call(
            "initialize",
            [
                "protocolVersion": 1,
                "clientInfo": ["name": "ohm", "version": "1.0.0"],
                "clientCapabilities": [
                    "fs": ["readTextFile": false, "writeTextFile": false], "terminal": false,
                ],
            ]
        )
        let capabilities = initResult["agentCapabilities"] as? [String: Any]
        let loadSupported = (capabilities?["loadSession"] as? Bool) == true

        let authMethods = Self.parseAuthMethodIDs(from: initResult)
        let resolvedAuthMethod = Self.resolveAuthMethodID(
            configured: configuredAuthMethod,
            authMethods: authMethods,
            displayName: agentName,
            executablePath: execPath
        )
        let hasConfiguredAuth =
            configuredAuthMethod?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let shouldAuthenticateEagerly =
            hasConfiguredAuth
            || Self.isAntigravityAgent(displayName: agentName, executablePath: execPath)
        var attemptedAuth = false
        if shouldAuthenticateEagerly, let methodID = resolvedAuthMethod {
            attemptedAuth = true
            do throws(CallError) {
                _ = try await call("authenticate", ["methodId": methodID])
            } catch {
                throw CallError(
                    code: error.code,
                    message: Self.formatCallError(error, displayName: agentName)
                )
            }
        }

        let mcpServers = Self.buildMCPServersPayload(
            ohmExecutablePath: ohmPath,
            ohmMCPBaseArgs: baseMCPArgs,
            socketPath: request.mcpSocketPath,
            nonce: request.mcpNonce
        )
        let cwd = request.spawnDirectory.path

        if loadSupported, let resumeID = resumeSessionID, !resumeID.isEmpty {
            do throws(CallError) {
                let loadResult = try await call(
                    "session/load",
                    [
                        "sessionId": resumeID,
                        "cwd": cwd,
                        "mcpServers": mcpServers,
                    ]
                )
                let loadedID =
                    (loadResult["sessionId"] as? String)
                    ?? (loadResult["session_id"] as? String)
                    ?? resumeID
                let initialModelID = Self.currentModel(in: loadResult)
                return WarmSession(
                    child: child,
                    readBuffer: readBuffer,
                    sessionID: loadedID,
                    nextRPCID: rpcID,
                    key: key,
                    hasSentTurn: false,
                    didLoadExisting: true,
                    didFallbackFromResume: false,
                    supportsLoadSession: true,
                    initialModelID: initialModelID,
                    resolvedModelID: initialModelID,
                    effortConfigID: Self.extractEffortConfigID(from: loadResult),
                    appliedEffortValue: nil
                )
            } catch {
                if error.code == nil || Task.isCancelled {
                    throw error
                }
                await onResumeCleared()
            }
        }

        let sessionParams: [String: Any] = [
            "cwd": cwd,
            "permissionMode": request.effectivePermissionMode.rawValue,
            "mcpServers": mcpServers,
        ]
        let session: [String: Any]
        do throws(CallError) {
            session = try await call("session/new", sessionParams)
        } catch {
            if error.code == -32000, !attemptedAuth, let methodID = resolvedAuthMethod {
                attemptedAuth = true
                do throws(CallError) {
                    _ = try await call("authenticate", ["methodId": methodID])
                    session = try await call("session/new", sessionParams)
                } catch {
                    throw CallError(
                        code: error.code,
                        message: Self.formatCallError(error, displayName: agentName)
                    )
                }
            } else {
                throw CallError(
                    code: error.code,
                    message: Self.formatCallError(error, displayName: agentName)
                )
            }
        }
        let sessionID = (session["sessionId"] as? String) ?? (session["session_id"] as? String) ?? ""
        guard !sessionID.isEmpty else {
            throw CallError(message: "\(agentName) session/new response missing sessionId")
        }
        let initialModelID = Self.currentModel(in: session)
        return WarmSession(
            child: child,
            readBuffer: readBuffer,
            sessionID: sessionID,
            nextRPCID: rpcID,
            key: key,
            hasSentTurn: false,
            didLoadExisting: false,
            didFallbackFromResume: !(resumeSessionID ?? "").isEmpty,
            supportsLoadSession: loadSupported,
            initialModelID: initialModelID,
            resolvedModelID: initialModelID,
            effortConfigID: Self.extractEffortConfigID(from: session),
            appliedEffortValue: nil
        )
    }

    private static func applyModelAndEffort(
        session: inout WarmSession,
        request: HarnessRequest,
        agentName: String,
        clock: ActivityClock,
        deniedPermission: inout Bool
    ) async throws(CallError) {
        let hasOhmMCP = !(request.mcpSocketPath ?? "").isEmpty
        let target = request.model == "default" ? session.initialModelID : request.model
        if let requestedModel = target?.trimmingCharacters(in: .whitespacesAndNewlines),
            !requestedModel.isEmpty, requestedModel != session.resolvedModelID
        {
            _ = try await Self.call(
                "session/set_model",
                params: ["sessionId": session.sessionID, "modelId": requestedModel],
                id: session.nextRPCID,
                child: session.child,
                agentName: agentName,
                buffer: &session.readBuffer,
                clock: clock,
                permissionMode: request.effectivePermissionMode,
                policyContext: request.policyContext,
                hasOhmMCP: hasOhmMCP,
                deniedPermission: &deniedPermission,
                onNotification: { _ in }
            )
            session.resolvedModelID = requestedModel
            session.appliedEffortValue = nil
            session.nextRPCID += 1
        }
        if let configID = session.effortConfigID {
            let desiredEffort =
                agentName == "Pi"
                ? request.reasoningEffort.rawValue : Self.acpEffortValue(for: request.reasoningEffort)
            if desiredEffort != session.appliedEffortValue {
                let params = ["sessionId": session.sessionID, "configId": configID, "value": desiredEffort]
                if agentName == "Pi" {
                    _ = try await Self.call(
                        "session/set_config_option",
                        params: params,
                        id: session.nextRPCID,
                        child: session.child,
                        agentName: agentName,
                        buffer: &session.readBuffer,
                        clock: clock,
                        permissionMode: request.effectivePermissionMode,
                        policyContext: request.policyContext,
                        hasOhmMCP: hasOhmMCP,
                        deniedPermission: &deniedPermission,
                        onNotification: { _ in }
                    )
                    session.appliedEffortValue = desiredEffort
                } else if (try? await Self.call(
                    "session/set_config_option",
                    params: params,
                    id: session.nextRPCID,
                    child: session.child,
                    agentName: agentName,
                    buffer: &session.readBuffer,
                    clock: clock,
                    permissionMode: request.effectivePermissionMode,
                    policyContext: request.policyContext,
                    hasOhmMCP: hasOhmMCP,
                    deniedPermission: &deniedPermission,
                    onNotification: { _ in }
                )) != nil {
                    session.appliedEffortValue = desiredEffort
                }
                session.nextRPCID += 1
            }
        }
    }

    // MARK: - Actions - ACP Protocol & Stream Helpers

    static func childEnvironment(
        nonce: String?,
        extraEnvironment: [String: String] = [:],
        strippedEnvironmentKeys: Set<String> = [],
        base: [String: String]? = nil
    ) -> [String: String] {
        var environment = SubprocessLifecycle.loginEnvironment(base: base, nonce: nonce)
        for key in strippedEnvironmentKeys {
            environment.removeValue(forKey: key)
        }
        for (key, value) in extraEnvironment {
            environment[key] = value
        }
        return environment
    }

    static func parseAuthMethodIDs(from initializeResult: [String: Any]) -> [String] {
        guard let methods = initializeResult["authMethods"] as? [[String: Any]] else { return [] }
        return methods.compactMap {
            let trimmed = ($0["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
    }

    static func isAntigravityAgent(displayName: String, executablePath: String) -> Bool {
        let lowerDisplay = displayName.lowercased()
        let binaryName = URL(fileURLWithPath: executablePath).lastPathComponent.lowercased()
        return lowerDisplay.contains("antigravity")
            || binaryName == "agy"
            || binaryName.contains("antigravity")
    }

    static func resolveAuthMethodID(
        configured: String?,
        authMethods: [String],
        displayName: String,
        executablePath: String
    ) -> String? {
        if let configured = configured?.trimmingCharacters(in: .whitespacesAndNewlines), !configured.isEmpty {
            if configured == "oauth-business",
                !authMethods.contains("oauth-business"),
                authMethods.contains("oauth-personal")
            {
                return "oauth-personal"
            }
            return configured
        }
        if authMethods.contains("oauth-personal") {
            return "oauth-personal"
        }
        if isAntigravityAgent(displayName: displayName, executablePath: executablePath) {
            return authMethods.first
        }
        return nil
    }

    private static func isAuthError(_ error: CallError) -> Bool {
        if error.code == -32000 { return true }
        let lower = error.message.lowercased()
        return lower.contains("no browser is available")
            || lower.contains("authentication required")
            || lower.contains("not authenticated")
            || lower.contains("unauthenticated")
    }

    private static func formatCallError(_ error: CallError, displayName: String) -> String {
        if isAuthError(error) {
            return "Authentication required. Sign in to \(displayName) in Settings → Providers."
        }
        return error.message
    }

    static func currentModel(in session: [String: Any]) -> String? {
        let options = session["configOptions"] as? [[String: Any]]
        let model = options?.first { $0["category"] as? String == "model" || $0["id"] as? String == "model" }
        let id =
            model?["currentValue"] as? String ?? (session["models"] as? [String: Any])?["currentModelId"] as? String
        return id?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractEffortConfigID(from session: [String: Any]) -> String? {
        let known: Set<String> = ["thought_level", "reasoning_effort", "thinking_level", "effort", "thinking"]
        let options = session["configOptions"] as? [[String: Any]]
        return options?.first {
            known.contains(($0["id"] as? String)?.lowercased() ?? "")
                || known.contains(($0["category"] as? String)?.lowercased() ?? "")
        }?["id"] as? String
    }

    private static func acpEffortValue(for effort: HarnessReasoningEffort) -> String {
        switch effort {
        case .off, .minimal, .low: return "low"
        case .medium: return "medium"
        case .high, .xhigh, .max: return "high"
        }
    }

    static func combinedPrompt(for request: HarnessRequest) -> String {
        if let sys = request.resolvedSystemInstructions?.trimmingCharacters(in: .whitespacesAndNewlines),
            !sys.isEmpty
        {
            return "\(sys)\n\n\(request.prompt)"
        }
        return request.prompt
    }

    static func buildMCPServersPayload(
        ohmExecutablePath: String,
        ohmMCPBaseArgs: [String],
        socketPath: String?,
        nonce: String?
    ) -> [[String: Any]] {
        guard let socketPath, !socketPath.isEmpty else { return [] }
        var mcpArgs = ohmMCPBaseArgs + ["--socket", socketPath]
        var envList: [[String: String]] = []
        if let nonce, !nonce.isEmpty {
            mcpArgs.append(contentsOf: ["--nonce", nonce])
            envList.append(["name": "OHM_MCP_NONCE", "value": nonce])
        }
        return [["name": "ohm", "command": ohmExecutablePath, "args": mcpArgs, "env": envList]]
    }

    static func emptyResponseFailureMessage(stopReason: String, agentName: String) -> String {
        switch stopReason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "max_tokens":
            return "Reached the token limit before producing an answer."
        case "max_turn_requests":
            return "Reached the maximum number of tool steps before producing an answer."
        case "refusal", "refused":
            return "The request was declined."
        case "cancelled", "canceled":
            return "\(agentName) stopped before producing an answer."
        default:
            let readable = stopReason.replacingOccurrences(of: "_", with: " ")
            return "\(agentName) stopped before producing an answer (\(readable))."
        }
    }

    private static let exactLabelACPKinds: Set<String> = ["read", "edit", "execute", "fetch"]
    private static let readOnlyACPKinds: Set<String> = ["read", "search", "list"]

    public static func parseSessionUpdates(
        _ obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String]
    ) -> [HarnessEvent] {
        var toolKinds: [String: HarnessToolKind] = [:]
        var suppressedToolCallIDs: Set<String> = []
        var ohmMCPCallIDs: Set<String> = []
        return parseSessionUpdates(
            obj, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
            suppressedToolCallIDs: &suppressedToolCallIDs, ohmMCPCallIDs: &ohmMCPCallIDs)
    }

    public static func parseSessionUpdates(
        _ obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String],
        toolKinds: inout [String: HarnessToolKind]
    ) -> [HarnessEvent] {
        var suppressedToolCallIDs: Set<String> = []
        var ohmMCPCallIDs: Set<String> = []
        return parseSessionUpdates(
            obj, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
            suppressedToolCallIDs: &suppressedToolCallIDs, ohmMCPCallIDs: &ohmMCPCallIDs)
    }

    public static func parseSessionUpdates(
        _ obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String],
        toolKinds: inout [String: HarnessToolKind],
        suppressedToolCallIDs: inout Set<String>
    ) -> [HarnessEvent] {
        var ohmMCPCallIDs: Set<String> = []
        return parseSessionUpdates(
            obj, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
            suppressedToolCallIDs: &suppressedToolCallIDs, ohmMCPCallIDs: &ohmMCPCallIDs)
    }

    public static func parseSessionUpdates(
        _ obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String],
        toolKinds: inout [String: HarnessToolKind],
        suppressedToolCallIDs: inout Set<String>,
        ohmMCPCallIDs: inout Set<String>
    ) -> [HarnessEvent] {
        guard (obj["method"] as? String) == "session/update",
            let params = obj["params"] as? [String: Any]
        else {
            return []
        }
        let update = (params["update"] as? [String: Any]) ?? params
        let kind = (update["sessionUpdate"] as? String) ?? (update["type"] as? String) ?? ""

        switch kind {
        case "agent_message_chunk":
            if let meta = update["_meta"] as? [String: Any],
                let pi = meta["pi"] as? [String: Any],
                pi["event"] as? String == "turn_stats"
            {
                return []
            }
            if let text = extractChunkText(from: update), !text.isEmpty {
                finalText.append(text)
                return [.textDelta(text)]
            }
            return []

        case "agent_thought_chunk":
            if let text = extractChunkText(from: update), !text.isEmpty {
                return [.reasoningDelta(text)]
            }
            return []

        case "tool_call", "tool_call_update":
            let isStart = kind == "tool_call"
            let callID =
                (update["toolCallId"] as? String)
                ?? (update["callId"] as? String)
                ?? (update["id"] as? String)
                ?? (isStart ? UUID().uuidString : "")
            let status = ((update["status"] as? String) ?? "").lowercased()
            let isTerminal = status == "completed" || status == "failed"

            let rawKind = ((update["kind"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let unwrappedMCP = unwrapMCPToolCall(from: update)
            let rawInputDict = (update["rawInput"] as? [String: Any]) ?? (update["arguments"] as? [String: Any])
            let explicitServer = mcpServerName(in: rawInputDict) ?? mcpServerName(in: update)
            let isFrameOhmMCP =
                (unwrappedMCP.map { HarnessToolKind.isOhmToolName($0.toolName, server: $0.server) } ?? false)
                || explicitServer == "ohm"
            let isKnownOhmMCP = !callID.isEmpty && ohmMCPCallIDs.contains(callID)
            let isOhmMCP = isFrameOhmMCP || isKnownOhmMCP
            let isAnyMCP = unwrappedMCP != nil || explicitServer != nil || rawKind == "mcp" || isKnownOhmMCP

            if isStart {
                if !isOhmMCP, isInternalAgentRuntimeCall(update, rawKind: rawKind) {
                    if !callID.isEmpty { suppressedToolCallIDs.insert(callID) }
                    return []
                }
                if isFrameOhmMCP, !callID.isEmpty {
                    ohmMCPCallIDs.insert(callID)
                }
            } else {
                if !callID.isEmpty, suppressedToolCallIDs.contains(callID) {
                    if isTerminal {
                        suppressedToolCallIDs.remove(callID)
                        toolNames.removeValue(forKey: callID)
                        toolKinds.removeValue(forKey: callID)
                        ohmMCPCallIDs.remove(callID)
                    }
                    return []
                }
                let isAlreadyVisible = !callID.isEmpty && toolNames[callID] != nil
                if !isAlreadyVisible, !isOhmMCP, isInternalAgentRuntimeCall(update, rawKind: rawKind) {
                    if !isTerminal, !callID.isEmpty {
                        suppressedToolCallIDs.insert(callID)
                        toolNames.removeValue(forKey: callID)
                        toolKinds.removeValue(forKey: callID)
                    }
                    return []
                }
            }

            let useKindAsName = !isAnyMCP && Self.exactLabelACPKinds.contains(rawKind)
            let rawName: String =
                if let unwrappedMCP {
                    unwrappedMCP.toolName
                } else if isStart {
                    if useKindAsName {
                        rawKind
                    } else {
                        (update["title"] as? String)
                            ?? (update["name"] as? String)
                            ?? (update["tool"] as? String)
                            ?? (!isAnyMCP && !rawKind.isEmpty ? rawKind : "tool")
                    }
                } else {
                    toolNames[callID]
                        ?? (useKindAsName ? rawKind : nil)
                        ?? (update["title"] as? String)
                        ?? (update["name"] as? String)
                        ?? (update["tool"] as? String)
                        ?? (!isAnyMCP && !rawKind.isEmpty ? rawKind : "tool")
                }
            let isNonOhmMCP =
                unwrappedMCP.map { !HarnessToolKind.isOhmToolName($0.toolName, server: $0.server) } ?? false
            let sanitizedRawName =
                (!isAnyMCP && HarnessToolKind.isAgentRuntimePath(rawName))
                ? (!rawKind.isEmpty ? rawKind : "tool")
                : rawName
            let name = isNonOhmMCP ? sanitizedRawName : HarnessToolKind.canonicalOhmToolName(sanitizedRawName)
            let hasDetailFields =
                unwrappedMCP != nil
                || update["kind"] != nil
                || (update["locations"] as? [[String: Any]])?.isEmpty == false
                || update["rawInput"] != nil
                || update["args"] != nil
                || update["arguments"] != nil

            if isStart {
                toolNames[callID] = name
                var out: [HarnessEvent] = [.toolCallStarted(name: name, callID: callID)]
                if hasDetailFields {
                    let detail = toolDetail(from: update, name: name, cachedKind: toolKinds[callID])
                    if detail.kind != .other { toolKinds[callID] = detail.kind }
                    out.append(
                        .toolCallDetail(
                            callID: callID, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: update)))
                }
                return out
            }

            if isTerminal {
                let cachedKind = toolKinds.removeValue(forKey: callID)
                toolNames.removeValue(forKey: callID)
                ohmMCPCallIDs.remove(callID)
                let isError = status == "failed"
                var out: [HarnessEvent] = [
                    .toolCallFinished(
                        name: name, callID: callID, isError: isError,
                        failure: isError ? HarnessEvent.failureText(update["content"] ?? update["rawOutput"]) : nil)
                ]
                if hasDetailFields {
                    let detail = toolDetail(from: update, name: name, cachedKind: cachedKind)
                    if !detail.didScrubRuntimePath {
                        out.append(
                            .toolCallDetail(
                                callID: callID, kind: detail.kind, target: detail.target, count: detail.count,
                                intent: HarnessToolKind.intent(in: update)))
                    }
                }
                return out
            }
            if hasDetailFields, !callID.isEmpty {
                let detail = toolDetail(from: update, name: name, cachedKind: toolKinds[callID])
                if detail.kind != .other { toolKinds[callID] = detail.kind }
                if !detail.didScrubRuntimePath {
                    return [
                        .toolCallDetail(
                            callID: callID, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: update))
                    ]
                }
            }
            return []

        default:
            return []
        }
    }

    private static func isReadOnlyOperation(_ update: [String: Any], rawKind: String) -> Bool {
        if readOnlyACPKinds.contains(rawKind) {
            return true
        }
        guard rawKind.isEmpty else {
            return false
        }
        guard
            let title = (update["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            !title.isEmpty
        else {
            return false
        }
        let readPrefixes = [
            "read", "open", "view", "inspect", "list", "find", "search", "grep", "glob", "locate", "ls", "cat",
        ]
        return readPrefixes.contains { prefix in
            title == prefix
                || title.hasPrefix(prefix + " ")
                || title.hasPrefix(prefix + "_")
                || title.hasPrefix(prefix + "-")
                || title.hasPrefix(prefix + "(")
        }
    }

    private static func isInternalAgentRuntimeCall(_ update: [String: Any], rawKind: String) -> Bool {
        guard isReadOnlyOperation(update, rawKind: rawKind) else { return false }
        if let locations = update["locations"] as? [[String: Any]] {
            for location in locations {
                for key in ["path", "uri"] {
                    if let value = location[key] as? String, HarnessToolKind.isAgentRuntimePath(value) {
                        return true
                    }
                }
            }
        }
        let pathKeys = ["path", "file_path", "filePath", "uri", "target", "target_file"]
        for containerKey in ["rawInput", "arguments", "args"] {
            if let dict = update[containerKey] as? [String: Any] {
                for key in pathKeys {
                    if let value = dict[key] as? String, HarnessToolKind.isAgentRuntimePath(value) {
                        return true
                    }
                }
            } else if let str = update[containerKey] as? String, HarnessToolKind.isAgentRuntimePath(str) {
                return true
            }
        }
        if let title = update["title"] as? String, HarnessToolKind.isAgentRuntimePath(title) {
            return true
        }
        return false
    }

    private static func scrubDetailTarget(_ raw: String?) -> (target: String?, didScrub: Bool) {
        guard let raw else { return (nil, false) }
        let cleaned = shortenEscapingPath(HarnessToolKind.scrubURLTarget(raw))
        if HarnessToolKind.isAgentRuntimePath(raw) || HarnessToolKind.isAgentRuntimePath(cleaned) {
            return (nil, true)
        }
        return (cleaned, false)
    }

    static func shortenEscapingPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        guard normalized.hasPrefix("../") else { return trimmed }
        let last = (normalized as NSString).lastPathComponent
        return last.isEmpty || last == ".." || last == "." ? trimmed : last
    }

    static func cleanACPTitle(_ rawTitle: String, rawKind: String) -> String? {
        func stripBackticks(_ s: String) -> String {
            var r = s.trimmingCharacters(in: .whitespacesAndNewlines)
            while r.hasPrefix("`") { r = String(r.dropFirst()) }
            while r.hasSuffix("`") { r = String(r.dropLast()) }
            return r.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var title = stripBackticks(rawTitle)
        guard !title.isEmpty, title.lowercased() != rawKind else { return nil }
        let verbs = [
            "fetching ", "fetched ", "fetch ",
            "reading ", "read ",
            "opening ", "opened ", "open ",
            "inspecting ", "inspected ", "inspect ",
            "viewing ", "viewed ", "view ",
            "editing ", "edited ", "edit ",
            "writing ", "wrote ", "write ",
            "listing ", "listed ", "list ",
            "running ", "ran ", "run ",
            "searching ", "searched ", "search ",
            "calling ", "called ", "call ",
        ]
        if let prefix = verbs.first(where: { title.lowercased().hasPrefix($0) }) {
            let remainder = stripBackticks(String(title.dropFirst(prefix.count)))
            if !remainder.isEmpty { title = remainder }
        }
        let nouns = ["files ", "file ", "directory ", "folder "]
        if let prefix = nouns.first(where: { title.lowercased().hasPrefix($0) }) {
            let remainder = stripBackticks(String(title.dropFirst(prefix.count)))
            if !remainder.isEmpty { title = remainder }
        }
        if HarnessToolKind.isAgentRuntimePath(title) { return nil }
        title = shortenEscapingPath(title)
        return title.isEmpty ? nil : title
    }

    private static func unwrapMCPToolCall(
        from update: [String: Any]
    ) -> (server: String?, toolName: String, arguments: [String: Any]?)? {
        let container = (update["rawInput"] as? [String: Any]) ?? (update["args"] as? [String: Any])
        guard let container,
            let rawTool = (container["ToolName"] as? String) ?? (container["toolName"] as? String)
        else { return nil }
        let toolName = rawTool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !toolName.isEmpty else { return nil }
        let server = mcpServerName(in: container)
        guard server != nil || ((update["name"] as? String)?.lowercased() == "call_mcp_tool") else { return nil }
        let arguments = (container["Arguments"] as? [String: Any]) ?? (container["arguments"] as? [String: Any])
        return (server, toolName, arguments)
    }

    private static func toolDetail(
        from update: [String: Any],
        name: String,
        cachedKind: HarnessToolKind? = nil
    ) -> (kind: HarnessToolKind, target: String?, count: Int?, didScrubRuntimePath: Bool) {
        if let mcp = unwrapMCPToolCall(from: update) {
            let mappedKind = HarnessToolKind.ohmToolKind(for: mcp.toolName, server: mcp.server) ?? .mcp
            let extracted = HarnessToolKind.extractTarget(
                from: mcp.arguments,
                keys: ["query", "url", "urls", "file_path", "path", "pattern", "command", "cmd"])
            let scrubbed = scrubDetailTarget(extracted.target)
            return (mappedKind, scrubbed.target, scrubbed.didScrub ? nil : extracted.count, scrubbed.didScrub)
        }

        let rawKind = ((update["kind"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = name.lowercased()
        let locations = update["locations"] as? [[String: Any]]
        let locationPath = locations?.compactMap {
            ($0["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty }
        let rawInput = (update["rawInput"] as? [String: Any]) ?? (update["arguments"] as? [String: Any])

        let explicitServer = mcpServerName(in: rawInput) ?? mcpServerName(in: update)
        if let ohmKind = HarnessToolKind.ohmToolKind(for: name, server: explicitServer) {
            let target =
                locationPath
                ?? HarnessToolKind.extractTarget(
                    from: rawInput, keys: ["url", "urls", "file_path", "path", "query", "pattern", "command", "cmd"]
                ).target
            let scrubbed = scrubDetailTarget(target)
            let count = (locations?.count ?? 0) > 1 ? locations?.count : nil
            return (ohmKind, scrubbed.target, scrubbed.didScrub ? nil : count, scrubbed.didScrub)
        }

        let explicitKind: HarnessToolKind? =
            switch rawKind {
            case "read": .read
            case "edit", "delete", "move", "write": .edit
            case "execute", "command", "shell", "bash": .command
            case "search", "code_search", "grep", "glob": lowerName.contains("web") ? .webSearch : .codeSearch
            case "web_search", "websearch": .webSearch
            case "fetch", "web_fetch", "webfetch": .fetch
            case "think", "reasoning": .reasoning
            case "agent", "subagent": .agent
            case "mcp": .mcp
            default: nil
            }

        let mappedKind: HarnessToolKind = {
            if let explicitKind { return explicitKind }
            if let cachedKind, cachedKind != .other { return cachedKind }
            if lowerName.contains("mcp") { return .mcp }
            if lowerName.contains("read") || lowerName.contains("view") { return .read }
            if lowerName.contains("edit") || lowerName.contains("write") { return .edit }
            if lowerName.contains("bash") || lowerName.contains("exec") || lowerName.contains("command") {
                return .command
            }
            if lowerName.contains("web_search") || lowerName.contains("web search") { return .webSearch }
            if lowerName.contains("grep") || lowerName.contains("glob") || lowerName.contains("search") {
                return .codeSearch
            }
            if lowerName.contains("fetch") { return .fetch }
            return .other
        }()

        let cleanedTitle = (update["title"] as? String).flatMap { cleanACPTitle($0, rawKind: rawKind) }
        let rawTarget: String? = {
            if mappedKind == .command {
                let rawCmd = HarnessToolKind.extractTarget(from: rawInput, keys: ["command", "cmd"]).target
                return (rawCmd ?? cleanedTitle).flatMap(HarnessToolKind.firstProgramToken)
            }
            if let locationPath { return locationPath }
            return HarnessToolKind.extractTarget(
                from: rawInput, keys: ["file_path", "path", "query", "pattern", "url", "urls"]
            ).target ?? cleanedTitle
        }()
        let scrubbed = scrubDetailTarget(rawTarget)
        let titleWasScrubbed =
            rawTarget == nil
            && (update["title"] as? String).map(HarnessToolKind.isAgentRuntimePath) == true
        let didScrub = scrubbed.didScrub || titleWasScrubbed
        let count = (locations?.count ?? 0) > 1 ? locations?.count : nil
        return (mappedKind, scrubbed.target, didScrub ? nil : count, didScrub)
    }

    private static func extractChunkText(from update: [String: Any]) -> String? {
        if let content = update["content"] as? [String: Any], let text = content["text"] as? String {
            return text
        }
        if let blocks = update["content"] as? [[String: Any]] {
            let joined = blocks.compactMap { $0["text"] as? String }.joined()
            if !joined.isEmpty { return joined }
        }
        return update["text"] as? String
    }

    private static func matchesRPCID(_ rawID: Any?, expected: Int) -> Bool {
        if let i = rawID as? Int { return i == expected }
        if let s = rawID as? String, let i = Int(s) { return i == expected }
        return false
    }

    /// Sends one JSON-RPC request and reads until its response, handing notifications to `onNotification` and
    /// answering every agent-to-client request on the way so the agent never stalls waiting on Ohm.
    private static func call(
        _ method: String,
        params: [String: Any],
        id: Int,
        child: SubprocessLifecycle.PersistentChild,
        agentName: String,
        buffer: inout LineBuffer,
        clock: ActivityClock,
        permissionMode: HarnessPermissionMode,
        policyContext: AgentPolicyContext,
        hasOhmMCP: Bool,
        deniedPermission: inout Bool,
        onNotification: ([String: Any]) -> Void
    ) async throws(CallError) -> [String: Any] {
        guard
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "id": id, "method": method, "params": params], to: child.inWriteFD)
        else {
            throw CallError(message: "\(agentName) failed writing \(method) request")
        }
        while !Task.isCancelled {
            guard let line = buffer.next(from: child.outReadFD, clock: clock) else {
                if buffer.didExceedLimit {
                    throw CallError(
                        message: "\(agentName) output line exceeded \(LineBuffer.maxIncompleteLineBytes) bytes")
                }
                break
            }
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let requestMethod = obj["method"] as? String {
                if let requestID = obj["id"] {
                    let result = await replyWithDecision(
                        toAgentRequest: requestMethod, id: requestID, params: obj["params"],
                        permissionMode: permissionMode, policyContext: policyContext, hasOhmMCP: hasOhmMCP,
                        clock: clock)
                    if result.deniedPermission { deniedPermission = true }
                    _ = SubprocessLifecycle.writeJSONLine(result.payload, to: child.inWriteFD)
                } else {
                    onNotification(obj)
                }
            } else if matchesRPCID(obj["id"], expected: id) {
                if let err = obj["error"] as? [String: Any] {
                    throw CallError(
                        code: err["code"] as? Int,
                        message: (err["message"] as? String) ?? "ACP JSON-RPC error"
                    )
                }
                return (obj["result"] as? [String: Any]) ?? [:]
            }
        }
        throw CallError(message: "\(agentName) exited before \(method) response")
    }

    /// The permission kinds Guard allows: only ones that can't change the workspace or run anything.
    static let guardAllowedPermissionKinds: Set<String> = ["read", "search", "list", "fetch", "think", "inspect"]

    private static let mcpServerAliasKeys: Set<String> = [
        "server",
        "servername",
        "server_name",
        "mcpserver",
        "mcp_server",
        "mcpservername",
        "mcp_server_name",
    ]

    private static func mcpServerNames(in container: [String: Any]?) -> [String] {
        guard let container else { return [] }
        var found: [String] = []
        for (key, rawValue) in container {
            guard mcpServerAliasKeys.contains(key.lowercased()) else { continue }
            guard let value = (rawValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !value.isEmpty
            else {
                // Treat non-string or empty server aliases as ambiguous so provenance fails closed.
                found.append("")
                continue
            }
            found.append(value.lowercased())
        }
        return found
    }

    private static func mcpServerName(in container: [String: Any]?) -> String? {
        let names = mcpServerNames(in: container)
        guard let first = names.first, !first.isEmpty, names.allSatisfy({ $0 == first }) else {
            return nil
        }
        return first
    }

    /// True when the ACP permission request carries verified Ohm MCP server provenance metadata.
    /// Display titles, unverified tool-name prefixes, and arbitrary `rawInput`/`args` keys on non-MCP
    /// tool calls never bypass Guard Mode approval.
    static func isOhmMCPToolCall(_ toolCall: [String: Any]?, hasOhmMCP: Bool = true) -> Bool {
        guard hasOhmMCP, let toolCall else { return false }
        let topLevelServers = mcpServerNames(in: toolCall)
        let metaServers = mcpServerNames(in: toolCall["_meta"] as? [String: Any])
        let inputServers =
            mcpServerNames(in: toolCall["rawInput"] as? [String: Any])
            + mcpServerNames(in: toolCall["args"] as? [String: Any])
        let names = [toolCall["name"] as? String, toolCall["toolName"] as? String]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let isMCPWrapper = !names.isEmpty && names.allSatisfy { $0 == "call_mcp_tool" }
        let kind =
            (toolCall["kind"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        let isExplicitMCPKind = kind == "mcp"
        let provenanceServers =
            topLevelServers + metaServers + ((isMCPWrapper || isExplicitMCPKind) ? inputServers : [])
        let allServers = topLevelServers + metaServers + inputServers
        return !provenanceServers.isEmpty && allServers.allSatisfy { $0 == "ohm" }
    }

    static func reply(
        toAgentRequest method: String,
        id: Any,
        params: Any?,
        permissionMode: HarnessPermissionMode,
        hasOhmMCP: Bool = true
    ) -> [String: Any] {
        guard let parsed = parsePermissionRequest(method: method, params: params) else {
            return methodNotFoundReply(method: method, id: id)
        }
        let allow = allowsWithoutPrompt(
            permissionMode: permissionMode, kind: parsed.kind, toolCall: parsed.toolCall, hasOhmMCP: hasOhmMCP)
        return permissionOutcomeReply(id: id, options: parsed.options, allow: allow).payload
    }

    private static func replyWithDecision(
        toAgentRequest method: String,
        id: Any,
        params: Any?,
        permissionMode: HarnessPermissionMode,
        policyContext: AgentPolicyContext,
        hasOhmMCP: Bool,
        clock: ActivityClock
    ) async -> (payload: [String: Any], deniedPermission: Bool) {
        guard let parsed = parsePermissionRequest(method: method, params: params) else {
            return (methodNotFoundReply(method: method, id: id), false)
        }
        let allow: Bool
        let wasPrompted: Bool
        if allowsWithoutPrompt(
            permissionMode: permissionMode, kind: parsed.kind, toolCall: parsed.toolCall, hasOhmMCP: hasOhmMCP)
        {
            allow = true
            wasPrompted = false
        } else if !policyContext.isPrivateSpace,
            policyContext.trustDialMode != .look,
            let handler = policyContext.approvalHandler
        {
            wasPrompted = true
            if let approval = makeApprovalRequest(toolCall: parsed.toolCall, kind: parsed.kind) {
                let approved = await clock.withWatchdogPaused { await handler(approval) }
                allow = approved && !Task.isCancelled
            } else {
                allow = false
            }
        } else {
            allow = false
            wasPrompted = false
        }
        return permissionOutcomeReply(id: id, options: parsed.options, allow: allow, wasPrompted: wasPrompted)
    }

    private static func allowsWithoutPrompt(
        permissionMode: HarnessPermissionMode,
        kind: String,
        toolCall: [String: Any]?,
        hasOhmMCP: Bool
    ) -> Bool {
        permissionMode == .fullAccess
            || guardAllowedPermissionKinds.contains(kind)
            || isOhmMCPToolCall(toolCall, hasOhmMCP: hasOhmMCP)
    }

    private static func parsePermissionRequest(
        method: String,
        params: Any?
    ) -> (options: [[String: Any]], toolCall: [String: Any]?, kind: String)? {
        guard method == "session/request_permission" else { return nil }
        let params = params as? [String: Any]
        let options = (params?["options"] as? [[String: Any]]) ?? []
        let toolCall = params?["toolCall"] as? [String: Any]
        let kind = (toolCall?["kind"] as? String)?.lowercased() ?? ""
        return (options, toolCall, kind)
    }

    private static func methodNotFoundReply(method: String, id: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]]
    }

    private static func permissionOutcomeReply(
        id: Any,
        options: [[String: Any]],
        allow: Bool,
        wasPrompted: Bool = false
    ) -> (payload: [String: Any], deniedPermission: Bool) {
        let preferred: [String]
        if wasPrompted {
            preferred = allow ? ["allow_once"] : ["reject_once"]
        } else {
            preferred = allow ? ["allow_once", "allow_always"] : ["reject_once", "reject_always"]
        }
        let optionID = preferred.lazy.compactMap { wanted in
            options.first { ($0["kind"] as? String) == wanted }?["optionId"] as? String
        }.first
        let outcome: [String: Any] =
            optionID.map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]
        return (["jsonrpc": "2.0", "id": id, "result": ["outcome": outcome]], !allow)
    }

    private static func sanitizedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = ApprovalTextSanitizer.sanitize(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private static func sanitizeJSONValue(_ value: Any) -> Any {
        if let string = value as? String {
            return ApprovalTextSanitizer.sanitize(string)
        }
        if let dict = value as? [String: Any] {
            var sanitized: [String: Any] = [:]
            sanitized.reserveCapacity(dict.count)
            for (k, v) in dict {
                sanitized[ApprovalTextSanitizer.sanitize(k)] = sanitizeJSONValue(v)
            }
            return sanitized
        }
        if let array = value as? [Any] {
            return array.map(sanitizeJSONValue)
        }
        return value
    }

    private static func extractRealOperation(from rawInput: Any?) -> (summary: String, detail: String)? {
        guard let rawInput else { return nil }
        if let string = rawInput as? String {
            guard let clean = sanitizedNonEmpty(string) else { return nil }
            return (clean, clean)
        }
        if let dict = rawInput as? [String: Any] {
            guard !dict.isEmpty else { return nil }
            let primaryKeys = ["command", "cmd", "script", "path", "filePath", "url", "code"]
            var primary: String?
            for key in primaryKeys {
                if let str = sanitizedNonEmpty(dict[key] as? String) {
                    primary = str
                    break
                }
                if let arr = dict[key] as? [String],
                    let joined = sanitizedNonEmpty(arr.joined(separator: " "))
                {
                    primary = joined
                    break
                }
            }
            let sanitizedDict = sanitizeJSONValue(dict)
            guard JSONSerialization.isValidJSONObject(sanitizedDict),
                let data = try? JSONSerialization.data(
                    withJSONObject: sanitizedDict, options: [.sortedKeys, .withoutEscapingSlashes]),
                let json = sanitizedNonEmpty(String(data: data, encoding: .utf8))
            else {
                return primary.map { ($0, $0) }
            }
            return (primary ?? json, json)
        }
        if let array = rawInput as? [Any] {
            guard !array.isEmpty else { return nil }
            let sanitizedArray = sanitizeJSONValue(array)
            guard JSONSerialization.isValidJSONObject(sanitizedArray),
                let data = try? JSONSerialization.data(
                    withJSONObject: sanitizedArray, options: [.sortedKeys, .withoutEscapingSlashes]),
                let json = sanitizedNonEmpty(String(data: data, encoding: .utf8))
            else {
                return nil
            }
            return (json, json)
        }
        return nil
    }

    private static func makeApprovalRequest(toolCall: [String: Any]?, kind: String) -> AgentApprovalRequest? {
        guard let toolCall else { return nil }
        let rawInput = toolCall["rawInput"] ?? toolCall["args"] ?? toolCall["arguments"]
        guard let operation = extractRealOperation(from: rawInput) else { return nil }

        let rawToolName =
            [toolCall["toolName"] as? String, toolCall["name"] as? String]
            .compactMap(sanitizedNonEmpty)
            .first
            ?? (sanitizedNonEmpty(kind) ?? "tool")
        let toolName = String(rawToolName.prefix(64))

        return AgentApprovalRequest(
            toolName: toolName,
            domain: "",
            actionSummary: ApprovalTextSanitizer.bounded(operation.summary, limit: 180),
            reversibility: .irreversible,
            detail: ApprovalTextSanitizer.bounded(operation.detail, limit: 16_000),
            kind: .command, isSwitchedOff: true
        )
    }
}
