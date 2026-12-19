import Darwin
import Foundation
import Synchronization

/// Transport C: Standard Agent Client Protocol (ACP) JSON-RPC 2.0 stdio subprocess adapter.
/// Supports `agy`, `antigravity-acp`, `opencode acp`, `gemini --experimental-acp`, `goose acp`,
/// or any custom ACP-compliant agent binary, attaching Ohm's `AF_UNIX` MCP server via `session/new`.
public actor ACPHarness: HarnessTransport {
    public nonisolated let kind: HarnessKind = .acp

    /// A live agent process: parent pipe ends plus its stderr tail.
    private struct Child: Sendable {
        let pid: pid_t
        let inWriteFD: Int32
        let outReadFD: Int32
        let stderr: StderrTail
    }

    private struct PrewarmKey: Equatable, Sendable {
        let workingDirectoryPath: String
        let mcpSocketPath: String?
        let permissionMode: HarnessPermissionMode
    }

    private struct WarmSession: Sendable {
        let child: Child
        var readBuffer: LineBuffer
        let sessionID: String
        var nextRPCID: Int
        let workingDirectoryPath: String
        let mcpSocketPath: String?
        let permissionMode: HarnessPermissionMode
        var systemPromptDelivered: Bool
        var initialModelID: String?
        var resolvedModelID: String?
        var effortConfigID: String?
        var appliedEffortValue: String?
    }

    struct CallError: Error {
        let message: String
    }

    private let executablePath: String
    private let arguments: [String]
    public nonisolated let displayName: String
    private let ohmExecutablePath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private var activePID: pid_t?
    private let liveHandshakePID = LivePIDBox()
    private var streamTask: Task<Void, Never>?
    private var prewarmTask: Task<WarmSession?, Never>?
    private var prewarmKey: PrewarmKey?
    private var prewarmGeneration = 0
    /// Bumped per turn so a cancelled turn finishing late can't clear the next turn's `streamTask`.
    private var turnGeneration = 0
    private var warmSession: WarmSession?
    private var idleReapTask: Task<Void, Never>?
    public private(set) var warmSessionReuseCount: Int = 0
    /// Agent processes spawned by this harness (turn 2+ on a warm session spawns none).
    public private(set) var spawnCount: Int = 0

    public init(
        executablePath: String,
        arguments: [String] = [],
        displayName: String = "ACP",
        ohmExecutablePath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        idleTimeoutSeconds: TimeInterval = 60.0
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.displayName = displayName
        self.ohmExecutablePath = ohmExecutablePath
        self.ohmMCPBaseArgs = ohmMCPBaseArgs
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
    }

    public var hasWarmSession: Bool {
        guard let warm = warmSession else { return false }
        return SubprocessLifecycle.isRunning(warm.child.pid)
    }

    public var hasDeliveredSystemPrompt: Bool {
        warmSession?.systemPromptDelivered == true
    }

    var warmPID: pid_t? {
        warmSession?.child.pid
    }

    /// Pre-spawns the ACP agent and runs `initialize` + `session/new` while the user types in Ask.
    /// Strictly no-op in Private Space.
    public func prewarm(request: HarnessRequest) async {
        guard !request.policyContext.isPrivateSpace, request.persistSession else { return }
        if streamTask != nil { return }
        let cwd = request.spawnDirectory.path
        let key = PrewarmKey(
            workingDirectoryPath: cwd,
            mcpSocketPath: request.mcpSocketPath,
            permissionMode: request.effectivePermissionMode
        )
        if let existing = warmSession,
            existing.workingDirectoryPath == cwd,
            existing.mcpSocketPath == request.mcpSocketPath,
            existing.permissionMode == request.effectivePermissionMode,
            SubprocessLifecycle.isRunning(existing.child.pid)
        {
            scheduleIdleReap()
            return
        }
        if prewarmTask != nil, prewarmKey == key {
            return
        }
        cancelPrewarmHandshake()
        teardownWarmSession()

        prewarmGeneration &+= 1
        let myPrewarmGen = prewarmGeneration
        prewarmKey = key
        let execPath = executablePath
        let args = arguments
        let agentName = displayName
        let ohmPath = ohmExecutablePath
        let baseMCPArgs = ohmMCPBaseArgs
        let timeout = min(idleTimeoutSeconds, 15.0)
        let perm = request.effectivePermissionMode
        let socketPath = request.mcpSocketPath
        let nonce = request.mcpNonce
        let handshakeBox = liveHandshakePID

        let task = Task.detached(priority: .userInitiated) { () -> WarmSession? in
            var environment = ProcessInfo.processInfo.environment
            let discoveryPath = HarnessDiscovery.captureLoginPATH(shell: HarnessDiscovery.resolveLoginShell())
            if !discoveryPath.isEmpty {
                environment["PATH"] = discoveryPath.joined(separator: ":")
            }
            if let nonce, !nonce.isEmpty {
                environment["OHM_MCP_NONCE"] = nonce
            }
            let child: Child
            switch SubprocessLifecycle.spawnChild(
                arguments: [execPath] + args,
                environment: environment,
                workingDirectory: request.spawnDirectory,
                pipeStdin: true,
                separateStderr: true
            ) {
            case .success(let s):
                guard let inFD = s.stdin, let errFD = s.stderr else { preconditionFailure("piped stdin/stderr") }
                child = Child(pid: s.pid, inWriteFD: inFD, outReadFD: s.stdout, stderr: StderrTail(fd: errFD))
                SubprocessLifecycle.disableSigpipe(fd: inFD)
                handshakeBox.set(s.pid)
            case .failure:
                return nil
            }
            defer {
                handshakeBox.clear(ifMatching: child.pid)
            }

            if Task.isCancelled {
                Self.closeAndReap(child)
                return nil
            }

            let clock = ActivityClock()
            let watchdog = clock.startWatchdog(timeoutSeconds: timeout) {
                SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
            }
            defer { watchdog.cancel() }

            var readBuffer = LineBuffer()
            do throws(CallError) {
                _ = try Self.call(
                    "initialize",
                    params: [
                        "protocolVersion": 1,
                        "clientInfo": ["name": "ohm", "version": "1.0.0"],
                        "clientCapabilities": [
                            "fs": ["readTextFile": false, "writeTextFile": false], "terminal": false,
                        ],
                    ], id: 1, child: child, agentName: agentName, buffer: &readBuffer, clock: clock,
                    permissionMode: perm, onNotification: { _ in })
                let session = try Self.call(
                    "session/new",
                    params: [
                        "cwd": cwd,
                        "permissionMode": perm.rawValue,
                        "mcpServers": Self.buildMCPServersPayload(
                            ohmExecutablePath: ohmPath,
                            ohmMCPBaseArgs: baseMCPArgs,
                            socketPath: socketPath,
                            nonce: nonce
                        ),
                    ], id: 2, child: child, agentName: agentName, buffer: &readBuffer, clock: clock,
                    permissionMode: perm, onNotification: { _ in })
                let sessionID = (session["sessionId"] as? String) ?? (session["session_id"] as? String) ?? ""
                let currentModelID = Self.currentModel(in: session)
                let effortConfigID = Self.extractEffortConfigID(from: session)
                guard !sessionID.isEmpty, !Task.isCancelled else {
                    Self.closeAndReap(child)
                    return nil
                }
                return WarmSession(
                    child: child,
                    readBuffer: readBuffer,
                    sessionID: sessionID,
                    nextRPCID: 3,
                    workingDirectoryPath: cwd,
                    mcpSocketPath: socketPath,
                    permissionMode: perm,
                    systemPromptDelivered: false,
                    initialModelID: currentModelID, resolvedModelID: currentModelID,
                    effortConfigID: effortConfigID,
                    appliedEffortValue: nil
                )
            } catch {
                Self.closeAndReap(child)
                return nil
            }
        }
        prewarmTask = task
        let spawned = await task.value
        if prewarmGeneration == myPrewarmGen {
            prewarmTask = nil
            prewarmKey = nil
        }

        guard !Task.isCancelled, prewarmGeneration == myPrewarmGen, let spawned else {
            if let spawned { Self.closeAndReap(spawned.child) }
            return
        }
        if streamTask != nil {
            Self.closeAndReap(spawned.child)
            return
        }
        spawnCount += 1
        _ = parkWarmSession(spawned)
    }

    public func teardownIdleWarmSession() {
        idleReapTask?.cancel()
        idleReapTask = nil
        cancelPrewarmHandshake()
        teardownWarmSession()
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        idleReapTask?.cancel()
        idleReapTask = nil
        if streamTask != nil {
            await stop()
        }
        let cwd = request.spawnDirectory.path
        let requestedKey = PrewarmKey(
            workingDirectoryPath: cwd,
            mcpSocketPath: request.mcpSocketPath,
            permissionMode: request.effectivePermissionMode
        )
        // Await a matching in-flight prewarm instead of killing it and redoing initialize + session/new from zero.
        if request.persistSession, let inflight = prewarmTask, prewarmKey == requestedKey {
            let genBefore = prewarmGeneration
            let awaited = await inflight.value
            if prewarmGeneration == genBefore {
                prewarmTask = nil
                prewarmKey = nil
            }
            if let awaited, warmSession == nil, SubprocessLifecycle.isRunning(awaited.child.pid) {
                spawnCount += 1
                _ = parkWarmSession(awaited)
            } else if let awaited {
                Self.closeAndReap(awaited.child)
            }
        } else {
            cancelPrewarmHandshake()
        }
        turnGeneration += 1
        let generation = turnGeneration

        let agentName = displayName
        let idleTimeout = idleTimeoutSeconds

        var warm: WarmSession?
        if request.persistSession,
            let candidate = warmSession,
            candidate.workingDirectoryPath == cwd,
            candidate.mcpSocketPath == request.mcpSocketPath,
            candidate.permissionMode == request.effectivePermissionMode,
            SubprocessLifecycle.isRunning(candidate.child.pid)
        {
            warmSession = nil
            warm = candidate
            warmSessionReuseCount += 1
        } else if warmSession != nil {
            teardownWarmSession()
        }

        let child: Child
        if let warm {
            child = warm.child
        } else {
            var environment = ProcessInfo.processInfo.environment
            let discoveryPath = HarnessDiscovery.captureLoginPATH(shell: HarnessDiscovery.resolveLoginShell())
            if !discoveryPath.isEmpty {
                environment["PATH"] = discoveryPath.joined(separator: ":")
            }
            if let nonce = request.mcpNonce, !nonce.isEmpty {
                environment["OHM_MCP_NONCE"] = nonce
            }
            switch SubprocessLifecycle.spawnChild(
                arguments: [executablePath] + arguments,
                environment: environment,
                workingDirectory: request.spawnDirectory,
                pipeStdin: true,
                separateStderr: true
            ) {
            case .success(let spawned):
                guard let inFD = spawned.stdin, let errFD = spawned.stderr else {
                    preconditionFailure("piped stdin/stderr")
                }
                child = Child(
                    pid: spawned.pid, inWriteFD: inFD, outReadFD: spawned.stdout, stderr: StderrTail(fd: errFD))
                SubprocessLifecycle.disableSigpipe(fd: inFD)
                spawnCount += 1
            case .failure(let error):
                return AsyncStream { continuation in
                    continuation.yield(.failed(message: "posix_spawn failed for \(agentName) (\(error.status))"))
                    continuation.finish()
                }
            }
        }
        // The actor knows the PID before any blocking read, so stop() can always kill a child that hangs, even
        // mid-handshake.
        activePID = child.pid
        let ohmPath = ohmExecutablePath
        let resumed = warm
        let baseMCPArgs = ohmMCPBaseArgs

        return AsyncStream { continuation in
            // Holds the harness strongly until the turn ends, so a caller that drops it still gets a finished stream.
            let task = Task.detached {
                let clock = ActivityClock()
                let watchdog = clock.startWatchdog(timeoutSeconds: idleTimeout) {
                    SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                }
                var keepWarm = false
                defer {
                    watchdog.cancel()
                    if !keepWarm {
                        Self.closeAndReap(child)
                        Task { await self.clearActivePID(matching: child.pid) }
                    }
                }

                var readBuffer = resumed?.readBuffer ?? LineBuffer()
                var finalText = ""
                var toolNames: [String: String] = [:]
                var toolKinds: [String: HarnessToolKind] = [:]
                var deniedPermissionInTurn = false
                func call(
                    _ method: String,
                    _ params: [String: Any],
                    id: Int,
                    onNotification: ([String: Any]) -> Void = { _ in }
                ) throws(CallError) -> [String: Any] {
                    try Self.call(
                        method, params: params, id: id, child: child, agentName: agentName, buffer: &readBuffer,
                        clock: clock, permissionMode: request.effectivePermissionMode,
                        deniedPermission: &deniedPermissionInTurn, onNotification: onNotification
                    )
                }

                do throws(CallError) {
                    var sessionID = resumed?.sessionID ?? ""
                    var promptID = resumed?.nextRPCID ?? 3
                    var initialModelID = resumed?.initialModelID
                    var resolvedModelID = resumed?.resolvedModelID
                    var effortConfigID = resumed?.effortConfigID
                    var appliedEffortValue = resumed?.appliedEffortValue
                    if resumed == nil {
                        // 1. initialize. Ohm offers no fs/terminal client methods, so the agent uses its own tools.
                        _ = try call(
                            "initialize",
                            [
                                "protocolVersion": 1,
                                "clientInfo": ["name": "ohm", "version": "1.0.0"],
                                "clientCapabilities": [
                                    "fs": ["readTextFile": false, "writeTextFile": false], "terminal": false,
                                ],
                            ], id: 1)
                        // 2. session/new with Ohm MCP server attachment.
                        let session = try call(
                            "session/new",
                            [
                                "cwd": cwd,
                                "permissionMode": request.effectivePermissionMode.rawValue,
                                "mcpServers": Self.buildMCPServersPayload(
                                    ohmExecutablePath: ohmPath,
                                    ohmMCPBaseArgs: baseMCPArgs,
                                    socketPath: request.mcpSocketPath,
                                    nonce: request.mcpNonce
                                ),
                            ], id: 2)
                        sessionID = (session["sessionId"] as? String) ?? (session["session_id"] as? String) ?? ""
                        initialModelID = Self.currentModel(in: session)
                        resolvedModelID = initialModelID
                        effortConfigID = Self.extractEffortConfigID(from: session)
                        guard !sessionID.isEmpty else {
                            throw CallError(message: "\(agentName) session/new response missing sessionId")
                        }
                        promptID = 3
                    }
                    // Apply requested model or thinking/effort config only when changed (zero extra RPCs on rapid follow-up turns).
                    let target = request.model == "default" ? initialModelID : request.model
                    if let requestedModel = target?.trimmingCharacters(in: .whitespacesAndNewlines),
                        !requestedModel.isEmpty, requestedModel != resolvedModelID
                    {
                        _ = try call(
                            "session/set_model", ["sessionId": sessionID, "modelId": requestedModel], id: promptID)
                        resolvedModelID = requestedModel
                        appliedEffortValue = nil
                        promptID += 1
                    }
                    if let configID = effortConfigID {
                        let desiredEffort =
                            agentName == "Pi"
                            ? request.reasoningEffort.rawValue : Self.acpEffortValue(for: request.reasoningEffort)
                        if desiredEffort != appliedEffortValue {
                            let params = ["sessionId": sessionID, "configId": configID, "value": desiredEffort]
                            if agentName == "Pi" {
                                _ = try call("session/set_config_option", params, id: promptID)
                                appliedEffortValue = desiredEffort
                            } else if (try? call("session/set_config_option", params, id: promptID)) != nil {
                                appliedEffortValue = desiredEffort
                            }
                            promptID += 1
                        }
                    }
                    if let resolvedModelID, !resolvedModelID.isEmpty {
                        continuation.yield(.modelResolved(resolvedModelID))
                    }

                    // 3. session/prompt, streaming session/update notifications until its response. Prewarmed sessions
                    // only ran initialize + session/new, so their first turn still delivers the full system prompt.
                    let needsSystemPrompt = (resumed?.systemPromptDelivered != true)
                    let promptText =
                        needsSystemPrompt ? Self.combinedPrompt(for: request) : request.userMessageForPersistentTurn
                    let result = try call(
                        "session/prompt",
                        [
                            "sessionId": sessionID,
                            "prompt": [["type": "text", "text": promptText]],
                        ], id: promptID
                    ) { obj in
                        for event in Self.parseSessionUpdates(
                            obj, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds)
                        {
                            continuation.yield(event)
                        }
                    }
                    if finalText.isEmpty, let resultText = result["text"] as? String, !resultText.isEmpty {
                        finalText = resultText
                        continuation.yield(.textDelta(resultText))
                    }
                    let stopReason = (result["stopReason"] as? String)?.lowercased()
                    if finalText.isEmpty,
                        stopReason == "cancelled" || stopReason == "refused" || deniedPermissionInTurn
                    {
                        continuation.yield(
                            .failed(
                                message:
                                    "\(agentName) tried to run a blocked local command in Guard Mode. Ask it to use Ohm's browser tools, or bind a project folder with Full Access."
                            )
                        )
                    } else {
                        continuation.yield(.completed(finalText: finalText))
                    }

                    if request.persistSession {
                        keepWarm = await self.parkWarmSession(
                            WarmSession(
                                child: child,
                                readBuffer: readBuffer,
                                sessionID: sessionID,
                                nextRPCID: promptID + 1,
                                workingDirectoryPath: cwd,
                                mcpSocketPath: request.mcpSocketPath,
                                permissionMode: request.effectivePermissionMode,
                                systemPromptDelivered: true,
                                initialModelID: initialModelID, resolvedModelID: resolvedModelID,
                                effortConfigID: effortConfigID,
                                appliedEffortValue: appliedEffortValue
                            ))
                    }
                } catch {
                    if !Task.isCancelled {
                        // Reap first so the stderr pipe hits EOF and the tail is complete.
                        SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                        SubprocessLifecycle.reap(pid: child.pid, blocking: true)
                        continuation.yield(.failed(message: child.stderr.annotate(error.message)))
                    }
                }
                await self.clearStreamTask(generation: generation)
                continuation.finish()
            }
            self.streamTask = task
        }
    }

    public func stop() async {
        idleReapTask?.cancel()
        idleReapTask = nil
        cancelPrewarmHandshake()
        let priorStream = streamTask
        streamTask?.cancel()
        streamTask = nil
        teardownWarmSession()
        if let pid = activePID {
            activePID = nil
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid, blocking: true)
        }
        await priorStream?.value
    }

    private func cancelPrewarmHandshake() {
        prewarmGeneration &+= 1
        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmKey = nil
        liveHandshakePID.takeAndTerminate()
    }

    static func currentModel(in session: [String: Any]) -> String? {
        let options = session["configOptions"] as? [[String: Any]]
        let model = options?.first { $0["category"] as? String == "model" || $0["id"] as? String == "model" }
        let id =
            model?["currentValue"] as? String ?? (session["models"] as? [String: Any])?["currentModelId"] as? String
        return id?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractEffortConfigID(from session: [String: Any]) -> String? {
        guard let options = session["configOptions"] as? [[String: Any]] else { return nil }
        let known: Set<String> = ["thought_level", "reasoning_effort", "thinking_level", "effort", "thinking"]
        for opt in options {
            let id = (opt["id"] as? String)?.lowercased() ?? ""
            let category = (opt["category"] as? String)?.lowercased() ?? ""
            if known.contains(id) || known.contains(category) {
                return opt["id"] as? String
            }
        }
        return nil
    }

    private static func acpEffortValue(for effort: HarnessReasoningEffort) -> String {
        switch effort {
        case .off, .minimal: return "low"
        case .low: return "low"
        case .medium: return "medium"
        case .high, .xhigh, .max: return "high"
        }
    }

    /// Parks a finished turn's agent for reuse. Runs on the turn's own task, so a turn that stop() or a newer
    /// start() cancelled is refused (returns `false`) and its process is torn down by the caller.
    private func parkWarmSession(_ session: WarmSession) -> Bool {
        guard !Task.isCancelled else { return false }
        teardownWarmSession()
        warmSession = session
        activePID = session.child.pid
        scheduleIdleReap()
        return true
    }

    private func scheduleIdleReap() {
        let timeoutNs = UInt64(idleTimeoutSeconds * 1_000_000_000)
        idleReapTask?.cancel()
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
            Self.closeAndReap(warm.child)
        }
    }

    private func clearStreamTask(generation: Int) {
        if generation == turnGeneration { streamTask = nil }
    }

    private func clearActivePID(matching pid: pid_t) {
        if activePID == pid {
            activePID = nil
        }
    }

    private static func closeAndReap(_ child: Child) {
        close(child.inWriteFD)
        close(child.outReadFD)
        SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
        SubprocessLifecycle.reap(pid: child.pid, blocking: true)
    }

    // MARK: - ACP Payload & Stream Helpers

    static func combinedPrompt(for request: HarnessRequest) -> String {
        if request.isGuardBrowserTurn {
            return "\(request.leanBrowserInstructions)\n\n\(request.prompt)"
        }
        if request.effectivePermissionMode == .fullAccess, !(request.mcpSocketPath ?? "").isEmpty {
            return "\(request.fullAccessBrowserInstructions)\n\n\(request.prompt)"
        }
        if let sys = request.combinedSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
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
        return [
            [
                "name": "ohm",
                "command": ohmExecutablePath,
                "args": mcpArgs,
                "env": envList,
            ]
        ]
    }

    public static func parseSessionUpdate(
        _ obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String]
    ) -> HarnessEvent? {
        parseSessionUpdates(obj, finalText: &finalText, toolNames: &toolNames).first
    }

    public static func parseSessionUpdates(
        _ obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String]
    ) -> [HarnessEvent] {
        var toolKinds: [String: HarnessToolKind] = [:]
        return parseSessionUpdates(obj, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds)
    }

    public static func parseSessionUpdates(
        _ obj: [String: Any],
        finalText: inout String,
        toolNames: inout [String: String],
        toolKinds: inout [String: HarnessToolKind]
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
            // Pi sends a display-only usage footer as a separate message chunk.
            if let meta = update["_meta"] as? [String: Any], let pi = meta["pi"] as? [String: Any],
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

        case "tool_call":
            let callID =
                (update["toolCallId"] as? String)
                ?? (update["callId"] as? String)
                ?? (update["id"] as? String)
                ?? UUID().uuidString
            let unwrappedMCP = unwrapMCPToolCall(from: update)
            let name =
                unwrappedMCP?.toolName
                ?? (update["title"] as? String)
                ?? (update["name"] as? String)
                ?? (update["tool"] as? String)
                ?? (update["kind"] as? String)
                ?? "tool"
            toolNames[callID] = name
            let hasDetailFields =
                unwrappedMCP != nil
                || update["kind"] != nil
                || (update["locations"] as? [[String: Any]])?.isEmpty == false
                || update["rawInput"] != nil
                || update["args"] != nil
                || update["arguments"] != nil
            var out: [HarnessEvent] = [.toolCallStarted(name: name, callID: callID)]
            if hasDetailFields {
                let detail = toolDetail(from: update, name: name, cachedKind: toolKinds[callID])
                if detail.kind != .other {
                    toolKinds[callID] = detail.kind
                }
                out.append(
                    .toolCallDetail(callID: callID, kind: detail.kind, target: detail.target, count: detail.count))
            }
            return out

        case "tool_call_update":
            let status = ((update["status"] as? String) ?? "").lowercased()
            let callID =
                (update["toolCallId"] as? String)
                ?? (update["callId"] as? String)
                ?? (update["id"] as? String)
                ?? ""
            let unwrappedMCP = unwrapMCPToolCall(from: update)
            let name =
                unwrappedMCP?.toolName
                ?? (update["title"] as? String)
                ?? (update["name"] as? String)
                ?? toolNames[callID]
                ?? "tool"
            let hasDetailFields =
                unwrappedMCP != nil
                || update["kind"] != nil
                || (update["locations"] as? [[String: Any]])?.isEmpty == false
                || update["rawInput"] != nil
                || update["args"] != nil
                || update["arguments"] != nil
            if status == "completed" || status == "failed" {
                let cachedKind = toolKinds.removeValue(forKey: callID)
                toolNames.removeValue(forKey: callID)
                var out: [HarnessEvent] = [.toolCallFinished(name: name, callID: callID, isError: status == "failed")]
                if hasDetailFields {
                    let detail = toolDetail(from: update, name: name, cachedKind: cachedKind)
                    out.append(
                        .toolCallDetail(callID: callID, kind: detail.kind, target: detail.target, count: detail.count))
                }
                return out
            }
            if hasDetailFields && !callID.isEmpty {
                let detail = toolDetail(from: update, name: name, cachedKind: toolKinds[callID])
                if detail.kind != .other {
                    toolKinds[callID] = detail.kind
                }
                return [.toolCallDetail(callID: callID, kind: detail.kind, target: detail.target, count: detail.count)]
            }
            return []

        default:
            return []
        }
    }

    private static func cleanACPTitle(_ rawTitle: String, rawKind: String) -> String? {
        func stripBackticks(_ s: String) -> String {
            var result = s.trimmingCharacters(in: .whitespacesAndNewlines)
            while result.count >= 2, result.hasPrefix("`"), result.hasSuffix("`") {
                result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if result.hasPrefix("`") {
                result = String(result.drop(while: { $0 == "`" })).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if result.hasSuffix("`") {
                result = String(result.reversed().drop(while: { $0 == "`" }).reversed()).trimmingCharacters(
                    in: .whitespacesAndNewlines)
            }
            return result
        }

        var title = stripBackticks(rawTitle)
        guard !title.isEmpty, title.lowercased() != rawKind else { return nil }

        let leadingVerbs = [
            "fetching ", "fetched ", "fetch ",
            "reading ", "read ",
            "editing ", "edited ", "edit ",
            "writing ", "wrote ", "write ",
            "running ", "ran ", "run ",
            "searching ", "searched ", "search ",
            "calling ", "called ", "call ",
        ]
        let lowerTitle = title.lowercased()
        for prefix in leadingVerbs where lowerTitle.hasPrefix(prefix) {
            let remainder = stripBackticks(String(title.dropFirst(prefix.count)))
            if !remainder.isEmpty {
                title = remainder
            }
            break
        }
        return title.isEmpty ? nil : title
    }

    private static func unwrapMCPToolCall(
        from update: [String: Any]
    ) -> (server: String?, toolName: String, arguments: [String: Any]?)? {
        let container = (update["rawInput"] as? [String: Any]) ?? (update["args"] as? [String: Any])
        guard let container else { return nil }
        let rawTool = (container["ToolName"] as? String) ?? (container["toolName"] as? String)
        guard let toolName = rawTool?.trimmingCharacters(in: .whitespacesAndNewlines), !toolName.isEmpty else {
            return nil
        }
        let server = mcpServerName(in: container)
        let isWrapper = server != nil || ((update["name"] as? String)?.lowercased() == "call_mcp_tool")
        guard isWrapper else { return nil }
        let arguments = (container["Arguments"] as? [String: Any]) ?? (container["arguments"] as? [String: Any])
        return (server, toolName, arguments)
    }

    private static func toolDetail(
        from update: [String: Any],
        name: String,
        cachedKind: HarnessToolKind? = nil
    ) -> (kind: HarnessToolKind, target: String?, count: Int?) {
        if let mcp = unwrapMCPToolCall(from: update) {
            let lowerTool = mcp.toolName.lowercased()
            let mappedKind: HarnessToolKind = {
                if lowerTool.contains("search") { return .webSearch }
                if lowerTool.contains("fetch") { return .fetch }
                if lowerTool.hasPrefix("browser_") { return .browser }
                return .mcp
            }()
            let args = mcp.arguments
            func argString(_ key: String) -> String? {
                guard let v = (args?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty
                else { return nil }
                return v
            }
            let urls = (args?["urls"] as? [String])?.map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            let rawTarget =
                argString("query")
                ?? argString("url")
                ?? urls?.first
                ?? argString("file_path")
                ?? argString("path")
                ?? argString("pattern")
                ?? argString("command")
                ?? argString("cmd")
            let target = rawTarget.map(HarnessToolKind.scrubURLTarget)
            let count = (urls?.count ?? 0) > 1 ? urls?.count : nil
            return (mappedKind, target, count)
        }

        let rawKind = ((update["kind"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = name.lowercased()
        let locations = update["locations"] as? [[String: Any]]
        let locationPath = locations?.compactMap {
            ($0["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty }
        let rawInput = (update["rawInput"] as? [String: Any]) ?? (update["arguments"] as? [String: Any])

        func inputString(_ key: String) -> String? {
            guard let v = (rawInput?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty
            else { return nil }
            return v
        }

        let explicitKind: HarnessToolKind? = {
            switch rawKind {
            case "read": return .read
            case "edit", "delete", "move", "write": return .edit
            case "execute", "command", "shell", "bash": return .command
            case "search", "code_search", "grep", "glob": return lowerName.contains("web") ? .webSearch : .codeSearch
            case "web_search", "websearch": return .webSearch
            case "fetch", "web_fetch", "webfetch": return .fetch
            case "think", "reasoning": return .reasoning
            case "agent", "subagent": return .agent
            case "mcp": return .mcp
            default: return nil
            }
        }()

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

        let rawCmd = inputString("command") ?? inputString("cmd")
        let cleanedTitle = (update["title"] as? String).flatMap { cleanACPTitle($0, rawKind: rawKind) }
        let rawTarget: String? = {
            if mappedKind == .command {
                if let rawCmd {
                    return HarnessToolKind.firstProgramToken(from: rawCmd)
                }
                if let cleanedTitle {
                    return HarnessToolKind.firstProgramToken(from: cleanedTitle)
                }
                return nil
            }
            if let locationPath { return locationPath }
            if let fromInput = inputString("file_path") ?? inputString("path") ?? inputString("query") ?? inputString(
                "pattern") ?? inputString("url")
            {
                return fromInput
            }
            return cleanedTitle
        }()
        let target = rawTarget.map(HarnessToolKind.scrubURLTarget)
        let count = (locations?.count ?? 0) > 1 ? locations?.count : nil
        return (mappedKind, target, count)
    }

    private static func extractChunkText(from update: [String: Any]) -> String? {
        if let content = update["content"] as? [String: Any],
            let text = content["text"] as? String
        {
            return text
        }
        if let blocks = update["content"] as? [[String: Any]] {
            let joined = blocks.compactMap { $0["text"] as? String }.joined()
            if !joined.isEmpty { return joined }
        }
        if let text = update["text"] as? String {
            return text
        }
        return nil
    }

    private static func extractErrorMessage(_ obj: [String: Any]) -> String? {
        guard let err = obj["error"] as? [String: Any] else { return nil }
        return (err["message"] as? String) ?? "ACP JSON-RPC error"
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
        child: Child,
        agentName: String,
        buffer: inout LineBuffer,
        clock: ActivityClock,
        permissionMode: HarnessPermissionMode,
        deniedPermission: inout Bool,
        onNotification: ([String: Any]) -> Void
    ) throws(CallError) -> [String: Any] {
        guard writeJSONLine(["jsonrpc": "2.0", "id": id, "method": method, "params": params], to: child.inWriteFD)
        else {
            throw CallError(message: "\(agentName) failed writing \(method) request")
        }
        while !Task.isCancelled {
            guard let line = buffer.next(from: child.outReadFD, clock: clock) else { break }
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let requestMethod = obj["method"] as? String {
                if let requestID = obj["id"] {
                    let result = replyWithDecision(
                        toAgentRequest: requestMethod, id: requestID, params: obj["params"],
                        permissionMode: permissionMode)
                    if result.deniedPermission {
                        deniedPermission = true
                    }
                    _ = writeJSONLine(result.payload, to: child.inWriteFD)
                } else {
                    onNotification(obj)
                }
            } else if matchesRPCID(obj["id"], expected: id) {
                if let message = extractErrorMessage(obj) { throw CallError(message: message) }
                return (obj["result"] as? [String: Any]) ?? [:]
            }
        }
        throw CallError(message: "\(agentName) exited before \(method) response")
    }

    private static func call(
        _ method: String,
        params: [String: Any],
        id: Int,
        child: Child,
        agentName: String,
        buffer: inout LineBuffer,
        clock: ActivityClock,
        permissionMode: HarnessPermissionMode,
        onNotification: ([String: Any]) -> Void
    ) throws(CallError) -> [String: Any] {
        var ignored = false
        return try call(
            method, params: params, id: id, child: child, agentName: agentName, buffer: &buffer,
            clock: clock, permissionMode: permissionMode, deniedPermission: &ignored, onNotification: onNotification)
    }

    /// The permission kinds Guard allows: only ones that can't change the workspace or run anything.
    static let guardAllowedPermissionKinds: Set<String> = ["read", "search", "list", "fetch", "think", "inspect"]

    private static func mcpServerName(in container: [String: Any]?) -> String? {
        guard let container else { return nil }
        for key in ["ServerName", "serverName", "server"] {
            if let value = (container[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !value.isEmpty
            {
                return value.lowercased()
            }
        }
        return nil
    }

    /// True when the ACP permission request is for one of Ohm's own MCP tools (which Ohm's
    /// `OhmUnixMCPServer` + `AgentPolicyContext` + Trust Dial already gate directly).
    private static func isOhmMCPToolCall(_ toolCall: [String: Any]?) -> Bool {
        guard let toolCall else { return false }
        // Antigravity (`agy acp`) wraps MCP calls as `name: "call_mcp_tool"`, `kind: "execute"`,
        // with `rawInput`/`args` carrying `ServerName: "ohm"` and `ToolName: "browser_..."`.
        // When an explicit server name is present, check it authoritatively so third-party MCP
        // servers can never bypass Guard Mode by mimicking an Ohm tool name.
        for containerKey in ["rawInput", "args", "_meta"] {
            if let server = mcpServerName(in: toolCall[containerKey] as? [String: Any]) {
                return server == "ohm"
            }
        }
        let candidates = [
            toolCall["title"] as? String,
            toolCall["toolName"] as? String,
            toolCall["name"] as? String,
        ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        for candidate in candidates {
            if candidate == "ohm"
                || candidate.hasPrefix("mcp__ohm__")
                || candidate.hasPrefix("ohm:")
                || candidate.hasPrefix("ohm/")
                || candidate.hasPrefix("browser_")
                || candidate.hasPrefix("memory_")
                || candidate.hasPrefix("skills_")
                || candidate.hasPrefix("workspace_")
            {
                return true
            }
        }
        return false
    }

    /// Ohm's answer to an agent-to-client request. Permission prompts follow the turn's permission mode: Full Access
    /// allows once; Guard allows only `guardAllowedPermissionKinds` and Ohm's own MCP tools (gated by Ohm's policy
    /// engine), rejecting everything else, including edit, delete, move, execute, and any kind it doesn't know.
    /// Ohm advertises no fs/terminal capabilities, so any other method is "method not found".
    static func reply(
        toAgentRequest method: String,
        id: Any,
        params: Any?,
        permissionMode: HarnessPermissionMode
    ) -> [String: Any] {
        replyWithDecision(toAgentRequest: method, id: id, params: params, permissionMode: permissionMode).payload
    }

    private static func replyWithDecision(
        toAgentRequest method: String,
        id: Any,
        params: Any?,
        permissionMode: HarnessPermissionMode
    ) -> (payload: [String: Any], deniedPermission: Bool) {
        guard method == "session/request_permission" else {
            return (
                ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]],
                false
            )
        }
        let params = params as? [String: Any]
        let options = (params?["options"] as? [[String: Any]]) ?? []
        let toolCall = params?["toolCall"] as? [String: Any]
        let kind = (toolCall?["kind"] as? String)?.lowercased() ?? ""
        let allow =
            permissionMode == .fullAccess
            || guardAllowedPermissionKinds.contains(kind)
            || isOhmMCPToolCall(toolCall)
        let preferred = allow ? ["allow_once", "allow_always"] : ["reject_once", "reject_always"]
        let optionID = preferred.lazy.compactMap { wanted in
            options.first { ($0["kind"] as? String) == wanted }?["optionId"] as? String
        }.first
        let outcome: [String: Any] =
            optionID.map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]
        return (["jsonrpc": "2.0", "id": id, "result": ["outcome": outcome]], !allow)
    }

    private static func writeJSONLine(_ obj: [String: Any], to fd: Int32) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else {
            return false
        }
        data.append(0x0A)
        return data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }
}
