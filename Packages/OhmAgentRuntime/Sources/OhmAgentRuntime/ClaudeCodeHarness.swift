import Darwin
import Foundation
import Synchronization

/// Transport A: Claude Code (`2.1.x`) NDJSON streaming subprocess adapter.
/// Spawns `claude` in its own process group (`POSIX_SPAWN_SETPGROUP`), passes `--mcp-config`
/// pointing to `ohm mcp` when browser tools are enabled, and supports `stop()` + warm-session idle hibernation.
public actor ClaudeCodeHarness: WarmSessionHarness {
    public nonisolated let kind: HarnessKind = .claudeCode
    public nonisolated let offers = HarnessOffers()

    struct WarmKey: WarmSessionKey {
        let sessionID: UUID?
        let permissionMode: HarnessPermissionMode
        let workingDirPath: String
        let mcpSocketPath: String?
        let mcpNonce: String?
        let model: String?
        let reasoningEffort: HarnessReasoningEffort
        let fastMode: Bool
        let systemPrompt: String

        init(request: HarnessRequest) {
            self.sessionID = request.persistSession ? request.sessionID : nil
            self.permissionMode = request.effectivePermissionMode
            self.workingDirPath = request.spawnDirectory.path
            self.mcpSocketPath = request.mcpSocketPath
            self.mcpNonce = request.mcpNonce
            self.model = request.model
            self.reasoningEffort = request.reasoningEffort
            self.fastMode = request.fastMode
            self.systemPrompt = request.staticResolvedSystemInstructions ?? ""
        }
    }

    struct WarmSession: WarmAgentSession {
        let key: WarmKey
        let child: SubprocessLifecycle.PersistentChild
        let configDirectory: URL?
        var readBuffer = LineBuffer()
    }

    // MARK: - Static Variables

    private static let recognizedSessionEventTypes: Set<String> = [
        "system", "assistant", "user", "result", "stream_event",
    ]
    /// Claude Code's own tools that change files or run something.
    private static let changingTools = ["Edit", "Write", "NotebookEdit", "Bash"]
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
    private let extraEnvironment: [String: String]
    var warm: WarmSessionState<WarmSession>
    /// The session a later run can go on with, once Claude Code has saved one.
    public private(set) var lastSessionID: String?

    public func canResumeSession(sessionID: UUID) async -> Bool {
        warm.savedSessionIDs[sessionID] != nil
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
        self.extraEnvironment = extraEnvironment
        warm = WarmSessionState(idleTimeout: warmIdleTimeoutSeconds, spareIdleTimeout: spareWarmIdleTimeoutSeconds)
    }

    // MARK: - Actions - Lifecycle

    public func prewarm(request: HarnessRequest) async {
        guard request.persistSession, warm.streamTask == nil else { return }
        let key = WarmKey(request: request)
        let resumeID = resumeID(for: request)
        await prewarm(key: key) { harness in
            guard let session = try? harness.spawnSession(for: request, key: key, resumeID: resumeID) else {
                return nil
            }
            await harness.countSpawn()
            if resumeID == nil { await harness.noteTold(request) }
            return session
        }
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        let key = WarmKey(request: request)
        let explicitResume = request.explicitResumeID
        let current = warm.savedSessionIDs[request.sessionID] ?? request.sessionID.uuidString
        let canResumeWarm = explicitResume == nil || explicitResume == current
        guard let generation = await beginTurn(key: key, usesPrewarm: canResumeWarm) else {
            return AsyncStream { $0.finish() }
        }
        let resumed = takeWarmSession(key: key) { _ in canResumeWarm }
        let resumeID = resumeID(for: request)

        return AsyncStream { continuation in
            let task = Task.detached { [weak self] in
                guard let self else {
                    resumed?.end()
                    continuation.finish()
                    return
                }
                do {
                    if request.persistSession,
                        try await self.runPersistentTurn(
                            request, key: key, resumed: resumed, resumeID: resumeID, generation: generation,
                            continuation: continuation)
                    {
                        return
                    }
                    try await self.runOneShotTurn(request, generation: generation, continuation: continuation)
                } catch {
                    let reason =
                        (error as? SubprocessLifecycle.SpawnError).map {
                            "posix_spawn failed for claude (\($0.status))"
                        } ?? "Failed to configure Claude MCP access: \(error.localizedDescription)"
                    await self.finishTurn(generation: generation, with: .failed(message: reason), on: continuation)
                }
            }
            self.warm.streamTask = task
        }
    }

    /// Runs the turn in a process that stays for the next one, `resumed` or a new one. Answers false when that
    /// process can't take the turn, so it runs by itself instead.
    private nonisolated func runPersistentTurn(
        _ original: HarnessRequest, key: WarmKey, resumed: WarmSession?, resumeID savedResumeID: String?,
        generation: Int, continuation: AsyncStream<HarnessEvent>.Continuation
    ) async throws -> Bool {
        var request = original
        var resumeID = savedResumeID
        var candidate = resumed
        if candidate == nil { candidate = try await startSession(for: request, key: key, resumeID: resumeID) }

        while var session = candidate {
            candidate = nil
            let pid = session.child.pid
            let told = await telling(request)
            let message: [String: Any] = [
                "type": "user", "message": ["role": "user", "content": Self.content(of: told)],
            ]
            guard SubprocessLifecycle.writeJSONLine(message, to: session.child.inWriteFD) else {
                session.end()
                await clearProcess(pid: pid)
                return false
            }
            let turn = InterruptibleTurn(child: session.child)
            turn.allowInterrupt([
                "type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"],
            ])
            await setTurn(turn, pid: pid)
            var output = TurnOutput()
            var sawResult = false
            var isSaved = false
            let clock = ActivityClock()
            let watchdog = clock.watchTurn(request, pid: pid, timeoutSeconds: idleTimeoutSeconds)
            while !Task.isCancelled, let line = session.readBuffer.next(from: session.child.outReadFD, clock: clock) {
                if await answersQuestion(in: line, from: session.child, for: request, clock: clock) { continue }
                if !isSaved, Self.isRecognizedSessionEvent(line: line) {
                    isSaved = true
                    await markSessionSaved(request.sessionID)
                }
                sawResult = Self.processLine(line, output: &output, continuation: continuation) {
                    hears($0, from: session.child, in: key.permissionMode)
                }
                if sawResult || output.failure != nil { break }
            }
            watchdog.cancel()
            let wasInterrupted = turn.wasInterrupted
            turn.settle()

            if resumeID != nil, !wasInterrupted, !Task.isCancelled, !output.sawOutput,
                let reason = output.failure ?? output.rawTail
                    ?? (sawResult ? nil : session.child.stderr.annotate("claude exited without a result")),
                Self.isResumeNotFoundError(reason)
            {
                resumeID = nil
                request = original.withPrompt(original.fallbackPrompt)
                await forgetSession(request.sessionID)
                session.end()
                await clearTurn(turn)
                await clearProcess(pid: pid)
                candidate = try await startSession(for: request, key: key, resumeID: "")
                if candidate == nil {
                    await finishTurn(
                        generation: generation, with: .failed(message: Self.formatErrorMessage(reason)),
                        on: continuation)
                    return true
                }
                continue
            }

            await clearTurn(turn)
            await noteTold(request, ifHeard: sawResult && output.failure == nil)
            let canPark = sawResult && (output.failure == nil || wasInterrupted) && !Task.isCancelled
            if canPark, !isSaved { await markSessionSaved(request.sessionID) }
            if let name = output.nextSessionID { await markSessionSaved(request.sessionID, as: name) }
            let isParked = if canPark, session.isRunning { await park(session) } else { false }
            if !isParked {
                session.end()
                await clearProcess(pid: pid)
            }
            let outcome = Self.outcome(
                of: output, sawResult: sawResult, overflowed: session.readBuffer.didExceedLimit, clock: clock,
                stderr: session.child.stderr)
            if case .failed(let message) = outcome, message.localizedCaseInsensitiveContains("already in use") {
                await markSessionSaved(request.sessionID)
            }
            await finishTurn(generation: generation, with: outcome, on: continuation)
            return true
        }
        return false
    }

    /// Runs the turn in a process that ends with it.
    private nonisolated func runOneShotTurn(
        _ request: HarnessRequest, generation: Int, continuation: AsyncStream<HarnessEvent>.Continuation
    ) async throws {
        let (configDirectory, mcpConfigPath) = try Self.makeMCPConfig(
            ohmPath: ohmBinaryPath, baseMCPArgs: ohmMCPBaseArgs, request: request)
        await setTurnConfigDirectory(configDirectory)
        let (pid, handle) = try SubprocessLifecycle.spawnJSONLChild(
            arguments: Self.buildArguments(
                executablePath: executablePath, request: request, mcpConfigPath: mcpConfigPath,
                inputFormatStreamJSON: false),
            environment: Self.environment(for: request, extraEnvironment: extraEnvironment),
            workingDirectory: request.spawnDirectory
        ).get()
        await recordSpawn(pid: pid)

        var output = TurnOutput()
        let clock = ActivityClock()
        let watchdog = clock.watchTurn(request, pid: pid, timeoutSeconds: idleTimeoutSeconds)
        var overflowed = false
        let sawResult = SubprocessLifecycle.pumpLines(
            from: handle, clock: clock, onOverflow: { _ in overflowed = true },
            onLine: { Self.processLine($0, output: &output, continuation: continuation) })
        watchdog.cancel()
        if !Task.isCancelled {
            continuation.yield(
                Self.outcome(of: output, sawResult: sawResult, overflowed: overflowed, clock: clock, stderr: nil))
        }
        continuation.finish()
        if sawResult && !Task.isCancelled {
            SubprocessLifecycle.reapAfterGrace(pid: pid)
        } else {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid)
        }
        await clearProcess(pid: pid)
        await clearStreamTask(generation: generation)
    }

    /// Answers Claude Code when `line` asks whether it may use a tool of its own.
    private nonisolated func answersQuestion(
        in line: Data, from child: SubprocessLifecycle.PersistentChild, for request: HarnessRequest,
        clock: ActivityClock
    ) async -> Bool {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
            message["type"] as? String == "control_request", let id = message["request_id"] as? String,
            let question = message["request"] as? [String: Any], question["subtype"] as? String == "can_use_tool"
        else { return false }
        let input = question["input"] as? [String: Any] ?? [:]
        let approval = (question["tool_name"] as? String).map { tool in
            AgentApprovalRequest.ofOwnTool(
                tool, command: input["command"] as? String,
                path: (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String,
                isReading: ["Read", "Glob", "Grep"].contains(tool),
                detail: ["old_string", "new_string", "new_source", "content"].compactMap { input[$0] as? String })
        }
        let answer: [String: Any] =
            await request.allows(approval, clock: clock)
            ? ["behavior": "allow", "updatedInput": input]
            : ["behavior": "deny", "message": "The user didn't allow this. Don't try it another way."]
        _ = SubprocessLifecycle.writeJSONLine(
            [
                "type": "control_response",
                "response": ["subtype": "success", "request_id": id, "response": answer],
            ], to: child.inWriteFD)
        return true
    }

    private static func outcome(
        of output: TurnOutput, sawResult: Bool, overflowed: Bool, clock: ActivityClock, stderr: StderrTail?
    ) -> HarnessEvent {
        if let failure = output.failure { return .failed(message: failure) }
        if overflowed {
            return .failed(message: "claude output line exceeded \(LineBuffer.maxIncompleteLineBytes) bytes")
        }
        if sawResult { return .completed(finalText: output.finalText) }
        if let timeout = clock.timeoutMessage(agentName: "Claude Code") { return .failed(message: timeout) }
        let reason = "claude exited without a result"
        return .failed(message: formatErrorMessage(output.rawTail ?? stderr?.annotate(reason) ?? reason))
    }

    /// Notes that Claude Code keeps the session, which has the name Ohm gave it until a `/clear` starts another.
    private func markSessionSaved(_ id: UUID, as name: String? = nil) {
        let name = name ?? warm.savedSessionIDs[id] ?? id.uuidString
        warm.savedSessionIDs[id] = name
        lastSessionID = name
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

    private nonisolated func startSession(
        for request: HarnessRequest, key: WarmKey, resumeID: String?
    ) async throws -> WarmSession? {
        guard let session = try spawnSession(for: request, key: key, resumeID: resumeID) else { return nil }
        await recordSpawn(pid: session.child.pid)
        // Claude Code goes on in a saved session with the instructions it first had.
        if (resumeID ?? "").isEmpty { await noteTold(request) }
        return session
    }

    /// Starts a process that takes turns on its stdin, or answers nil when it doesn't start.
    private nonisolated func spawnSession(
        for request: HarnessRequest, key: WarmKey, resumeID: String?
    ) throws -> WarmSession? {
        let (configDirectory, mcpConfigPath) = try Self.makeMCPConfig(
            ohmPath: ohmBinaryPath, baseMCPArgs: ohmMCPBaseArgs, request: request)
        let spawned = SubprocessLifecycle.spawnPersistentChild(
            arguments: Self.buildArguments(
                executablePath: executablePath, request: request, mcpConfigPath: mcpConfigPath,
                inputFormatStreamJSON: true, overrideResumeID: resumeID),
            environment: Self.environment(for: request, extraEnvironment: extraEnvironment),
            workingDirectory: request.spawnDirectory)
        guard case .success(let child) = spawned else {
            if let configDirectory { SubprocessLifecycle.removePrivateTempDir(configDirectory) }
            return nil
        }
        // Its answer lists Claude Code's commands. Claude Code itself keeps to the person's setting for suggestions.
        _ = SubprocessLifecycle.writeJSONLine(
            [
                "type": "control_request", "request_id": "offers",
                "request": ["subtype": "initialize", "promptSuggestions": request.asksForSuggestion],
            ], to: child.inWriteFD)
        return WarmSession(key: key, child: child, configDirectory: configDirectory)
    }

    /// Claude Code runs a command only when it is all of the message's last part.
    static func content(of request: HarnessRequest) -> Any {
        guard let command = request.commandParts else { return request.userMessageForPersistentTurn }
        return [command.context, command.words].compactMap { $0.map { ["type": "text", "text": $0] } }
    }

    nonisolated func offer(
        in message: [String: Any], from _: SubprocessLifecycle.PersistentChild
    ) -> HarnessOffer? {
        switch (message["type"] as? String, message["subtype"] as? String) {
        case ("prompt_suggestion", _): return .suggestion(from: message["suggestion"] as? String)
        case ("system", "commands_changed"): return .commands(from: message["commands"] as? [[String: Any]] ?? [])
        case ("control_response", _):
            let answer = (message["response"] as? [String: Any])?["response"] as? [String: Any]
            return (answer?["commands"] as? [[String: Any]]).map(HarnessOffer.commands(from:))
        default: return nil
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

    /// Reads one line of output, handing on what it says. Answers whether it ends the turn.
    private static func processLine(
        _ line: Data,
        output: inout TurnOutput,
        continuation: AsyncStream<HarnessEvent>.Continuation,
        hears: ([String: Any]) -> Bool = { _ in false }
    ) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            let raw = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { output.rawTail = raw }
            return false
        }
        if hears(obj) { return false }
        for event in output.events(from: obj) + output.work.claude(obj) {
            switch event {
            case .modelResolved(let id):
                if output.resolvedModel != id {
                    output.resolvedModel = id
                    continuation.yield(event)
                }
            case .failed(let message):
                if output.failure == nil { output.failure = message }
            default:
                switch event {
                case .textDelta, .reasoningDelta, .toolCallStarted: output.sawOutput = true
                default: break
                }
                continuation.yield(event)
            }
        }
        return (obj["type"] as? String) == "result"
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
            "--settings", settings(for: request),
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
        let instructions =
            inputFormatStreamJSON ? request.staticResolvedSystemInstructions : request.resolvedSystemInstructions
        if let instructions, !instructions.isEmpty {
            args.append(contentsOf: [
                request.usesLeanProfile ? "--system-prompt" : "--append-system-prompt", instructions,
            ])
        }
        if let mcpConfigPath, !mcpConfigPath.isEmpty {
            args.append(contentsOf: ["--mcp-config", mcpConfigPath, "--strict-mcp-config"])
        }
        let mode = request.effectivePermissionMode
        if mode == .fullAccess {
            args.append(contentsOf: ["--permission-mode", "bypassPermissions"])
            if let cwd = request.workingDirectory, !cwd.path.isEmpty {
                args.append(contentsOf: ["--add-dir", cwd.path])
            }
        } else {
            // Only a process that takes turns on its stdin can ask there.
            let asks = mode == .askInFolder && inputFormatStreamJSON
            let tools = mode == .guardMode ? [] : ["Read", "Glob", "Grep"] + (asks ? changingTools : [])
            if hasMCP { args.append(contentsOf: ["--allowedTools", "mcp__ohm__*"]) }
            args.append(contentsOf: ["--tools", tools.joined(separator: ","), "--disable-slash-commands"])
            if !hasMCP { args.append("--strict-mcp-config") }
            if mode != .guardMode { args.append(contentsOf: ["--permission-mode", "default"]) }
            if asks { args.append(contentsOf: ["--permission-prompt-tool", "stdio"]) }
        }
        if !request.persistSession && request.resumeSessionID == nil {
            args.append("--no-session-persistence")
        }
        if !inputFormatStreamJSON {
            args.append(contentsOf: ["--", request.prompt])
        }
        return args
    }

    /// The settings Ohm starts Claude Code with. In a folder, asking outranks any rule that would let a change through,
    /// and no hook runs what nobody was asked about.
    private static func settings(for request: HarnessRequest) -> String {
        var settings: [String: Any] = ["fastMode": request.fastMode, "showThinkingSummaries": true]
        // Its own instructions have these, and more of them than Claude Code reads.
        if let files = request.folderInstructions?.ruleFiles, !files.isEmpty { settings["claudeMdExcludes"] = files }
        if [.readFolder, .askInFolder].contains(request.effectivePermissionMode) {
            settings["disableAllHooks"] = true
            settings["permissions"] = ["ask": changingTools]
        }
        return OhmJSON.string(settings)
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
        let decoder = JSONDecoder()
        let models = output.split(whereSeparator: \.isNewline).lazy.compactMap {
            try? decoder.decode(Answer.self, from: Data($0.utf8)).response?.response?.models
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

    /// What a turn has printed so far.
    struct TurnOutput {
        var finalText = ""
        fileprivate var work = AgentWorkReader()
        fileprivate var sawOutput = false
        fileprivate var resolvedModel: String?
        fileprivate var failure: String?
        private var wasCleared = false
        /// The session Claude Code went on in after it cleared this one.
        fileprivate var nextSessionID: String?
        /// The last line that wasn't JSON, which says why Claude Code stopped.
        fileprivate var rawTail: String?
        private var toolNames: [String: String] = [:]
        private var suppressedToolUseIDs: Set<String> = []
        private var sawThinkingDelta = false
        /// Whether a thought came before, which the next one starts a paragraph after.
        private var hasThought = false

        mutating func events(from obj: [String: Any]) -> [HarnessEvent] {
            let type = (obj["type"] as? String) ?? ""

            if type == "system",
                (obj["subtype"] as? String) == "init",
                let modelID = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !modelID.isEmpty
            {
                return [.modelResolved(modelID)]
            }

            if type == "system", obj["subtype"] as? String == "compact_boundary" {
                let id = obj["uuid"] as? String ?? UUID().uuidString
                return [
                    .toolCallStarted(name: "compact", callID: id),
                    .toolCallFinished(name: "compact", callID: id, isError: false),
                ]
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
                    let starts = hasThought && !sawThinkingDelta
                    (sawThinkingDelta, hasThought) = (true, true)
                    return [.reasoningDelta(starts ? "\n\n" + thinking : thinking)]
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
                    guard (item["type"] as? String) == "tool_use", let name = item["name"] as? String else {
                        return nil
                    }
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
                        let detail = ClaudeCodeHarness.toolDetail(name: call.canonicalName, input: call.input)
                        out.append(
                            .toolCallDetail(
                                callID: call.id, kind: detail.kind, target: detail.target, count: detail.count,
                                intent: HarnessToolKind.intent(in: call.input)))
                    }
                    if let resolvedModel, !resolvedModel.isEmpty { out.append(.modelResolved(resolvedModel)) }
                    return out
                }
                let text = content.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
                    .joined()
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

            if type == "conversation_reset" { wasCleared = true }

            if type == "result" {
                if wasCleared { nextSessionID = obj["session_id"] as? String }
                var events: [HarnessEvent] = []
                let resultText = obj["result"] as? String ?? ""
                let isError = (obj["is_error"] as? Bool) == true
                if !isError, !resultText.isEmpty {
                    if finalText.isEmpty { events.append(.textDelta(resultText)) }
                    finalText = resultText
                }
                if let costUSD = obj["total_cost_usd"] as? Double {
                    let usage = obj["usage"] as? [String: Any]
                    let inputTokens = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                        .reduce(0) { $0 + ((usage?[$1] as? Int) ?? 0) }
                    events.append(
                        .usage(
                            inputTokens: inputTokens, outputTokens: (usage?["output_tokens"] as? Int) ?? 0,
                            costMicros: Int64((costUSD * 1_000_000.0).rounded())))
                }
                if isError {
                    let errors = (obj["errors"] as? [String] ?? []).joined(separator: "; ")
                    let fallback = ClaudeCodeHarness.resultErrorFallback(subtype: obj["subtype"] as? String)
                    let raw = [resultText, errors].first { !$0.isEmpty } ?? fallback
                    events.append(.failed(message: ClaudeCodeHarness.formatErrorMessage(raw)))
                }
                return events
            }

            if type == "error", let msg = (obj["error"] as? [String: Any])?["message"] as? String {
                return [.failed(message: ClaudeCodeHarness.formatErrorMessage(msg))]
            }
            return []
        }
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
        let lower = name.lowercased()
        if let mcpKind = HarnessToolKind.ohmToolKind(for: name) ?? (lower.hasPrefix("mcp__") ? .mcp : nil) {
            let extracted = HarnessToolKind.extractTarget(
                from: input, keys: ["url", "urls", "file_path", "path", "query", "selector"])
            return (mcpKind, extracted.target, extracted.count)
        }
        switch lower {
        case "read", "view", "read_file", "view_file", "view_image":
            return (
                .read,
                HarnessToolKind.extractTarget(
                    from: input, keys: ["file_path", "path", "Path", "AbsolutePath", "target_file", "filePath"]
                ).target,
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
