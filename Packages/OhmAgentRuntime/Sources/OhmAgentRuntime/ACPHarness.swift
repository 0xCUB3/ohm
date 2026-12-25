import Darwin
import Foundation
import OhmCore
import Synchronization

/// Transport C: Standard Agent Client Protocol (ACP) JSON-RPC 2.0 stdio subprocess adapter.
/// Supports `agy`, `antigravity-acp`, `opencode acp`, `gemini --experimental-acp`, `goose acp`,
/// or any custom ACP-compliant agent binary, attaching Ohm's `AF_UNIX` MCP server via `session/new`.
public actor ACPHarness: WarmSessionHarness {
    public nonisolated let kind: HarnessKind = .acp
    public nonisolated let offers = HarnessOffers()

    struct WarmKey: WarmSessionKey {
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

    /// The JSON-RPC line to a running agent.
    struct Connection: Sendable {
        let child: SubprocessLifecycle.PersistentChild
        var readBuffer = LineBuffer()
        var nextRPCID = 1
    }

    /// A setting a session advertises, with the values it takes.
    struct ConfigOption: Sendable, Equatable {
        let id: String?
        let category: String?
        var current: String?
        let values: [String]

        init(_ option: [String: Any]) {
            id = option["id"] as? String
            category = option["category"] as? String
            current = option["currentValue"] as? String
            let entries = option["options"] as? [[String: Any]] ?? []
            values = entries.flatMap { $0["options"] as? [[String: Any]] ?? [$0] }.compactMap { $0["value"] as? String }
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
        /// Whether the agent already has Ohm's instructions, from an earlier turn or in the session it loaded.
        var hasInstructions: Bool
        var didFallbackFromResume: Bool
        let initialModelID: String?
        var resolvedModelID: String?
        var options: [ConfigOption]
        var appliedEffortValue: String?

        var child: SubprocessLifecycle.PersistentChild { connection.child }
        var readBuffer: LineBuffer {
            get { connection.readBuffer }
            set { connection.readBuffer = newValue }
        }

        init(
            key: WarmKey, connection: Connection, sessionID: String, reply: [String: Any],
            supportsLoadSession: Bool, didLoad: Bool, didFallbackFromResume: Bool
        ) {
            self.key = key
            self.connection = connection
            self.sessionID = sessionID
            self.supportsLoadSession = supportsLoadSession
            hasInstructions = didLoad
            self.didFallbackFromResume = didFallbackFromResume
            initialModelID = ACPHarness.currentModel(in: reply)
            resolvedModelID = initialModelID
            options = ConfigOption.all(in: reply)
            appliedEffortValue = ACPHarness.effortOption(in: options)?.current?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// One turn's request, its clock, and whether Guard turned an action of it down.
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

    // MARK: - Variables

    private let executablePath: String
    private let arguments: [String]
    public nonisolated let displayName: String
    private let ohmExecutablePath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private let authMethodID: String?
    private let extraEnvironment: [String: String]
    private let strippedEnvironmentKeys: Set<String>
    /// Nil for an agent Ohm can't hold in Guard, which then only runs in Full Access.
    private let guardSetup: ACPGuard?
    var warm: WarmSessionState<WarmSession>
    public private(set) var lastSessionID: String?

    public func canResumeSession(sessionID: UUID) async -> Bool {
        warm.savedSessionIDs[sessionID] != nil
    }

    // MARK: - Initializers

    init(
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
        strippedEnvironmentKeys: Set<String> = [],
        guardSetup: ACPGuard?
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.displayName = displayName
        self.ohmExecutablePath = ohmExecutablePath
        self.ohmMCPBaseArgs = ohmMCPBaseArgs
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
        self.authMethodID = authMethodID
        self.extraEnvironment = extraEnvironment
        self.strippedEnvironmentKeys = strippedEnvironmentKeys
        self.guardSetup = guardSetup
        warm = WarmSessionState(idleTimeout: warmIdleTimeoutSeconds, spareIdleTimeout: spareWarmIdleTimeoutSeconds)
    }

    // MARK: - Actions - Lifecycle

    public func prewarm(request: HarnessRequest) async {
        guard request.persistSession, warm.streamTask == nil, canRun(request) else { return }
        let key = WarmKey(request: request)
        let resumeID = resumeID(for: request)
        await prewarm(key: key) { harness in
            guard case .success(let child) = harness.spawnAgent(for: request) else { return nil }
            await harness.countSpawn()
            let turn = TurnContext(request: request)
            let watchdog = turn.clock.startWatchdog(timeoutSeconds: min(harness.idleTimeoutSeconds, 20.0)) {
                SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
            }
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
        guardSetup != nil || request.effectivePermissionMode == .fullAccess
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        guard canRun(request) else {
            let refusal = refusal
            return AsyncStream { continuation in
                continuation.yield(.failed(message: refusal))
                continuation.finish()
            }
        }
        let key = WarmKey(request: request)
        guard let generation = await beginTurn(key: key) else { return AsyncStream { $0.finish() } }
        let agentName = displayName
        let resumeID = resumeID(for: request)
        let explicitResume = request.explicitResumeID
        let resumed = takeWarmSession(key: key) { explicitResume == nil || explicitResume == $0.sessionID }

        let child: SubprocessLifecycle.PersistentChild
        if let resumed {
            child = resumed.child
        } else {
            switch spawnAgent(for: request) {
            case .success(let spawned):
                child = spawned
                countSpawn()
            case .failure(let error):
                return AsyncStream { continuation in
                    continuation.yield(.failed(message: "posix_spawn failed for \(agentName) (\(error.status))"))
                    continuation.finish()
                }
            }
        }
        // The actor knows the PID before any blocking read, so stop() can always kill a child that hangs mid-handshake.
        let liveTurn = InterruptibleTurn(child: child)
        setTurn(liveTurn, pid: child.pid)

        return AsyncStream { continuation in
            let task = Task.detached {
                let turn = TurnContext(request: request)
                let watchdog = turn.clock.watchTurn(request, pid: child.pid, timeoutSeconds: self.idleTimeoutSeconds)
                var keepWarm = false
                defer {
                    watchdog.cancel()
                    liveTurn.settle()
                    Task { await self.clearTurn(liveTurn) }
                    if !keepWarm {
                        SubprocessLifecycle.closeAndReap(child)
                        Task { await self.clearProcess(pid: child.pid) }
                    }
                }

                do throws(CallError) {
                    var session: WarmSession
                    if let resumed {
                        session = resumed
                    } else {
                        session = try await self.prepareSession(
                            on: Connection(child: child), key: key, resumeID: resumeID, in: turn)
                    }
                    liveTurn.allowInterrupt([
                        "jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": session.sessionID],
                    ])
                    await self.record(session, for: request)
                    try await self.applyModelAndEffort(to: &session, in: turn)
                    if let resolvedModelID = session.resolvedModelID, !resolvedModelID.isEmpty {
                        continuation.yield(.modelResolved(resolvedModelID))
                    }

                    // A fresh session's first message has all its instructions, and one it loaded only those of its time.
                    if !session.hasInstructions { await self.noteTold(request) }
                    let request = await self.telling(request)
                    var promptText =
                        if session.hasInstructions {
                            request.userMessageForPersistentTurn
                        } else {
                            Self.combinedPrompt(
                                for: session.didFallbackFromResume
                                    ? request.withPrompt(request.fallbackPrompt) : request)
                        }
                    // A slash command can name another agent or run a shell of its own, so only Full Access has them.
                    if request.effectivePermissionMode != .fullAccess,
                        promptText.drop(while: \.isWhitespace).hasPrefix("/")
                    {
                        promptText = "## User Request\n\(promptText)"
                    }
                    var parts = [promptText]
                    if let command = request.commandParts {
                        // A command has to come first.
                        let instructions = session.hasInstructions ? nil : request.staticResolvedSystemInstructions
                        parts = [command.words, instructions, command.context].compactMap(\.self)
                    }
                    var updates = SessionUpdates()
                    var work = AgentWorkReader()
                    let result = try await self.call(
                        "session/prompt",
                        ["sessionId": session.sessionID, "prompt": parts.map { ["type": "text", "text": $0] }],
                        on: &session.connection, in: turn
                    ) { notification in
                        for event in updates.events(from: notification) + work.acp(notification) {
                            continuation.yield(event)
                        }
                    }
                    let wasInterrupted = liveTurn.wasInterrupted
                    await self.noteTold(request, ifHeard: !wasInterrupted)
                    if updates.finalText.isEmpty, let resultText = result["text"] as? String, !resultText.isEmpty {
                        updates.finalText = resultText
                        continuation.yield(.textDelta(resultText))
                    }
                    continuation.yield(
                        Self.outcome(
                            finalText: updates.finalText, stopReason: result["stopReason"] as? String,
                            agentName: agentName, in: turn))

                    if request.persistSession, !Task.isCancelled || wasInterrupted, session.isRunning {
                        session.hasInstructions = true
                        session.didFallbackFromResume = false
                        keepWarm = await self.park(session, evenIfCancelled: wasInterrupted)
                    }
                } catch {
                    await self.noteTold(request, ifHeard: false)
                    if !Task.isCancelled {
                        // Reap first so the stderr pipe hits EOF and the tail is complete.
                        SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                        SubprocessLifecycle.reap(pid: child.pid, blocking: true)
                        continuation.yield(
                            .failed(
                                message: turn.clock.timeoutMessage(agentName: agentName)
                                    ?? child.stderr.annotate(error.message)))
                    }
                }
                await self.clearStreamTask(generation: generation)
                continuation.finish()
            }
            self.warm.streamTask = task
        }
    }

    private static func outcome(
        finalText: String, stopReason: String?, agentName: String, in turn: TurnContext
    ) -> HarnessEvent {
        guard finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .completed(finalText: finalText)
        }
        if turn.deniedPermission {
            return .failed(
                message: turn.request.workingDirectory == nil
                    ? "\(agentName) can change files and run commands only in a folder. Choose one for this chat, then try again."
                    : "\(agentName) stopped because it wasn't allowed to change files or run a command."
            )
        }
        let reason = stopReason?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return reason.isEmpty || reason == "end_turn"
            ? .completed(finalText: finalText)
            : .failed(message: emptyResponseFailureMessage(stopReason: reason, agentName: agentName))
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
        let mode = request.effectivePermissionMode
        return SubprocessLifecycle.spawnPersistentChild(
            // The person can give an agent arguments of their own, but not this one outside Full Access.
            arguments: [executablePath]
                + arguments.filter { mode == .fullAccess || !$0.contains("dangerously-skip-permissions") },
            environment: Self.childEnvironment(
                nonce: request.mcpNonce,
                extraEnvironment: extraEnvironment.merging(guardSetup?.environment(mode) ?? [:]) { $1 },
                strippedEnvironmentKeys: strippedEnvironmentKeys),
            workingDirectory: request.spawnDirectory
        )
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
                "protocolVersion": 1,
                "clientInfo": ["name": "ohm", "version": "1.0.0"],
                "clientCapabilities": [
                    "fs": ["readTextFile": false, "writeTextFile": false], "terminal": false,
                    "session": request.asksForSuggestion ? ["promptSuggestions": [String: Any]()] : [:],
                ],
            ],
            on: &connection, in: turn
        )
        let capabilities = initResult["agentCapabilities"] as? [String: Any]
        let loadSupported = (capabilities?["loadSession"] as? Bool) == true

        let authMethod = Self.resolveAuthMethodID(
            configured: authMethodID, authMethods: Self.parseAuthMethodIDs(from: initResult),
            displayName: displayName, executablePath: executablePath)
        let hasConfiguredAuth = authMethodID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let authenticatesFirst =
            hasConfiguredAuth || Self.isAntigravityAgent(displayName: displayName, executablePath: executablePath)
        if authenticatesFirst, let authMethod {
            do throws(CallError) {
                _ = try await call("authenticate", ["methodId": authMethod], on: &connection, in: turn)
            } catch {
                throw formatted(error)
            }
        }

        let mcpServers = Self.buildMCPServersPayload(
            ohmExecutablePath: ohmExecutablePath, ohmMCPBaseArgs: ohmMCPBaseArgs,
            socketPath: request.mcpSocketPath, nonce: request.mcpNonce)
        let cwd = request.spawnDirectory.path

        if loadSupported, let resumeID {
            do throws(CallError) {
                let loaded = try await call(
                    "session/load", ["sessionId": resumeID, "cwd": cwd, "mcpServers": mcpServers],
                    on: &connection, in: turn)
                return WarmSession(
                    key: key, connection: connection, sessionID: Self.sessionID(in: loaded) ?? resumeID,
                    reply: loaded, supportsLoadSession: true, didLoad: true, didFallbackFromResume: false)
            } catch {
                if error.code == nil || Task.isCancelled { throw error }
                await forgetSession(request.sessionID)
            }
        }

        let sessionParams: [String: Any] = [
            "cwd": cwd,
            "permissionMode":
                (request.effectivePermissionMode == .fullAccess
                ? HarnessPermissionMode.fullAccess : .guardMode).rawValue,
            "mcpServers": mcpServers,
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
        } catch {
            throw formatted(error)
        }
        guard let sessionID = Self.sessionID(in: reply), !sessionID.isEmpty else {
            throw CallError(message: "\(displayName) session/new response missing sessionId")
        }
        return WarmSession(
            key: key, connection: connection, sessionID: sessionID, reply: reply,
            supportsLoadSession: loadSupported, didLoad: false, didFallbackFromResume: resumeID != nil)
    }

    /// Sets one of the session's own settings, whose answer can change what the others offer.
    /// Returns true when the agent replied with a refreshed `configOptions` list.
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

    /// Puts the session in the mode that has the agent ask, before every turn since a mode can change. An agent that
    /// won't take it doesn't run there.
    private nonisolated func applyGuard(
        to session: inout WarmSession, in turn: TurnContext
    ) async throws(CallError) {
        guard turn.request.effectivePermissionMode != .fullAccess, let mode = guardSetup?.mode else { return }
        do throws(CallError) {
            _ = try await call(
                "session/set_mode", ["sessionId": session.sessionID, "modeId": mode], on: &session.connection, in: turn)
        } catch {
            throw error.code == nil ? error : CallError(message: refusal)
        }
    }

    private nonisolated func applyModelAndEffort(
        to session: inout WarmSession, in turn: TurnContext
    ) async throws(CallError) {
        try await applyGuard(to: &session, in: turn)
        let request = turn.request
        let requested = request.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = requested == "default" ? session.initialModelID : requested
        if let model = target, !model.isEmpty, model != session.resolvedModelID {
            let refreshedOptions = try await setModel(model, on: &session, in: turn)
            session.resolvedModelID = model
            session.appliedEffortValue =
                refreshedOptions
                ? Self.effortOption(in: session.options)?.current?.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
        }
        guard let option = Self.effortOption(in: session.options), let id = option.id else { return }
        let offered = option.values.compactMap(HarnessReasoningEffort.init(rawValue:))
        let effort =
            offered.isEmpty
            ? Self.acpEffortValue(for: request.reasoningEffort)
            : request.reasoningEffort.clamped(to: offered).rawValue
        guard effort != session.appliedEffortValue else { return }
        if (try? await set(id, to: effort, on: &session, in: turn)) != nil { session.appliedEffortValue = effort }
    }

    /// Sets the model the way the session offers it, or with the older method some agents only have.
    /// Returns true when the agent replied with a refreshed `configOptions` list.
    private nonisolated func setModel(
        _ model: String, on session: inout WarmSession, in turn: TurnContext
    ) async throws(CallError) -> Bool {
        let older: [String: Any] = ["sessionId": session.sessionID, "modelId": model]
        guard let id = session.options.first(where: { $0.id == "model" || $0.category == "model" })?.id else {
            _ = try await call("session/set_model", older, on: &session.connection, in: turn)
            return false
        }
        do throws(CallError) {
            return try await set(id, to: model, on: &session, in: turn)
        } catch {
            guard error.code != nil,
                (try? await call("session/set_model", older, on: &session.connection, in: turn)) != nil
            else { throw error }
            return false
        }
    }

    // MARK: - Actions - ACP Protocol & Stream Helpers

    nonisolated func offer(
        in message: [String: Any], from _: SubprocessLifecycle.PersistentChild
    ) -> HarnessOffer? {
        guard message["method"] as? String == "session/update",
            let update = (message["params"] as? [String: Any])?["update"] as? [String: Any]
        else { return nil }
        switch update["sessionUpdate"] as? String {
        case "available_commands_update":
            return .commands(from: update["availableCommands"] as? [[String: Any]] ?? [])
        case "prompt_suggestions_update":
            // Best first. One that is more than text can't be offered in part.
            let prompts = (update["suggestions"] as? [[String: Any]] ?? []).compactMap {
                $0["prompt"] as? [[String: Any]]
            }
            let texts = prompts.map { $0.map { $0["type"] as? String == "text" ? $0["text"] as? String : nil } }
            return .suggestion(from: texts.first { !$0.contains(nil) }?.compactMap(\.self).joined())
        default: return nil
        }
    }

    static func childEnvironment(
        nonce: String?,
        extraEnvironment: [String: String] = [:],
        strippedEnvironmentKeys: Set<String> = [],
        base: [String: String]? = nil
    ) -> [String: String] {
        SubprocessLifecycle.loginEnvironment(
            base: base, nonce: nonce, extra: extraEnvironment, stripping: strippedEnvironmentKeys)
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
    private static let runtimeLocationPathKeys = ["path", "uri"]
    private static let runtimeInputPathKeys = ["path", "file_path", "filePath", "uri", "target", "target_file"]
    private static let runtimeInputContainers = ["rawInput", "arguments", "args"]
    private static let titleVerbs = [
        "fetching ", "fetched ", "fetch ", "reading ", "read ", "opening ", "opened ", "open ",
        "inspecting ", "inspected ", "inspect ", "viewing ", "viewed ", "view ", "editing ", "edited ", "edit ",
        "writing ", "wrote ", "write ", "listing ", "listed ", "list ", "running ", "ran ", "run ",
        "searching ", "searched ", "search ", "calling ", "called ", "call ",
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
        "web_search": .webSearch, "websearch": .webSearch,
        "fetch": .fetch, "web_fetch": .fetch, "webfetch": .fetch,
        "think": .reasoning, "reasoning": .reasoning, "agent": .agent, "subagent": .agent, "mcp": .mcp,
    ]
    private static let searchRawKinds: Set<String> = ["search", "code_search", "grep", "glob"]
    private static let toolNameKindHints: [(String, HarnessToolKind)] = [
        ("mcp", .mcp), ("read", .read), ("view", .read), ("edit", .edit), ("write", .edit),
        ("bash", .command), ("exec", .command), ("command", .command),
        ("web_search", .webSearch), ("web search", .webSearch),
        ("grep", .codeSearch), ("glob", .codeSearch), ("search", .codeSearch), ("fetch", .fetch),
    ]

    private static func isAuthError(_ error: CallError) -> Bool {
        if error.code == -32000 { return true }
        let lower = error.message.lowercased()
        return authErrorNeedles.contains { lower.contains($0) }
    }

    private nonisolated func formatted(_ error: CallError) -> CallError {
        guard Self.isAuthError(error) else { return error }
        return CallError(
            code: error.code, message: "Authentication required. Sign in to \(displayName) in Settings → Providers.")
    }

    private static func sessionID(in reply: [String: Any]) -> String? {
        (reply["sessionId"] as? String) ?? (reply["session_id"] as? String)
    }

    static func currentModel(in session: [String: Any]) -> String? {
        let model = ConfigOption.all(in: session).first { $0.category == "model" || $0.id == "model" }
        let candidates: [String?] = [
            model?.current,
            (session["models"] as? [String: Any])?["currentModelId"] as? String,
            session["currentModelId"] as? String,
            session["modelId"] as? String,
            session["model"] as? String,
        ]
        return candidates.lazy
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    static func effortOption(in options: [ConfigOption]) -> ConfigOption? {
        options.first { option in
            [option.id, option.category].contains { effortOptionNames.contains($0?.lowercased() ?? "") }
        }
    }

    private static func acpEffortValue(for effort: HarnessReasoningEffort) -> String {
        switch effort {
        case .off, .minimal, .low: "low"
        case .medium: "medium"
        case .high, .xhigh, .max: "high"
        }
    }

    static func combinedPrompt(for request: HarnessRequest) -> String {
        [request.resolvedSystemInstructions?.trimmingCharacters(in: .whitespacesAndNewlines), request.prompt]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n\n")
    }

    static func buildMCPServersPayload(
        ohmExecutablePath: String, ohmMCPBaseArgs: [String], socketPath: String?, nonce: String?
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
        case "max_tokens": "Reached the token limit before producing an answer."
        case "max_turn_requests": "Reached the maximum number of tool steps before producing an answer."
        case "refusal", "refused": "The request was declined."
        case "cancelled", "canceled": "\(agentName) stopped before producing an answer."
        default:
            "\(agentName) stopped before producing an answer (\(stopReason.replacingOccurrences(of: "_", with: " ")))."
        }
    }

    /// What a turn's `session/update` notifications have said so far.
    struct SessionUpdates {
        var finalText = ""
        private var toolNames: [String: String] = [:]
        private var toolKinds: [String: HarnessToolKind] = [:]
        private(set) var suppressedToolCallIDs: Set<String> = []
        private var ohmMCPCallIDs: Set<String> = []

        private mutating func clearCall(_ id: String) {
            toolNames.removeValue(forKey: id)
            toolKinds.removeValue(forKey: id)
            ohmMCPCallIDs.remove(id)
        }

        private mutating func detailEvent(
            for update: [String: Any], callID: String, name: String,
            cachedKind: HarnessToolKind?, cacheResult: Bool, skipIfScrubbed: Bool
        ) -> HarnessEvent? {
            let detail = ACPHarness.toolDetail(from: update, name: name, cachedKind: cachedKind)
            if cacheResult, detail.kind != .other { toolKinds[callID] = detail.kind }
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

            case "tool_call", "tool_call_update":
                let isStart = kind == "tool_call"
                let callID =
                    (update["toolCallId"] as? String) ?? (update["callId"] as? String)
                    ?? (update["id"] as? String) ?? (isStart ? UUID().uuidString : "")
                let status = ((update["status"] as? String) ?? "").lowercased()
                let isTerminal = status == "completed" || status == "failed"
                let rawKind = ((update["kind"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let unwrappedMCP = ACPHarness.unwrapMCPToolCall(from: update)
                let rawInputDict = (update["rawInput"] as? [String: Any]) ?? (update["arguments"] as? [String: Any])
                let explicitServer = ACPHarness.mcpServerName(in: rawInputDict) ?? ACPHarness.mcpServerName(in: update)
                let isFrameOhmMCP =
                    (unwrappedMCP.map { HarnessToolKind.isOhmToolName($0.toolName, server: $0.server) } ?? false)
                    || explicitServer == "ohm"
                let isKnownOhmMCP = !callID.isEmpty && ohmMCPCallIDs.contains(callID)
                let isOhmMCP = isFrameOhmMCP || isKnownOhmMCP
                let isAnyMCP = unwrappedMCP != nil || explicitServer != nil || rawKind == "mcp" || isKnownOhmMCP

                if isStart {
                    if !isOhmMCP, ACPHarness.isInternalAgentRuntimeCall(update, rawKind: rawKind) {
                        if !callID.isEmpty { suppressedToolCallIDs.insert(callID) }
                        return []
                    }
                    if isFrameOhmMCP, !callID.isEmpty { ohmMCPCallIDs.insert(callID) }
                } else if !callID.isEmpty, suppressedToolCallIDs.contains(callID) {
                    if isTerminal {
                        suppressedToolCallIDs.remove(callID)
                        clearCall(callID)
                    }
                    return []
                } else if !(!callID.isEmpty && toolNames[callID] != nil), !isOhmMCP,
                    ACPHarness.isInternalAgentRuntimeCall(update, rawKind: rawKind)
                {
                    if !isTerminal, !callID.isEmpty {
                        suppressedToolCallIDs.insert(callID)
                        toolNames.removeValue(forKey: callID)
                        toolKinds.removeValue(forKey: callID)
                    }
                    return []
                }

                let useKindAsName = !isAnyMCP && ACPHarness.exactLabelACPKinds.contains(rawKind)
                let fallbackName =
                    (update["title"] as? String) ?? (update["name"] as? String) ?? (update["tool"] as? String)
                    ?? (!isAnyMCP && !rawKind.isEmpty ? rawKind : "tool")
                let rawName =
                    unwrappedMCP?.toolName
                    ?? (isStart
                        ? (useKindAsName ? rawKind : fallbackName)
                        : (toolNames[callID] ?? (useKindAsName ? rawKind : fallbackName)))
                let isNonOhmMCP =
                    unwrappedMCP.map { !HarnessToolKind.isOhmToolName($0.toolName, server: $0.server) } ?? false
                let sanitizedRawName =
                    (!isAnyMCP && HarnessToolKind.isAgentRuntimePath(rawName))
                    ? (!rawKind.isEmpty ? rawKind : "tool") : rawName
                let name = isNonOhmMCP ? sanitizedRawName : HarnessToolKind.canonicalOhmToolName(sanitizedRawName)
                let hasDetailFields =
                    unwrappedMCP != nil || update["kind"] != nil
                    || (update["locations"] as? [[String: Any]])?.isEmpty == false
                    || update["rawInput"] != nil || update["args"] != nil || update["arguments"] != nil

                if isStart {
                    toolNames[callID] = name
                    var out: [HarnessEvent] = [.toolCallStarted(name: name, callID: callID)]
                    if hasDetailFields,
                        let ev = detailEvent(
                            for: update, callID: callID, name: name, cachedKind: toolKinds[callID],
                            cacheResult: true, skipIfScrubbed: false)
                    {
                        out.append(ev)
                    }
                    return out
                }
                if isTerminal {
                    let cachedKind = toolKinds[callID]
                    clearCall(callID)
                    let isError = status == "failed"
                    var out: [HarnessEvent] = [
                        .toolCallFinished(
                            name: name, callID: callID, isError: isError,
                            failure: isError ? HarnessEvent.failureText(update["content"] ?? update["rawOutput"]) : nil)
                    ]
                    if hasDetailFields,
                        let ev = detailEvent(
                            for: update, callID: callID, name: name, cachedKind: cachedKind,
                            cacheResult: false, skipIfScrubbed: true)
                    {
                        out.append(ev)
                    }
                    return out
                }
                if hasDetailFields, !callID.isEmpty,
                    let ev = detailEvent(
                        for: update, callID: callID, name: name, cachedKind: toolKinds[callID],
                        cacheResult: true, skipIfScrubbed: true)
                {
                    return [ev]
                }
                return []

            default:
                return []
            }
        }
    }

    private static func isReadOnlyOperation(_ update: [String: Any], rawKind: String) -> Bool {
        if readOnlyACPKinds.contains(rawKind) { return true }
        guard rawKind.isEmpty,
            let title = (update["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            !title.isEmpty
        else { return false }
        return readTitlePrefixes.contains { prefix in
            title == prefix || [" ", "_", "-", "("].contains { title.hasPrefix(prefix + $0) }
        }
    }

    private static func containsRuntimePath(_ dict: [String: Any]?, keys: [String]) -> Bool {
        guard let dict else { return false }
        return keys.contains { (dict[$0] as? String).map(HarnessToolKind.isAgentRuntimePath) == true }
    }

    private static func isInternalAgentRuntimeCall(_ update: [String: Any], rawKind: String) -> Bool {
        guard isReadOnlyOperation(update, rawKind: rawKind) else { return false }
        if (update["locations"] as? [[String: Any]])?.contains(where: {
            containsRuntimePath($0, keys: runtimeLocationPathKeys)
        }) == true {
            return true
        }
        for key in runtimeInputContainers {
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

    private static func stripBackticks(_ s: String) -> String {
        var r = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while r.hasPrefix("`") { r = String(r.dropFirst()) }
        while r.hasSuffix("`") { r = String(r.dropLast()) }
        return r.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleanACPTitle(_ rawTitle: String, rawKind: String) -> String? {
        var title = stripBackticks(rawTitle)
        guard !title.isEmpty, title.lowercased() != rawKind else { return nil }
        for prefixes in [titleVerbs, titleNouns] {
            if let prefix = prefixes.first(where: { title.lowercased().hasPrefix($0) }) {
                let remainder = stripBackticks(String(title.dropFirst(prefix.count)))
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
        from update: [String: Any], name: String, cachedKind: HarnessToolKind? = nil
    ) -> (kind: HarnessToolKind, target: String?, count: Int?, didScrubRuntimePath: Bool) {
        if let mcp = unwrapMCPToolCall(from: update) {
            let mappedKind = HarnessToolKind.ohmToolKind(for: mcp.toolName, server: mcp.server) ?? .mcp
            let extracted = HarnessToolKind.extractTarget(from: mcp.arguments, keys: mcpTargetKeys)
            let scrubbed = scrubDetailTarget(extracted.target)
            return (mappedKind, scrubbed.target, scrubbed.didScrub ? nil : extracted.count, scrubbed.didScrub)
        }

        let rawKind = ((update["kind"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = name.lowercased()
        let locations = update["locations"] as? [[String: Any]]
        let multiCount = (locations?.count ?? 0) > 1 ? locations?.count : nil
        let locationPath = locations?.compactMap {
            ($0["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty }
        let rawInput = (update["rawInput"] as? [String: Any]) ?? (update["arguments"] as? [String: Any])

        let explicitServer = mcpServerName(in: rawInput) ?? mcpServerName(in: update)
        if let ohmKind = HarnessToolKind.ohmToolKind(for: name, server: explicitServer) {
            let target = locationPath ?? HarnessToolKind.extractTarget(from: rawInput, keys: ohmTargetKeys).target
            let scrubbed = scrubDetailTarget(target)
            return (ohmKind, scrubbed.target, scrubbed.didScrub ? nil : multiCount, scrubbed.didScrub)
        }

        let mappedKind: HarnessToolKind =
            searchRawKinds.contains(rawKind)
            ? (lowerName.contains("web") ? .webSearch : .codeSearch)
            : rawKindMap[rawKind]
                ?? (cachedKind.flatMap { $0 != .other ? $0 : nil })
                ?? toolNameKindHints.first { lowerName.contains($0.0) }?.1
                ?? .other

        let cleanedTitle = (update["title"] as? String).flatMap { cleanACPTitle($0, rawKind: rawKind) }
        let rawTarget: String? =
            if mappedKind == .command {
                (HarnessToolKind.extractTarget(from: rawInput, keys: ["command", "cmd"]).target ?? cleanedTitle)
                    .flatMap(HarnessToolKind.firstProgramToken)
            } else {
                locationPath ?? HarnessToolKind.extractTarget(from: rawInput, keys: defaultTargetKeys).target
                    ?? cleanedTitle
            }
        let scrubbed = scrubDetailTarget(rawTarget)
        let titleWasScrubbed =
            rawTarget == nil && (update["title"] as? String).map(HarnessToolKind.isAgentRuntimePath) == true
        let didScrub = scrubbed.didScrub || titleWasScrubbed
        return (mappedKind, scrubbed.target, didScrub ? nil : multiCount, didScrub)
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
    private nonisolated func call(
        _ method: String,
        _ params: [String: Any],
        on connection: inout Connection,
        in turn: TurnContext,
        onNotification: ([String: Any]) -> Void = { _ in }
    ) async throws(CallError) -> [String: Any] {
        let id = connection.nextRPCID
        connection.nextRPCID += 1
        let child = connection.child
        guard
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "id": id, "method": method, "params": params], to: child.inWriteFD)
        else {
            throw CallError(message: "\(displayName) failed writing \(method) request")
        }
        while !Task.isCancelled {
            guard let line = connection.readBuffer.next(from: child.outReadFD, clock: turn.clock) else {
                if connection.readBuffer.didExceedLimit {
                    throw CallError(
                        message: "\(displayName) output line exceeded \(LineBuffer.maxIncompleteLineBytes) bytes")
                }
                break
            }
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let requestMethod = obj["method"] as? String {
                if let requestID = obj["id"] {
                    let request = turn.request
                    let reply = await Self.reply(
                        toAgentRequest: requestMethod, id: requestID, params: obj["params"],
                        for: request, clock: turn.clock)
                    if reply.deniedPermission { turn.deniedPermission = true }
                    _ = SubprocessLifecycle.writeJSONLine(reply.payload, to: child.inWriteFD)
                } else if !hears(obj, from: child, in: turn.request.effectivePermissionMode) {
                    onNotification(obj)
                }
            } else if Self.matchesRPCID(obj["id"], expected: id) {
                if let err = obj["error"] as? [String: Any] {
                    throw CallError(
                        code: err["code"] as? Int, message: (err["message"] as? String) ?? "ACP JSON-RPC error")
                }
                return (obj["result"] as? [String: Any]) ?? [:]
            }
        }
        throw CallError(message: "\(displayName) exited before \(method) response")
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

    /// Answers a request the agent sends Ohm. Guard asks the person about a permission it doesn't give by itself.
    static func reply(
        toAgentRequest method: String, id: Any, params: Any?,
        for request: HarnessRequest, clock: ActivityClock = ActivityClock()
    ) async -> (payload: [String: Any], deniedPermission: Bool) {
        guard method == "session/request_permission" else {
            return (OhmMCPProtocol.error(id: id, code: -32601, message: "Method not found: \(method)"), false)
        }
        let params = params as? [String: Any]
        let options = (params?["options"] as? [[String: Any]]) ?? []
        let toolCall = params?["toolCall"] as? [String: Any]
        let kind = (toolCall?["kind"] as? String)?.lowercased() ?? ""

        var allow =
            request.effectivePermissionMode == .fullAccess || guardAllowedPermissionKinds.contains(kind)
            || isOhmMCPToolCall(toolCall, hasOhmMCP: request.hasOhmMCP)
        var wasPrompted = false
        if !allow {
            wasPrompted = true
            allow = await request.allows(makeApprovalRequest(toolCall: toolCall, kind: kind), clock: clock)
        }
        return permissionOutcomeReply(id: id, options: options, allow: allow, wasPrompted: wasPrompted)
    }

    private static func permissionOutcomeReply(
        id: Any, options: [[String: Any]], allow: Bool, wasPrompted: Bool
    ) -> (payload: [String: Any], deniedPermission: Bool) {
        let answer = allow ? "allow" : "reject"
        // The person answered this one call, so nothing they said lasts.
        let preferred = wasPrompted ? ["\(answer)_once"] : ["\(answer)_once", "\(answer)_always"]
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
        if let array = value as? [Any] { return array.map(sanitizeJSONValue) }
        return value
    }

    private static func extractRealOperation(from rawInput: Any?) -> (summary: String, detail: String)? {
        if let string = rawInput as? String { return CodexHarness.sanitizedNonEmpty(string).map { ($0, $0) } }
        let fields = rawInput as? [String: Any]
        guard let rawInput, fields?.isEmpty == false || (rawInput as? [Any])?.isEmpty == false else { return nil }
        let primary = ["command", "cmd", "script", "path", "filePath", "url", "code"].lazy.compactMap { key in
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
            [toolCall["toolName"] as? String, toolCall["name"] as? String]
            .compactMap(CodexHarness.sanitizedNonEmpty).first
            ?? CodexHarness.sanitizedNonEmpty(kind) ?? "tool"
        return AgentApprovalRequest(
            toolName: String(rawToolName.prefix(64)), domain: "",
            actionSummary: ApprovalTextSanitizer.bounded(operation.summary, limit: 180),
            reversibility: .irreversible,
            detail: ApprovalTextSanitizer.bounded(operation.detail, limit: 16_000), kind: .command)
    }
}
