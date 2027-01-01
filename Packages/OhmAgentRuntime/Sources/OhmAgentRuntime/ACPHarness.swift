import Darwin
import Foundation
import OhmCore
import Synchronization

/// Transport C: Standard Agent Client Protocol (ACP) JSON-RPC 2.0 stdio subprocess adapter.
/// Supports `agy`, `antigravity-acp`, `opencode acp`, `gemini --experimental-acp`, `goose acp`,
/// or any custom ACP-compliant agent binary, attaching Ohm's `AF_UNIX` MCP server via `session/new`.
public actor ACPHarness: WarmSessionHarness {
    // MARK: - Types

    struct WarmKey: WarmSessionKey {
        // MARK: - Variables

        let process: HarnessProcessIdentity
        let persistSession: Bool
        let hasOrchestrationTools: Bool
        let mcpServers: String

        // MARK: - Initializers

        init(request: HarnessRequest) {
            process = request.processIdentity
            hasOrchestrationTools = request.hasOrchestrationTools
            persistSession = request.persistSession
            mcpServers = OhmUserMCPServer.fingerprint(of: request.activeMCPServers)
        }
    }

    struct Connection: Sendable {
        let child: SubprocessLifecycle.PersistentChild
        var readBuffer = LineBuffer()
        var nextRPCID = 1
    }

    struct ConfigOption: Sendable, Equatable {
        let id: String?
        let category: String?
        var current: String?
        let values: [String]

        init(_ option: [String: Any]) {
            (id, category, current) = (
                option["id"] as? String, option["category"] as? String, option["currentValue"] as? String
            )
            values = (option["options"] as? [[String: Any]] ?? [])
                .flatMap { $0["options"] as? [[String: Any]] ?? [$0] }.compactMap { $0["value"] as? String }
        }

        static func all(in reply: [String: Any]) -> [ConfigOption] {
            (reply["configOptions"] as? [[String: Any]] ?? []).map(ConfigOption.init)
        }
    }

    struct WarmSession: WarmAgentSession {
        let key: WarmKey
        var connection: Connection
        let sessionID: String
        let supportsLoadSession: Bool
        var hasInstructions: Bool
        var didFallbackFromResume: Bool
        /// What the session had cost when last heard, or nil for one that went on from a cost nobody told.
        var costUSD: Double?
        let initialModelID: String?
        var resolvedModelID: String?
        var options: [ConfigOption]
        var appliedEffortValue: String?
        let promptSteerSupported: Bool
        let promptSteerMetaJSON: Data?

        var child: SubprocessLifecycle.PersistentChild { connection.child }
        var readBuffer: LineBuffer {
            get { connection.readBuffer }
            set { connection.readBuffer = newValue }
        }

        init(
            key: WarmKey, connection: Connection, sessionID: String, reply: [String: Any],
            supportsLoadSession: Bool, didLoad: Bool, didFallbackFromResume: Bool,
            promptSteerSupported: Bool = false, promptSteerMetaJSON: Data? = nil
        ) {
            (self.key, self.connection, self.sessionID) = (key, connection, sessionID)
            (self.supportsLoadSession, hasInstructions, self.didFallbackFromResume) = (
                supportsLoadSession, didLoad, didFallbackFromResume
            )
            costUSD = didLoad ? nil : 0
            initialModelID = ACPHarness.currentModel(in: reply)
            resolvedModelID = initialModelID
            options = ConfigOption.all(in: reply)
            appliedEffortValue = SubprocessLifecycle.sanitizedNonEmpty(ACPHarness.effortOption(in: options)?.current)
            self.promptSteerSupported = promptSteerSupported
            self.promptSteerMetaJSON = promptSteerMetaJSON
        }
    }

    private final class TurnContext {
        let request: HarnessRequest
        let clock = ActivityClock()
        var deniedPermission = false
        init(request: HarnessRequest) { self.request = request }
    }

    struct CallError: Error {
        var code: Int?
        let message: String
    }

    // MARK: - Static Variables

    /// The permission kinds Guard allows: only ones that can't change the workspace or run anything.
    static let guardAllowedPermissionKinds: Set<String> = ["read", "search", "list", "fetch", "think", "inspect"]
    /// File edit kinds that Auto allows without prompting when every target path is strictly inside the attached folder.
    static let autoEditPermissionKinds: Set<String> = ["edit", "write", "delete", "move"]
    private static let editPathKeys: Set<String> = [
        "path", "file_path", "filepath", "target", "target_file", "targetfile", "absolutepath",
        "destination", "destination_path", "destinationpath", "new_path", "newpath", "from", "to", "source",
        "source_path", "sourcepath", "uri",
    ]
    private static let blockedEditCommandKeys: Set<String> = ["command", "cmd", "script"]
    /// How often a turn goes on past a call that nobody was there to allow.
    private static let maxRefusedRounds = 3
    private static let authErrorNeedles = [
        "no browser is available", "authentication required", "not authenticated", "unauthenticated",
    ]
    private static let effortOptionNames: Set<String> = [
        "thought_level", "reasoning_effort", "thinking_level", "effort", "effortlevel", "thinking",
    ]
    private static let exactLabelACPKinds: Set<String> = ["read", "edit", "execute", "fetch"]
    private static let readOnlyACPKinds: Set<String> = ["read", "search", "list"]
    private static let readTitlePrefixes = [
        "read", "open", "view", "inspect", "list", "find", "search", "grep", "glob", "locate", "ls", "cat",
    ]
    private static let runtimeInputPathKeys = ["path", "file_path", "filePath", "uri", "target", "target_file"]
    private static let titlePrefixes = [
        "fetching ", "fetched ", "fetch ", "reading ", "read ", "opening ", "opened ", "open ",
        "inspecting ", "inspected ", "inspect ", "viewing ", "viewed ", "view ", "editing ", "edited ", "edit ",
        "writing ", "wrote ", "write ", "listing ", "listed ", "list ", "running ", "ran ", "run ",
        "searching ", "searched ", "search ", "calling ", "called ", "call ",
    ]
    /// The titles of Antigravity's timers, which fire after the turn that set them.
    private static let timerTitles: Set<String> = ["run schedule", "running schedule"]
    private static let promptActivityUpdates: Set<String> = [
        "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update",
    ]
    private static let titleNouns = ["files ", "file ", "directory ", "folder "]
    private static let mcpTargetKeys = [
        "query", "url", "urls", "file_path", "path", "Path", "AbsolutePath", "target_file", "pattern", "command", "cmd",
    ]
    private static let ohmTargetKeys = ["url", "urls", "file_path", "path", "query", "pattern", "command", "cmd"]
    private static let defaultTargetKeys = [
        "file_path", "path", "Path", "AbsolutePath", "target_file", "query", "pattern", "url", "urls",
    ]
    private static let rawKindMap: [String: HarnessToolKind] = [
        "read": .read, "edit": .edit, "delete": .edit, "move": .edit, "write": .edit,
        "execute": .command, "command": .command, "shell": .command, "bash": .command,
        "web_search": .webSearch, "websearch": .webSearch, "fetch": .fetch, "web_fetch": .fetch, "webfetch": .fetch,
        "think": .reasoning, "reasoning": .reasoning, "agent": .agent, "subagent": .agent, "mcp": .mcp,
    ]
    private static let toolNameKindHints: [(String, HarnessToolKind)] = [
        ("mcp", .mcp), ("read", .read), ("view", .read), ("edit", .edit), ("write", .edit),
        ("bash", .command), ("exec", .command), ("command", .command), ("web_search", .webSearch),
        ("web search", .webSearch), ("grep", .codeSearch), ("glob", .codeSearch), ("search", .codeSearch),
        ("fetch", .fetch),
    ]
    private static let mcpServerAliasKeys: Set<String> = [
        "server", "servername", "server_name", "mcpserver", "mcp_server", "mcpservername", "mcp_server_name",
    ]

    // MARK: - Variables

    public nonisolated let kind: HarnessKind = .acp
    public nonisolated let offers = HarnessOffers()
    nonisolated let backgroundTasks = HarnessBackgroundTasks(stopsTogether: true)
    public nonisolated let displayName: String
    private let executablePath: String
    private let arguments: [String]
    private let ohmExecutablePath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private let authMethodID: String?
    private let extraEnvironment: [String: String]
    private let strippedEnvironmentKeys: Set<String>
    private let guardSetup: ACPGuard?
    var warm: WarmSessionState<WarmSession>
    public private(set) var lastSessionID: String?

    public func canResumeSession(sessionID: UUID) async -> Bool { warm.savedSessionIDs[sessionID] != nil }

    // MARK: - Initializers

    init(
        executablePath: String, arguments: [String] = [], displayName: String = "ACP",
        ohmExecutablePath: String = "ohm", ohmMCPBaseArgs: [String] = ["mcp"], idleTimeoutSeconds: TimeInterval = 180.0,
        warmIdleTimeoutSeconds: TimeInterval = 600.0, spareWarmIdleTimeoutSeconds: TimeInterval = 90.0,
        authMethodID: String? = nil, extraEnvironment: [String: String] = [:],
        strippedEnvironmentKeys: Set<String> = [], guardSetup: ACPGuard?
    ) {
        (self.executablePath, self.arguments, self.displayName) = (executablePath, arguments, displayName)
        (self.ohmExecutablePath, self.ohmMCPBaseArgs) = (ohmExecutablePath, ohmMCPBaseArgs)
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
        (self.authMethodID, self.extraEnvironment, self.strippedEnvironmentKeys, self.guardSetup) = (
            authMethodID, extraEnvironment, strippedEnvironmentKeys, guardSetup
        )
        warm = WarmSessionState(idleTimeout: warmIdleTimeoutSeconds, spareIdleTimeout: spareWarmIdleTimeoutSeconds)
    }

    // MARK: - Actions - Lifecycle

    public func prewarm(request: HarnessRequest) async {
        // The person's MCP servers don't start before they have asked for something.
        guard request.persistSession, warm.streamTask == nil, canRun(request), request.activeMCPServers.isEmpty
        else { return }
        let (key, resumeID) = (WarmKey(request: request), resumeID(for: request))
        await prewarm(key: key) { harness in
            guard case .success(let child) = harness.spawnAgent(for: request) else { return nil }
            await harness.countSpawn()
            let turn = TurnContext(request: request)
            let watchdog = Self.startPrewarmWatchdog(
                pid: child.pid, clock: turn.clock, idleTimeout: harness.idleTimeoutSeconds)
            defer { watchdog.cancel() }
            do throws(CallError) {
                var session = try await harness.prepareSession(
                    on: Connection(child: child), key: key, resumeID: resumeID, in: turn)
                try await harness.applyModelAndEffort(to: &session, in: turn)
                await harness.record(session, for: request)
                return session
            } catch {
                SubprocessLifecycle.closeAndReap(child)
                return nil
            }
        }
    }

    private nonisolated var refusal: String {
        "Ohm can't stop \(displayName) from changing files or running commands, so it only runs in Full Access, in a folder you choose."
    }

    private nonisolated func canRun(_ request: HarnessRequest) -> Bool {
        guardSetup != nil || request.isFullAccess
    }

    /// The sandbox that holds the agent's commands in `request`. The older `antigravity-acp` has none.
    private nonisolated func sandbox(for request: HarnessRequest) -> ACPGuard.Sandbox? {
        request.confinesCommands && arguments.first == "acp" ? guardSetup?.sandbox : nil
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        guard canRun(request) else { return failedStream(refusal) }
        let key = WarmKey(request: request)
        return await startTurn(
            for: request, key: key,
            canResume: { request.explicitResumeID == nil || request.explicitResumeID == $0.sessionID },
            start: { generation, resumed, resumeID in
                let child: SubprocessLifecycle.PersistentChild
                if let resumed {
                    child = resumed.child
                } else {
                    switch spawnAgent(for: request) {
                    case .success(let spawned):
                        child = spawned
                        countSpawn()
                    case .failure(let error):
                        return failedStream("posix_spawn failed for \(displayName) (\(error.status))")
                    }
                }
                // The actor knows the PID before any blocking read, so stop() can always kill a child that hangs mid-handshake.
                let liveTurn = InterruptibleTurn(child: child)
                setTurn(liveTurn, pid: child.pid)
                return installStream { continuation in
                    await self.runTurn(
                        request, key: key, resumed: resumed, child: child, resumeID: resumeID, liveTurn: liveTurn,
                        generation: generation, continuation: continuation)
                }
            })
    }

    private nonisolated func runTurn(
        _ request: HarnessRequest, key: WarmKey, resumed: WarmSession?, child: SubprocessLifecycle.PersistentChild,
        resumeID: String?, liveTurn: InterruptibleTurn, generation: Int,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async {
        let turn = TurnContext(request: request)
        let sink = SteerableEventSink(continuation)
        // Antigravity keeps a turn open, and may say nothing, until the commands it left running end.
        let watchdog = turn.clock.watchTurn(
            request, pid: child.pid, timeoutSeconds: idleTimeoutSeconds,
            isRunningCommand: { [backgroundTasks] in backgroundTasks.hasCallOut })
        var parkedSession: WarmSession?
        var outcome: HarnessEvent?
        do throws(CallError) {
            var session =
                if let resumed { resumed } else {
                    try await prepareSession(on: Connection(child: child), key: key, resumeID: resumeID, in: turn)
                }
            liveTurn.allowInterrupt(Self.cancelNotice(for: session.sessionID))
            await record(session, for: request)
            try await applyModelAndEffort(to: &session, in: turn)
            if let resolvedModelID = session.resolvedModelID, !resolvedModelID.isEmpty {
                sink.yield(.modelResolved(resolvedModelID))
            }
            if !session.hasInstructions { await noteTold(request) }
            let told = await telling(request)
            var promptText =
                session.hasInstructions
                ? told.userMessageForPersistentTurn
                : Self.combinedPromptText(
                    for: session.didFallbackFromResume ? told.withPrompt(told.fallbackPrompt) : told)
            // A slash command can name another agent or run a shell of its own, so only Full Access has them.
            if !told.isFullAccess, promptText.drop(while: \.isWhitespace).hasPrefix("/") {
                promptText = "## User Request\n\(promptText)"
            }
            var parts =
                told.commandParts.map {
                    [$0.words, session.hasInstructions ? nil : told.staticResolvedSystemInstructions, $0.context]
                        .compactMap(\.self)
                } ?? [promptText]
            var (updates, work) = (SessionUpdates(sessionCostUSD: session.costUSD), AgentWorkReader())
            let steerConfig: (sessionID: String, metaJSON: Data?, guardSlashCommands: Bool, sink: SteerableEventSink)? =
                session.promptSteerSupported
                ? (session.sessionID, session.promptSteerMetaJSON, !told.isFullAccess, sink)
                : nil
            var result: [String: Any] = [:]
            for round in 1...Self.maxRefusedRounds {
                turn.deniedPermission = false
                result = try await call(
                    "session/prompt",
                    ["sessionId": session.sessionID, "prompt": parts.map { ["type": "text", "text": $0] }],
                    on: &session.connection, in: turn, liveTurn: liveTurn, promptSteer: steerConfig
                ) { notification in
                    if liveTurn.takeOutputReset() { updates.clearAnswer() }
                    if let update = (notification["params"] as? [String: Any])?["update"] as? [String: Any],
                        let kind = update["sessionUpdate"] as? String,
                        Self.promptActivityUpdates.contains(kind)
                    {
                        liveTurn.markPromptStarted()
                    }
                    for event in updates.events(from: notification) + work.acp(notification) { sink.yield(event) }
                }
                if liveTurn.takeOutputReset() { updates.clearAnswer() }
                if let usage = updates.promptEnded(with: result["usage"] as? [String: Any]) { sink.yield(usage) }
                session.costUSD = updates.sessionCostUSD
                // Antigravity ends its turn at a refused call. With nobody there, it goes on without that one.
                guard turn.deniedPermission, request.policyContext.isUnattended, round < Self.maxRefusedRounds,
                    SubprocessLifecycle.sanitizedNonEmpty(updates.finalText) == nil, !liveTurn.wasInterrupted
                else { break }
                parts = [request.refusalNote]
            }
            let wasInterrupted = liveTurn.wasInterrupted
            await noteTold(told, ifHeard: !wasInterrupted)
            if updates.finalText.isEmpty, let resultText = result["text"] as? String, !resultText.isEmpty {
                updates.finalText = resultText
                sink.yield(.textDelta(resultText))
            }
            outcome = Self.outcome(
                finalText: updates.finalText, fallbackText: updates.lastAnswerText,
                stopReason: result["stopReason"] as? String, agentName: displayName,
                // A run with nobody there says what it was refused, which is no failure of its own.
                deniedPermission: turn.deniedPermission && !request.policyContext.isUnattended,
                // A folder wouldn't have helped when it was a tool of the person's own server they declined.
                hasWorkingDirectory: turn.request.workingDirectory != nil || !turn.request.activeMCPServers.isEmpty)
            if request.persistSession, !Task.isCancelled || wasInterrupted, session.isRunning {
                (session.hasInstructions, session.didFallbackFromResume, parkedSession) = (true, false, session)
            }
        } catch {
            await noteTold(request, ifHeard: false)
            if !Task.isCancelled {
                // Reap first so the stderr pipe hits EOF and the tail is complete.
                SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                SubprocessLifecycle.reap(pid: child.pid, blocking: true)
                outcome = .failed(
                    message: turn.clock.timeoutMessage(agentName: displayName) ?? child.stderr.annotate(error.message))
            }
        }
        watchdog.cancel()
        if let parkedSession {
            await parkOrEnd(parkedSession, turn: liveTurn, canPark: true)
        } else {
            liveTurn.settle()
            await clearTurn(liveTurn)
            SubprocessLifecycle.closeAndReap(child)
            await clearProcess(pid: child.pid)
        }
        await clearProcess(pid: nil)
        await clearStreamTask(generation: generation)
        if let outcome, !Task.isCancelled { sink.yield(outcome) }
        sink.finish()
    }

    static func outcome(
        finalText: String, fallbackText: String = "", stopReason: String?, agentName: String,
        deniedPermission: Bool, hasWorkingDirectory: Bool
    ) -> HarnessEvent {
        guard SubprocessLifecycle.sanitizedNonEmpty(finalText) == nil else { return .completed(finalText: finalText) }
        if deniedPermission {
            return .failed(
                message: !hasWorkingDirectory
                    ? "\(agentName) can change files and run commands only in a folder. Choose one for this chat, then try again."
                    : "\(agentName) stopped because it wasn't allowed to change files or run a command.")
        }
        let reason = normalizedLower(stopReason)
        guard reason.isEmpty || reason == "end_turn" else {
            return .failed(message: emptyResponseFailureMessage(stopReason: reason, agentName: agentName))
        }
        return .completed(
            finalText: SubprocessLifecycle.sanitizedNonEmpty(fallbackText) == nil ? finalText : fallbackText)
    }

    private func record(_ session: WarmSession, for request: HarnessRequest) {
        lastSessionID = session.sessionID
        if request.persistSession, session.supportsLoadSession {
            warm.savedSessionIDs[request.sessionID] = session.sessionID
        }
    }

    // MARK: - Actions - Session Setup

    private nonisolated func spawnAgent(
        for request: HarnessRequest
    ) -> Result<SubprocessLifecycle.PersistentChild, SubprocessLifecycle.SpawnError> {
        SubprocessLifecycle.spawnPersistentChild(
            // The person can give an agent arguments of their own, but not this one outside Full Access.
            arguments: [executablePath]
                + arguments.filter { request.isFullAccess || !$0.contains("dangerously-skip-permissions") }
                + (sandbox(for: request)?.arguments ?? []),
            environment: Self.childEnvironment(
                nonce: request.mcpNonce,
                extraEnvironment: extraEnvironment.merging(guardSetup?.environment(request) ?? [:]) { $1 },
                strippedEnvironmentKeys: strippedEnvironmentKeys),
            workingDirectory: request.spawnDirectory)
    }

    /// Introduces Ohm to a fresh agent, signs in when it asks, and loads the session named `resumeID` or makes one.
    private nonisolated func prepareSession(
        on fresh: Connection, key: WarmKey, resumeID: String?, in turn: TurnContext
    ) async throws(CallError) -> WarmSession {
        var connection = fresh
        let request = turn.request
        let initResult = try await call(
            "initialize",
            [
                "protocolVersion": 1, "clientInfo": ["name": "ohm", "version": "1.0.0"],
                "clientCapabilities": [
                    "fs": ["readTextFile": false, "writeTextFile": false], "terminal": false,
                    "session": request.asksForSuggestion ? ["promptSuggestions": [String: Any]()] : [:],
                ],
            ],
            on: &connection, in: turn)
        let loadSupported = ((initResult["agentCapabilities"] as? [String: Any])?["loadSession"] as? Bool) == true
        let promptSteer = Self.steersWithPrompt(
            initializeResult: initResult, displayName: displayName, executablePath: executablePath)
        let authMethod = Self.resolveAuthMethodID(
            configured: authMethodID, authMethods: Self.parseAuthMethodIDs(from: initResult),
            displayName: displayName, executablePath: executablePath)
        let authenticatesFirst =
            SubprocessLifecycle.sanitizedNonEmpty(authMethodID) != nil
            || Self.isAntigravityAgent(displayName: displayName, executablePath: executablePath)
        if authenticatesFirst, let authMethod {
            do throws(CallError) {
                _ = try await call("authenticate", ["methodId": authMethod], on: &connection, in: turn)
            } catch { throw formatted(error) }
        }
        let mcpServers = Self.buildMCPServersPayload(
            ohmExecutablePath: ohmExecutablePath, ohmMCPBaseArgs: ohmMCPBaseArgs,
            socketPath: request.mcpSocketPath, nonce: request.mcpNonce, userServers: request.activeMCPServers,
            remoteKinds: Self.remoteMCPKinds(in: initResult))
        let cwd = request.spawnDirectory.path
        let mode = request.askingMode == .readFolder ? HarnessPermissionMode.guardMode : request.askingMode
        if loadSupported, let resumeID {
            do throws(CallError) {
                let loaded = try await call(
                    "session/load",
                    [
                        "sessionId": resumeID, "cwd": cwd, "mcpServers": mcpServers,
                        "permissionMode": mode.rawValue,
                    ],
                    on: &connection, in: turn)
                return WarmSession(
                    key: key, connection: connection, sessionID: Self.sessionID(in: loaded) ?? resumeID,
                    reply: loaded, supportsLoadSession: true, didLoad: true, didFallbackFromResume: false,
                    promptSteerSupported: promptSteer.supported, promptSteerMetaJSON: promptSteer.metaJSON)
            } catch {
                if error.code == nil || Task.isCancelled { throw error }
                await forgetSession(request.sessionID)
            }
        }
        let sessionParams: [String: Any] = [
            "cwd": cwd, "mcpServers": mcpServers, "permissionMode": mode.rawValue,
        ]
        let reply: [String: Any]
        do throws(CallError) {
            do throws(CallError) {
                reply = try await call("session/new", sessionParams, on: &connection, in: turn)
            } catch {
                guard error.code == -32000, !authenticatesFirst, let authMethod else { throw error }
                _ = try await call("authenticate", ["methodId": authMethod], on: &connection, in: turn)
                reply = try await call("session/new", sessionParams, on: &connection, in: turn)
            }
        } catch { throw formatted(error) }
        guard let sessionID = Self.sessionID(in: reply), !sessionID.isEmpty else {
            throw CallError(message: "\(displayName) session/new response missing sessionId")
        }
        return WarmSession(
            key: key, connection: connection, sessionID: sessionID, reply: reply,
            supportsLoadSession: loadSupported, didLoad: false, didFallbackFromResume: resumeID != nil,
            promptSteerSupported: promptSteer.supported, promptSteerMetaJSON: promptSteer.metaJSON)
    }

    @discardableResult
    private nonisolated func set(
        _ optionID: String, to value: String, on session: inout WarmSession, in turn: TurnContext
    ) async throws(CallError) -> Bool {
        let reply = try await call(
            "session/set_config_option", ["sessionId": session.sessionID, "configId": optionID, "value": value],
            on: &session.connection, in: turn)
        let options = ConfigOption.all(in: reply)
        if !options.isEmpty {
            session.options = options
            return true
        }
        if let index = session.options.firstIndex(where: { $0.id == optionID }) {
            session.options[index].current = value
        }
        return false
    }

    private nonisolated func applyGuard(to session: inout WarmSession, in turn: TurnContext) async throws(CallError) {
        guard !turn.request.isFullAccess, let mode = guardSetup?.mode else { return }
        do throws(CallError) {
            _ = try await call(
                "session/set_mode", ["sessionId": session.sessionID, "modeId": mode], on: &session.connection, in: turn)
        } catch { throw error.code == nil ? error : CallError(message: refusal) }
    }

    private nonisolated func applyModelAndEffort(to session: inout WarmSession, in turn: TurnContext)
        async throws(CallError)
    {
        try await applyGuard(to: &session, in: turn)
        let requested = SubprocessLifecycle.sanitizedNonEmpty(turn.request.model)
        let target = requested == "default" ? session.initialModelID : requested
        if let model = target, model != session.resolvedModelID {
            let refreshed = try await setModel(model, on: &session, in: turn)
            session.resolvedModelID = model
            session.appliedEffortValue =
                refreshed ? SubprocessLifecycle.sanitizedNonEmpty(Self.effortOption(in: session.options)?.current) : nil
        }
        guard let option = Self.effortOption(in: session.options), let id = option.id else { return }
        let effort = Self.acpEffortValue(for: turn.request.reasoningEffort, values: option.values)
        guard effort != session.appliedEffortValue, (try? await set(id, to: effort, on: &session, in: turn)) != nil
        else { return }
        session.appliedEffortValue = effort
    }

    private nonisolated func setModel(
        _ model: String, on session: inout WarmSession, in turn: TurnContext
    ) async throws(CallError) -> Bool {
        let older: [String: Any] = ["sessionId": session.sessionID, "modelId": model]
        guard let id = session.options.first(where: { $0.id == "model" || $0.category == "model" })?.id else {
            _ = try await call("session/set_model", older, on: &session.connection, in: turn)
            return false
        }
        do throws(CallError) { return try await set(id, to: model, on: &session, in: turn) } catch {
            guard error.code != nil,
                (try? await call("session/set_model", older, on: &session.connection, in: turn)) != nil
            else { throw error }
            return false
        }
    }

    // MARK: - Actions - ACP Protocol & Stream Helpers

    nonisolated func offer(in message: [String: Any], from _: SubprocessLifecycle.PersistentChild) -> HarnessOffer? {
        guard message["method"] as? String == "session/update",
            let update = (message["params"] as? [String: Any])?["update"] as? [String: Any]
        else { return nil }
        switch update["sessionUpdate"] as? String {
        case "available_commands_update":
            return .commands(from: update["availableCommands"] as? [[String: Any]] ?? [])
        case "prompt_suggestions_update":
            let prompts = (update["suggestions"] as? [[String: Any]] ?? []).compactMap {
                $0["prompt"] as? [[String: Any]]
            }
            let texts = prompts.map { $0.map { $0["type"] as? String == "text" ? $0["text"] as? String : nil } }
            return .suggestion(from: texts.first { !$0.contains(nil) }?.compactMap(\.self).joined())
        default: return nil
        }
    }

    private static func cancelNotice(for sessionID: String) -> [String: Any] {
        ["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionID]]
    }

    /// Without a prompt out, what the agent tells of its session belongs to no later one.
    nonisolated func hearsWhileParked(_ message: [String: Any], in session: WarmSession) -> Bool {
        if hears(message, in: session) { return true }
        let update = (message["params"] as? [String: Any])?["update"] as? [String: Any]
        if let kind = update?["sessionUpdate"] as? String,
            ["agent_message_chunk", "agent_thought_chunk", "tool_call"].contains(kind)
        {
            backgroundTasks.beganUnaskedTurn(interrupt: Self.cancelNotice(for: session.sessionID))
        }
        return hearsJob(in: message) || message["method"] != nil && message["id"] == nil
    }

    /// Notes what `message` says of the agent's commands, and answers whether it is about one of an earlier turn.
    private nonisolated func hearsJob(in message: [String: Any]) -> Bool {
        guard message["method"] as? String == "session/update", let params = message["params"] as? [String: Any],
            let update = params["update"] as? [String: Any],
            ["tool_call", "tool_call_update"].contains(update["sessionUpdate"] as? String),
            let id = update["toolCallId"] as? String, !id.isEmpty
        else { return false }
        let status = Self.normalizedLower(update["status"])
        if ["completed", "failed", "cancelled", "canceled"].contains(status) {
            let raw = update["rawOutput"] as? [String: Any]
            let blocks = (update["content"] as? [[String: Any]] ?? []).compactMap {
                ($0["content"] as? [String: Any])?["text"] as? String
            }
            return backgroundTasks.ended(
                id, outcome: status, exitCode: (raw?["exit_code"] ?? raw?["exitCode"]) as? Int,
                output: update["rawOutput"] as? String ?? raw?["output"] as? String ?? blocks.joined(separator: "\n"))
        }
        if Self.canOutliveTurn(update) {
            let title = update["title"] as? String ?? update["name"] as? String ?? ""
            let kind = Self.normalizedLower(update["kind"])
            let input = update["rawInput"] as? [String: Any] ?? update["args"] as? [String: Any]
            let command = (input?["CommandLine"] ?? input?["command"] ?? input?["cmd"]) as? String
            let blocks = (update["content"] as? [[String: Any]] ?? []).compactMap {
                ($0["content"] as? [String: Any])?["text"] as? String
            }
            let output = blocks.isEmpty ? nil : blocks.joined(separator: "\n")
            let mappedKind =
                Self.toolDetail(from: update, name: update["name"] as? String ?? "").kind == .agent
                ? "subagent" : (Self.timerTitles.contains(Self.normalizedLower(update["title"])) ? "timer" : kind)
            backgroundTasks.callBegan(
                HarnessBackgroundJob(
                    id: id, title: Self.cleanACPTitle(title, rawKind: kind) ?? title, kind: mappedKind,
                    command: command, output: output,
                    stop: (params["sessionId"] as? String).map(Self.cancelNotice(for:))))
        } else if let blocks = update["content"] as? [[String: Any]] {
            let chunk =
                blocks.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }.joined(separator: "\n")
            if !chunk.isEmpty { backgroundTasks.update(id: id, appendingOutput: chunk) }
        }
        return pendingBackgroundTasks.contains { $0.id == id }
    }

    /// Whether a call can go on once its turn ends: a command, a subagent or a timer, but no server left to run.
    private static func canOutliveTurn(_ call: [String: Any]) -> Bool {
        if timerTitles.contains(normalizedLower(call["title"])) { return true }
        let input = call["rawInput"] as? [String: Any] ?? call["args"] as? [String: Any]
        guard input?["IsDaemon"] as? Bool != true else { return false }
        return [.command, .agent].contains(toolDetail(from: call, name: call["name"] as? String ?? "").kind)
    }

    static func childEnvironment(
        nonce: String?, extraEnvironment: [String: String] = [:], strippedEnvironmentKeys: Set<String> = [],
        base: [String: String]? = nil
    ) -> [String: String] {
        SubprocessLifecycle.loginEnvironment(
            base: base, nonce: nonce, extra: extraEnvironment, stripping: strippedEnvironmentKeys)
    }

    static func parseAuthMethodIDs(from initializeResult: [String: Any]) -> [String] {
        (initializeResult["authMethods"] as? [[String: Any]] ?? []).compactMap {
            SubprocessLifecycle.sanitizedNonEmpty($0["id"] as? String)
        }
    }

    static func isAntigravityAgent(displayName: String, executablePath: String) -> Bool {
        let binary = URL(fileURLWithPath: executablePath).lastPathComponent.lowercased()
        return displayName.lowercased().contains("antigravity") || binary == "agy" || binary.contains("antigravity")
    }

    /// Reports whether an ACP agent accepts a mid-turn `session/prompt` as a live steer (matching T3 Code's list:
    /// Antigravity `agy acp` 1.5.0+, and `fx` when it advertises `_meta.fx.steering`).
    static func steersWithPrompt(
        initializeResult: [String: Any], displayName: String, executablePath: String
    ) -> (supported: Bool, metaJSON: Data?) {
        if isAntigravityAgent(displayName: displayName, executablePath: executablePath) {
            let raw = (initializeResult["agentInfo"] as? [String: Any])?["version"] as? String
            let parts = (raw ?? "").split(separator: ".").prefix(3).compactMap {
                Int($0.prefix(while: \.isNumber))
            }
            let version = (
                parts.count > 0 ? parts[0] : 0,
                parts.count > 1 ? parts[1] : 0,
                parts.count > 2 ? parts[2] : 0
            )
            return (version >= (1, 5, 0), nil)
        }
        let meta = (initializeResult["agentCapabilities"] as? [String: Any])?["_meta"] as? [String: Any]
        if (meta?["fx"] as? [String: Any])?["steering"] as? Bool == true {
            return (true, try? JSONSerialization.data(withJSONObject: ["fx": ["steer": true]]))
        }
        return (false, nil)
    }

    static func resolveAuthMethodID(
        configured: String?, authMethods: [String], displayName: String, executablePath: String
    ) -> String? {
        if let configured = SubprocessLifecycle.sanitizedNonEmpty(configured) {
            return configured == "oauth-business" && !authMethods.contains("oauth-business")
                && authMethods.contains("oauth-personal")
                ? "oauth-personal" : configured
        }
        return authMethods.contains("oauth-personal")
            ? "oauth-personal"
            : (isAntigravityAgent(displayName: displayName, executablePath: executablePath) ? authMethods.first : nil)
    }

    private static func normalizedLower(_ raw: Any?) -> String {
        (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }

    private static func inputDict(in update: [String: Any]) -> [String: Any]? {
        (update["rawInput"] as? [String: Any]) ?? (update["arguments"] as? [String: Any])
    }

    private static func isAuthError(_ error: CallError) -> Bool {
        error.code == -32000 || containsAny(error.message, authErrorNeedles)
    }

    private nonisolated func formatted(_ error: CallError) -> CallError {
        Self.isAuthError(error)
            ? CallError(
                code: error.code,
                message: "Authentication required. Sign in to \(displayName) in Settings → Providers.")
            : error
    }

    private static func sessionID(in reply: [String: Any]) -> String? {
        (reply["sessionId"] as? String) ?? (reply["session_id"] as? String)
    }

    static func currentModel(in session: [String: Any]) -> String? {
        let model = ConfigOption.all(in: session).first { $0.category == "model" || $0.id == "model" }
        let candidates: [String?] = [
            model?.current, (session["models"] as? [String: Any])?["currentModelId"] as? String,
            session["currentModelId"] as? String, session["modelId"] as? String, session["model"] as? String,
        ]
        return candidates.lazy.compactMap(SubprocessLifecycle.sanitizedNonEmpty).first
    }

    static func effortOption(in options: [ConfigOption]) -> ConfigOption? {
        options.first { o in [o.id, o.category].contains { effortOptionNames.contains($0?.lowercased() ?? "") } }
    }

    private static func acpEffortValue(for effort: HarnessReasoningEffort, values: [String]) -> String {
        if values.contains(effort.rawValue) { return effort.rawValue }
        func matching(_ id: String) -> String? {
            values.first { $0.caseInsensitiveCompare(id) == .orderedSame }
        }
        if let match = matching(effort.rawValue) { return match }
        let offered = values.compactMap { HarnessReasoningEffort(rawValue: $0.lowercased()) }
        if offered.isEmpty {
            // Agents without a list traditionally use three levels. Keep custom IDs intact.
            guard HarnessReasoningEffort.knownScale.contains(effort) else { return effort.rawValue }
            return effort.clamped(to: [.low, .medium, .high]).rawValue
        }
        let fallback = effort.clamped(to: offered).rawValue
        return matching(fallback) ?? fallback
    }

    static func buildMCPServersPayload(
        ohmExecutablePath: String, ohmMCPBaseArgs: [String], socketPath: String?, nonce: String?,
        userServers: [OhmUserMCPServer] = [], remoteKinds: Set<OhmUserMCPServer.RemoteKind> = []
    ) -> [[String: Any]] {
        let ohm = MCPSpec(command: ohmExecutablePath, baseArgs: ohmMCPBaseArgs, socketPath: socketPath, nonce: nonce)
            .map { ["name": "ohm", "command": $0.command, "args": $0.args, "env": $0.envEntries] as [String: Any] }
        return [ohm].compactMap(\.self)
            + userServers.filter { $0.isUsable(byACPAgentWith: remoteKinds) }.map { $0.resolved().acpEntry }
    }

    /// The servers at an address the agent says it can reach.
    static func remoteMCPKinds(in initializeResult: [String: Any]) -> Set<OhmUserMCPServer.RemoteKind> {
        let capabilities = initializeResult["agentCapabilities"] as? [String: Any]
        let mcp = capabilities?["mcpCapabilities"] as? [String: Any]
        return Set(OhmUserMCPServer.RemoteKind.allCases.filter { mcp?[$0.rawValue] as? Bool == true })
    }

    /// What a turn's `session/update` notifications have said so far.
    struct SessionUpdates {
        private struct CallState {
            var name: String?
            var kind: HarnessToolKind?
            var isSuppressed = false
            var isOhmMCP = false
        }

        var finalText = ""
        /// Preserves the most recent non-empty prose segment (untrimmed) so a trailing cleanup tool call cannot blank a
        /// normally completed reply.
        var lastAnswerText = ""
        private var calls: [String: CallState] = [:]
        private let earlierCostUSD: Double?
        private var toldCostUSD: Double?
        private var endedPrompts = HarnessUsage()
        private var prompt = HarnessUsage()

        init(sessionCostUSD: Double? = nil) { earlierCostUSD = sessionCostUSD }

        /// What the session has cost, its earlier turns included, when that is known.
        var sessionCostUSD: Double? { toldCostUSD ?? earlierCostUSD }

        mutating func clearAnswer() { (finalText, lastAnswerText) = ("", "") }

        /// The turn's count once a prompt of it ended, with what the agent `said` of that prompt.
        mutating func promptEnded(with said: [String: Any]?) -> HarnessEvent? {
            defer { (endedPrompts, prompt) = (endedPrompts + prompt, HarnessUsage()) }
            return used(said)
        }

        private mutating func used(_ counts: [String: Any]?, sessionCost: [String: Any]? = nil) -> HarnessEvent? {
            let told = HarnessUsage(counts, as: .acp)
            let cost = sessionCost?["currency"] as? String == "USD" ? sessionCost?["amount"] as? Double : nil
            guard told != nil || cost != nil else { return nil }
            prompt = prompt.updated(by: told ?? HarnessUsage())
            toldCostUSD = cost ?? toldCostUSD
            var usage = endedPrompts + prompt
            usage.costMicros = toldCostUSD.flatMap { now in
                earlierCostUSD.map { Int64(((now - $0) * 1_000_000).rounded()) }
            }
            return .usage(usage)
        }

        private mutating func detailEvent(
            for update: [String: Any], callID: String, name: String,
            cachedKind: HarnessToolKind?, cacheResult: Bool, skipIfScrubbed: Bool
        ) -> HarnessEvent? {
            let detail = ACPHarness.toolDetail(from: update, name: name, cachedKind: cachedKind)
            if cacheResult, detail.kind != .other, !callID.isEmpty {
                calls[callID, default: CallState()].kind = detail.kind
            }
            if skipIfScrubbed, detail.didScrubRuntimePath { return nil }
            return .toolCallDetail(
                callID: callID, kind: detail.kind, target: detail.target, count: detail.count,
                intent: HarnessToolKind.intent(in: update))
        }

        mutating func events(from obj: [String: Any]) -> [HarnessEvent] {
            guard (obj["method"] as? String) == "session/update",
                let params = obj["params"] as? [String: Any]
            else { return [] }
            let update = (params["update"] as? [String: Any]) ?? params
            let kind = (update["sessionUpdate"] as? String) ?? (update["type"] as? String) ?? ""

            switch kind {
            case "agent_message_chunk":
                guard let text = ACPHarness.extractChunkText(from: update), !text.isEmpty else { return [] }
                finalText.append(text)
                return [.textDelta(text)]

            case "agent_thought_chunk":
                guard let text = ACPHarness.extractChunkText(from: update), !text.isEmpty else { return [] }
                return [.reasoningDelta(text)]

            case "usage_update":
                // Antigravity counts a prompt as it goes. Others count it once it ended, and tell only the cost here.
                let meta = (update["_meta"] as? [String: Any])?["antigravity"] as? [String: Any]
                let event = used(
                    meta?["turnUsage"] as? [String: Any], sessionCost: update["cost"] as? [String: Any])
                return event.map { [$0] } ?? []

            case "tool_call", "tool_call_update":
                let isStart = kind == "tool_call"
                let callID =
                    (update["toolCallId"] as? String) ?? (update["callId"] as? String)
                    ?? (update["id"] as? String) ?? (isStart ? UUID().uuidString : "")
                let hasID = !callID.isEmpty
                let status = ((update["status"] as? String) ?? "").lowercased()
                let isTerminal = status == "completed" || status == "failed"
                let rawKind = ACPHarness.normalizedLower(update["kind"])
                let unwrappedMCP = ACPHarness.unwrapMCPToolCall(from: update)
                let explicitServer =
                    ACPHarness.mcpServerName(in: ACPHarness.inputDict(in: update))
                    ?? ACPHarness.mcpServerName(in: update)
                let isFrameOhmMCP =
                    (unwrappedMCP.map { HarnessToolKind.isOhmToolName($0.toolName, server: $0.server) } ?? false)
                    || explicitServer == "ohm"
                let existing = hasID ? calls[callID] : nil
                let isOhmMCP = isFrameOhmMCP || existing?.isOhmMCP == true
                let isAnyMCP =
                    unwrappedMCP != nil || explicitServer != nil || rawKind == "mcp" || existing?.isOhmMCP == true

                if isStart {
                    if !isOhmMCP, ACPHarness.isInternalAgentRuntimeCall(update, rawKind: rawKind) {
                        if hasID { calls[callID, default: CallState()].isSuppressed = true }
                        return []
                    }
                    if isFrameOhmMCP, hasID { calls[callID, default: CallState()].isOhmMCP = true }
                } else if existing?.isSuppressed == true {
                    if isTerminal { calls.removeValue(forKey: callID) }
                    return []
                } else if existing?.name == nil, !isOhmMCP,
                    ACPHarness.isInternalAgentRuntimeCall(update, rawKind: rawKind)
                {
                    if !isTerminal, hasID { calls[callID] = CallState(isSuppressed: true) }
                    return []
                }

                let useKindAsName = !isAnyMCP && ACPHarness.exactLabelACPKinds.contains(rawKind)
                let fallback =
                    (update["title"] as? String) ?? (update["name"] as? String) ?? (update["tool"] as? String)
                    ?? (!isAnyMCP && !rawKind.isEmpty ? rawKind : "tool")
                let preferred = useKindAsName ? rawKind : fallback
                let rawName = unwrappedMCP?.toolName ?? (isStart ? preferred : (existing?.name ?? preferred))
                let isNonOhmMCP =
                    unwrappedMCP.map { !HarnessToolKind.isOhmToolName($0.toolName, server: $0.server) } ?? false
                let sanitized =
                    !isAnyMCP && HarnessToolKind.isAgentRuntimePath(rawName)
                    ? (rawKind.isEmpty ? "tool" : rawKind) : rawName
                let name =
                    isNonOhmMCP
                    ? sanitized
                    : HarnessToolKind.canonicalOhmToolName(
                        HarnessToolKind.stepName(sanitized, ACPHarness.inputDict(in: update), server: explicitServer))
                let hasDetail =
                    unwrappedMCP != nil || update["kind"] != nil
                    || (update["locations"] as? [[String: Any]])?.isEmpty == false
                    || update["rawInput"] != nil || update["args"] != nil || update["arguments"] != nil

                var out: [HarnessEvent] = []
                let cachedKind: HarnessToolKind?
                if isStart {
                    if existing?.name == nil {
                        if SubprocessLifecycle.sanitizedNonEmpty(finalText) != nil { lastAnswerText = finalText }
                        finalText = ""
                    }
                    if hasID { calls[callID, default: CallState()].name = name }
                    out.append(.toolCallStarted(name: name, callID: callID))
                    cachedKind = existing?.kind
                } else if isTerminal {
                    cachedKind = calls.removeValue(forKey: callID)?.kind
                    let isError = status == "failed"
                    out.append(
                        .toolCallFinished(
                            name: name, callID: callID, isError: isError,
                            failure: isError ? HarnessEvent.failureText(update["content"] ?? update["rawOutput"]) : nil)
                    )
                } else {
                    guard hasDetail, hasID else { return [] }
                    cachedKind = existing?.kind
                }
                if hasDetail,
                    let ev = detailEvent(
                        for: update, callID: callID, name: name, cachedKind: cachedKind,
                        cacheResult: !isTerminal, skipIfScrubbed: !isStart)
                {
                    out.append(ev)
                }
                return out

            default: return []
            }
        }
    }

    private static func hasWordPrefix(_ text: String, _ prefix: String) -> Bool {
        guard text.hasPrefix(prefix) else { return false }
        let next = text.index(text.startIndex, offsetBy: prefix.count)
        return next == text.endIndex || " _-(".contains(text[next])
    }

    private static func isReadOnlyOperation(_ update: [String: Any], rawKind: String) -> Bool {
        if readOnlyACPKinds.contains(rawKind) { return true }
        guard rawKind.isEmpty else { return false }
        let title = normalizedLower(update["title"])
        return !title.isEmpty && readTitlePrefixes.contains { hasWordPrefix(title, $0) }
    }

    private static func containsRuntimePath(_ dict: [String: Any]?, keys: [String]) -> Bool {
        guard let dict else { return false }
        return keys.contains { (dict[$0] as? String).map(HarnessToolKind.isAgentRuntimePath) == true }
    }

    private static func isInternalAgentRuntimeCall(_ update: [String: Any], rawKind: String) -> Bool {
        guard isReadOnlyOperation(update, rawKind: rawKind) else { return false }
        if (update["locations"] as? [[String: Any]])?.contains(where: {
            containsRuntimePath($0, keys: ["path", "uri"])
        }) == true {
            return true
        }
        for key in ["rawInput", "arguments", "args"] {
            if containsRuntimePath(update[key] as? [String: Any], keys: runtimeInputPathKeys) { return true }
            if let str = update[key] as? String, HarnessToolKind.isAgentRuntimePath(str) { return true }
        }
        return (update["title"] as? String).map(HarnessToolKind.isAgentRuntimePath) == true
    }

    private static func scrubDetailTarget(_ raw: String?) -> (target: String?, didScrub: Bool) {
        guard let raw else { return (nil, false) }
        let cleaned = shortenEscapingPath(HarnessToolKind.scrubURLTarget(raw))
        return HarnessToolKind.isAgentRuntimePath(raw) || HarnessToolKind.isAgentRuntimePath(cleaned)
            ? (nil, true) : (cleaned, false)
    }

    static func shortenEscapingPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        guard normalized.hasPrefix("../") else { return trimmed }
        let last = (normalized as NSString).lastPathComponent
        return last.isEmpty || last == ".." || last == "." ? trimmed : last
    }

    static func cleanACPTitle(_ rawTitle: String, rawKind: String) -> String? {
        func strip(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "`"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var title = strip(rawTitle)
        guard !title.isEmpty, title.lowercased() != rawKind else { return nil }
        for prefixes in [titlePrefixes, titleNouns] {
            let lower = title.lowercased()
            if let prefix = prefixes.first(where: lower.hasPrefix) {
                let remainder = strip(String(title.dropFirst(prefix.count)))
                if !remainder.isEmpty { title = remainder }
            }
        }
        if HarnessToolKind.isAgentRuntimePath(title) { return nil }
        title = shortenEscapingPath(title)
        return title.isEmpty ? nil : title
    }

    private static func unwrapMCPToolCall(
        from update: [String: Any]
    ) -> (server: String?, toolName: String, arguments: [String: Any]?)? {
        guard let container = (update["rawInput"] as? [String: Any]) ?? (update["args"] as? [String: Any]),
            let toolName = SubprocessLifecycle.sanitizedNonEmpty(
                (container["ToolName"] as? String) ?? (container["toolName"] as? String))
        else { return nil }
        let server = mcpServerName(in: container)
        guard server != nil || ((update["name"] as? String)?.lowercased() == "call_mcp_tool") else { return nil }
        let arguments = (container["Arguments"] as? [String: Any]) ?? (container["arguments"] as? [String: Any])
        return (server, HarnessToolKind.stepName(toolName, arguments, server: server), arguments)
    }

    private static func toolDetail(
        from update: [String: Any], name: String, cachedKind: HarnessToolKind? = nil
    ) -> (kind: HarnessToolKind, target: String?, count: Int?, didScrubRuntimePath: Bool) {
        if let mcp = unwrapMCPToolCall(from: update) {
            let mapped = HarnessToolKind.ohmToolKind(for: mcp.toolName, server: mcp.server) ?? .mcp
            let extracted = HarnessToolKind.extractTarget(from: mcp.arguments, keys: mcpTargetKeys)
            let scrubbed = scrubDetailTarget(extracted.target)
            return (mapped, scrubbed.target, scrubbed.didScrub ? nil : extracted.count, scrubbed.didScrub)
        }
        let rawKind = normalizedLower(update["kind"])
        let lowerName = name.lowercased()
        let locations = update["locations"] as? [[String: Any]]
        let multiCount = (locations?.count ?? 0) > 1 ? locations?.count : nil
        let locationPath = locations?.compactMap { SubprocessLifecycle.sanitizedNonEmpty($0["path"] as? String) }.first
        let rawInput = inputDict(in: update)
        let explicitServer = mcpServerName(in: rawInput) ?? mcpServerName(in: update)
        if let ohmKind = HarnessToolKind.ohmToolKind(for: name, server: explicitServer) {
            let target = locationPath ?? HarnessToolKind.extractTarget(from: rawInput, keys: ohmTargetKeys).target
            let scrubbed = scrubDetailTarget(target)
            return (ohmKind, scrubbed.target, scrubbed.didScrub ? nil : multiCount, scrubbed.didScrub)
        }
        let mappedKind: HarnessToolKind =
            ["search", "code_search", "grep", "glob"].contains(rawKind)
            ? (lowerName.contains("web") ? .webSearch : .codeSearch)
            : rawKindMap[rawKind] ?? (cachedKind.flatMap { $0 != .other ? $0 : nil })
                ?? toolNameKindHints.first { lowerName.contains($0.0) }?.1 ?? .other
        let cleanedTitle = (update["title"] as? String).flatMap { cleanACPTitle($0, rawKind: rawKind) }
        let rawTarget: String? =
            mappedKind == .command
            ? (HarnessToolKind.extractTarget(from: rawInput, keys: ["command", "cmd"]).target ?? cleanedTitle)
                .flatMap(HarnessToolKind.firstProgramToken)
            : locationPath ?? HarnessToolKind.extractTarget(from: rawInput, keys: defaultTargetKeys).target
                ?? cleanedTitle
        let scrubbed = scrubDetailTarget(rawTarget)
        let didScrub =
            scrubbed.didScrub
            || (rawTarget == nil && (update["title"] as? String).map(HarnessToolKind.isAgentRuntimePath) == true)
        return (mappedKind, scrubbed.target, didScrub ? nil : multiCount, didScrub)
    }

    private static func extractChunkText(from update: [String: Any]) -> String? {
        if let content = update["content"] as? [String: Any], let text = content["text"] as? String { return text }
        if let blocks = update["content"] as? [[String: Any]] {
            let joined = blocks.compactMap { $0["text"] as? String }.joined()
            if !joined.isEmpty { return joined }
        }
        return update["text"] as? String
    }

    private static func matchesRPCID(_ rawID: Any?, expected: Int) -> Bool {
        (rawID as? Int) == expected || (rawID as? String).flatMap(Int.init) == expected
    }

    private static func rpcIDString(_ rawID: Any?) -> String? {
        if let string = rawID as? String { return string }
        if let int = rawID as? Int { return String(int) }
        return nil
    }

    /// Sends one JSON-RPC request and reads until its response, handing notifications to `onNotification` and
    /// answering every agent-to-client request on the way so the agent never stalls waiting on Ohm.
    private nonisolated func call(
        _ method: String, _ params: [String: Any], on connection: inout Connection, in turn: TurnContext,
        liveTurn: InterruptibleTurn? = nil,
        promptSteer: (sessionID: String, metaJSON: Data?, guardSlashCommands: Bool, sink: SteerableEventSink)? =
            nil,
        onNotification: ([String: Any]) -> Void = { _ in }
    ) async throws(CallError) -> [String: Any] {
        let id = connection.nextRPCID
        connection.nextRPCID += 1
        let child = connection.child
        if method == "session/prompt", let liveTurn, let promptSteer {
            liveTurn.allowPromptSteer(
                sessionID: promptSteer.sessionID, initialPromptID: String(id), metaJSON: promptSteer.metaJSON,
                guardSlashCommands: promptSteer.guardSlashCommands, sink: promptSteer.sink)
        }
        let message = Self.rpc(id, method: method, params: params)
        guard
            method == "session/prompt"
                ? writePrompt(message, to: child) : SubprocessLifecycle.writeJSONLine(message, to: child.inWriteFD)
        else { throw CallError(message: "\(displayName) failed writing \(method) request") }
        while !Task.isCancelled {
            guard let line = await connection.readBuffer.next(from: child.outReadFD, clock: turn.clock) else {
                if connection.readBuffer.didExceedLimit {
                    throw CallError(message: Self.lineOverflowMessage(agent: displayName))
                }
                break
            }
            guard let obj = Self.parseJSONObject(line) else { continue }
            if let requestMethod = obj["method"] as? String {
                if let requestID = obj["id"] {
                    let reply = await Self.reply(
                        toAgentRequest: requestMethod, id: requestID, params: obj["params"],
                        for: turn.request, wrapsMCPCalls: guardSetup?.wrapsMCPCalls == true,
                        sandbox: sandbox(for: turn.request), clock: turn.clock)
                    if reply.deniedPermission { turn.deniedPermission = true }
                    _ = SubprocessLifecycle.writeJSONLine(reply.payload, to: child.inWriteFD)
                } else if !hears(obj, from: child, in: turn.request.askingMode), !hearsJob(in: obj) {
                    onNotification(obj)
                }
            } else if let responseID = Self.rpcIDString(obj["id"]),
                liveTurn != nil && method == "session/prompt"
                    ? liveTurn!.isActivePromptResponse(responseID)
                    : Self.matchesRPCID(obj["id"], expected: id)
            {
                if let err = obj["error"] as? [String: Any] {
                    let code = err["code"] as? Int
                    if let fallback = liveTurn?.consumePromptMetaFallback(for: responseID, errorCode: code) {
                        _ = PrivateFile.writeAll(fallback, to: child.inWriteFD)
                        continue
                    }
                    throw CallError(code: code, message: (err["message"] as? String) ?? "ACP JSON-RPC error")
                }
                return (obj["result"] as? [String: Any]) ?? [:]
            }
        }
        throw CallError(message: "\(displayName) exited before \(method) response")
    }

    private static func mcpServerNames(in container: [String: Any]?) -> [String] {
        guard let container else { return [] }
        return container.compactMap { key, rawValue in
            guard mcpServerAliasKeys.contains(key.lowercased()) else { return nil }
            // Treat non-string or empty server aliases as ambiguous so provenance fails closed.
            return SubprocessLifecycle.sanitizedNonEmpty(rawValue as? String)?.lowercased() ?? ""
        }
    }

    private static func mcpServerName(in container: [String: Any]?) -> String? {
        let names = mcpServerNames(in: container)
        guard let first = names.first, !first.isEmpty, names.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// Whether anything in a permission request says that the tool is an MCP server's, whichever server that is.
    private static func isMCPToolCall(_ toolCall: [String: Any]?) -> Bool {
        let parts =
            [toolCall]
            + ["_meta", "rawInput", "args"].map { toolCall?[$0] as? [String: Any] }
        let names = [toolCall?["name"], toolCall?["toolName"], toolCall?["title"]].map(normalizedLower)
        return normalizedLower(toolCall?["kind"]) == "mcp"
            || names.contains { $0 == "call_mcp_tool" || $0.hasPrefix("mcp__") }
            || parts.contains { !mcpServerNames(in: $0).isEmpty }
    }

    /// Whether the agent itself says that a permission request is for a tool of Ohm's server: in its own fields or
    /// `_meta`, or, when it `wrapsMCPCalls`, by the server its wrapper is to call.
    ///
    /// Titles, tool names and what a tool is given come from a server or the model, so they never speak for Ohm. They
    /// do speak against it: one that names another server, or one of `otherServers`, makes the call that server's.
    static func isOhmMCPToolCall(
        _ toolCall: [String: Any]?, hasOhmMCP: Bool = true, wrapsMCPCalls: Bool = false, otherServers: [String] = []
    ) -> Bool {
        guard hasOhmMCP, let toolCall else { return false }
        let own = mcpServerNames(in: toolCall) + mcpServerNames(in: toolCall["_meta"] as? [String: Any])
        let inputs = ["rawInput", "args"].compactMap { toolCall[$0] as? [String: Any] }
        let names = ["name", "toolName", "title"].map { normalizedLower(toolCall[$0]) }.filter { !$0.isEmpty }
        let isWrappedCall =
            wrapsMCPCalls && normalizedLower(toolCall["name"]) == "call_mcp_tool" && !inputs.isEmpty
            && inputs.allSatisfy { $0["ServerName"] as? String == ExternalAgentSetup.serverName }
        // The wrapper's own name says nothing of a server, though one may be called `call`.
        let isOthers = names.contains { name in
            if isWrappedCall, name == "call_mcp_tool" { return false }
            return name.hasPrefix("mcp__") && !name.hasPrefix("mcp__ohm__")
                || otherServers.contains { server in
                    ["_", "/", ":", "."].contains { name.hasPrefix(server.lowercased() + $0) }
                }
        }
        return !isOthers && (!own.isEmpty || isWrappedCall)
            && (own + inputs.flatMap(mcpServerNames(in:))).allSatisfy { $0 == ExternalAgentSetup.serverName }
    }

    private static func canonicalizeWithAncestors(_ url: URL) -> URL? {
        var tail: [String] = []
        var probe = url.standardizedFileURL
        while true {
            var st = stat()
            if lstat(probe.path, &st) == 0 {
                // Reject dangling symlinks and unreadable realpaths fail-closed.
                guard let cResolved = realpath(probe.path, nil) else { return nil }
                defer { free(cResolved) }
                var resolved = URL(fileURLWithPath: String(cString: cResolved)).standardizedFileURL
                for part in tail.reversed() { resolved = resolved.appendingPathComponent(part, isDirectory: false) }
                return resolved.standardizedFileURL
            }
            guard errno == ENOENT else { return nil }
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { return nil }
            tail.append(probe.lastPathComponent)
            probe = parent
        }
    }

    private static func isToolCallInsideFolder(_ toolCall: [String: Any]?, folder: URL?) -> Bool {
        guard let toolCall, let folder, !folder.path.isEmpty else { return false }
        var candidates: [String] = []
        if let rawLocations = toolCall["locations"] {
            guard let locations = rawLocations as? [[String: Any]] else { return false }
            for location in locations {
                for key in ["path", "uri"] {
                    if let raw = location[key] {
                        guard let path = raw as? String else { return false }
                        candidates.append(path)
                    }
                }
            }
        }
        for key in ["rawInput", "args", "arguments"] {
            guard let rawContainer = toolCall[key] else { continue }
            guard let container = rawContainer as? [String: Any] else { return false }
            for (field, value) in container {
                let lowered = field.lowercased()
                if blockedEditCommandKeys.contains(lowered) { return false }
                guard editPathKeys.contains(lowered) else { continue }
                if let path = value as? String {
                    candidates.append(path)
                } else if let paths = value as? [String] {
                    candidates.append(contentsOf: paths)
                } else {
                    return false
                }
            }
        }
        guard !candidates.isEmpty, let canonicalRoot = canonicalizeWithAncestors(folder) else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for raw in candidates {
            guard !raw.isEmpty, raw == raw.trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.contains("\0"), !raw.lowercased().hasPrefix("file:"), !raw.contains("://")
            else { return false }
            let pathText = SubprocessLifecycle.expandingTilde(raw, home: home)
            if pathText.split(separator: "/", omittingEmptySubsequences: false).contains("..") { return false }
            let targetURL =
                pathText.hasPrefix("/")
                ? URL(fileURLWithPath: pathText).standardizedFileURL
                : canonicalRoot.appendingPathComponent(pathText).standardizedFileURL
            guard let resolved = canonicalizeWithAncestors(targetURL),
                resolved.path != canonicalRoot.path,
                OhmWorkspaceService.isInside(resolved.path, root: canonicalRoot.path)
            else { return false }
        }
        return true
    }

    /// Answers a request the agent sends Ohm. Only Full Access (`handsFree`) auto-allows unrestricted requests;
    /// Auto with an attached folder auto-allows read-only kinds, verified Ohm MCP calls, and edits inside that folder.
    static func reply(
        toAgentRequest method: String, id: Any, params: Any?,
        for request: HarnessRequest, wrapsMCPCalls: Bool = false, sandbox: ACPGuard.Sandbox? = nil,
        clock: ActivityClock = ActivityClock()
    ) async -> (payload: [String: Any], deniedPermission: Bool) {
        guard method == "session/request_permission" else {
            return (OhmMCPProtocol.error(id: id, code: -32601, message: "Method not found: \(method)"), false)
        }
        let params = params as? [String: Any]
        let options = (params?["options"] as? [[String: Any]]) ?? []
        let toolCall = params?["toolCall"] as? [String: Any]
        let kind = (toolCall?["kind"] as? String)?.lowercased() ?? ""
        // The agent names the kind and the files of a call, which say nothing of what another server's tool does. Not
        // every agent names the server, so beside the person's own servers only Ohm's calls are known for what they are.
        let isAgentsOwn = request.activeMCPServers.isEmpty && !isMCPToolCall(toolCall)
        let isAutoFolderEdit =
            isAgentsOwn && request.sandbox == .workspaceWrite && autoEditPermissionKinds.contains(kind)
            && isToolCallInsideFolder(toolCall, folder: request.workingDirectory)
        // Only the one command that was asked about is known to stay in the sandbox.
        let isConfined =
            isAgentsOwn && sandbox?.confines(toolCall) == true
            && options.contains { $0["kind"] as? String == "allow_once" }
        var allow =
            request.isFullAccess || isAgentsOwn && guardAllowedPermissionKinds.contains(kind)
            || isAutoFolderEdit || isConfined
            || isOhmMCPToolCall(
                toolCall, hasOhmMCP: request.hasOhmMCP, wrapsMCPCalls: wrapsMCPCalls,
                otherServers: request.activeMCPServers.map(\.name))
        let wasPrompted = !allow
        if wasPrompted {
            allow = await request.allows(makeApprovalRequest(toolCall: toolCall, kind: kind), clock: clock)
        }
        let answer = allow ? "allow" : "reject"
        // Keep prompted calls, confined commands and folder-scoped auto edits single-use so later ones still ask.
        let isSingleUse = wasPrompted || isAutoFolderEdit || isConfined
        let preferred = isSingleUse ? ["\(answer)_once"] : ["\(answer)_once", "\(answer)_always"]
        let optionID = preferred.lazy.compactMap { wanted in
            options.first { ($0["kind"] as? String) == wanted }?["optionId"] as? String
        }.first
        let outcome: [String: Any] =
            optionID.map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]
        return (OhmMCPProtocol.result(id: id, ["outcome": outcome]), !allow)
    }

    private static func sanitizeJSONValue(_ value: Any) -> Any {
        if let string = value as? String { return ApprovalTextSanitizer.sanitize(string) }
        if let dict = value as? [String: Any] {
            return Dictionary(dict.map { (ApprovalTextSanitizer.sanitize($0), sanitizeJSONValue($1)) }) { $1 }
        }
        return (value as? [Any]).map { $0.map(sanitizeJSONValue) } ?? value
    }

    private static func extractRealOperation(from rawInput: Any?) -> (summary: String, detail: String)? {
        if let string = rawInput as? String { return CodexHarness.sanitizedNonEmpty(string).map { ($0, $0) } }
        let fields = rawInput as? [String: Any]
        guard let rawInput, fields?.isEmpty == false || (rawInput as? [Any])?.isEmpty == false else { return nil }
        let names = ["command", "cmd", "CommandLine", "script", "path", "filePath", "url", "code"]
        let primary = names.lazy.compactMap { key in
            CodexHarness.sanitizedNonEmpty(fields?[key] as? String)
                ?? CodexHarness.sanitizedNonEmpty((fields?[key] as? [String])?.joined(separator: " "))
        }.first
        let sanitized = sanitizeJSONValue(rawInput)
        guard JSONSerialization.isValidJSONObject(sanitized),
            let json = CodexHarness.sanitizedNonEmpty(OhmJSON.string(sanitized, fallback: ""))
        else { return primary.map { ($0, $0) } }
        return (primary ?? json, json)
    }

    private static func makeApprovalRequest(toolCall: [String: Any]?, kind: String) -> AgentApprovalRequest? {
        guard let toolCall,
            let operation = extractRealOperation(
                from: toolCall["rawInput"] ?? toolCall["args"] ?? toolCall["arguments"])
        else { return nil }
        let rawToolName =
            [toolCall["toolName"] as? String, toolCall["name"] as? String].compactMap(CodexHarness.sanitizedNonEmpty)
            .first
            ?? CodexHarness.sanitizedNonEmpty(kind) ?? "tool"
        return .ofAgent(rawToolName, summary: operation.summary, detail: operation.detail)
    }
}
