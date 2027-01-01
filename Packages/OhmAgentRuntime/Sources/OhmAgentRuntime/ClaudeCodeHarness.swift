import Darwin
import Foundation
import OhmCore
import Synchronization

/// Transport A: Claude Code (`2.1.x`) NDJSON streaming subprocess adapter.
/// Spawns `claude` in its own process group (`POSIX_SPAWN_SETPGROUP`), passes `--mcp-config`
/// pointing to `ohm mcp` when browser tools are enabled, and supports `stop()` + warm-session idle hibernation.
public actor ClaudeCodeHarness: WarmSessionHarness {
    // MARK: - Types

    struct WarmKey: WarmSessionKey {
        // MARK: - Variables

        let process: HarnessProcessIdentity
        let sessionID: UUID?
        let model: String?
        let reasoningEffort: HarnessReasoningEffort
        let fastMode: Bool
        let compactLimit: AskCompactionLimit?
        let systemPrompt: String
        let mcpServers: String

        // MARK: - Initializers

        init(request: HarnessRequest) {
            process = request.processIdentity
            sessionID = request.persistSession ? request.sessionID : nil
            model = request.model
            reasoningEffort = request.reasoningEffort
            fastMode = request.fastMode
            compactLimit = request.compactLimit
            systemPrompt = request.staticResolvedSystemInstructions ?? ""
            mcpServers = OhmUserMCPServer.fingerprint(of: request.activeMCPServers)
        }
    }

    struct WarmSession: WarmAgentSession {
        let key: WarmKey
        let child: SubprocessLifecycle.PersistentChild
        let configDirectory: URL?
        var readBuffer = LineBuffer()
        /// Whether Claude said that its sandbox is on, and nothing has it run a command outside.
        var isSandboxed = false
    }

    /// Tells a prompt's own output from that of the turns Claude takes unasked, as when a job of its own ends or a
    /// scheduled one starts. Claude repeats a prompt once it takes it up, sometimes within such a turn, whose result
    /// then answers the prompt too.
    struct PromptEcho {
        let id = UUID().uuidString
        private(set) var isHeard = false
        private var namesPrompts = false
        private var held: [[String: Any]] = []

        /// Only release records belonging to this prompt, never those from an unasked turn.
        mutating func take(_ message: [String: Any], isKnownSteer: (String) -> Bool) -> [[String: Any]] {
            guard !isHeard else { return [message] }
            held.append(message)
            switch message["type"] as? String {
            case "user" where message["uuid"] as? String == id: isHeard = true
            case "user" where (message["uuid"] as? String).map(isKnownSteer) == true: isHeard = true
            case "error": isHeard = true
            case "result": isHeard = answers(message, isKnownSteer: isKnownSteer)
            case "command_lifecycle":
                if (message["command_uuid"] as? String).map(isKnownSteer) == true {
                    isHeard = true
                } else {
                    namesPrompts = true
                    return []
                }
            default: return []
            }
            defer { held = [] }
            return isHeard ? held : []
        }

        /// Whether a result that came before the echo is the prompt's. An older Claude names neither the prompt nor
        /// what else began the turn, so its result is.
        private func answers(_ result: [String: Any], isKnownSteer: (String) -> Bool) -> Bool {
            if let prompts = result["user_message_uuids"] as? [String] {
                return prompts.contains { $0 == id || isKnownSteer($0) }
            }
            if let prompt = result["user_message_uuid"] as? String {
                return prompt == id || isKnownSteer(prompt)
            }
            let origin = (result["origin"] as? [String: Any])?["kind"] as? String
            return !namesPrompts && (origin ?? "human") == "human"
        }
    }

    /// What a turn has printed so far.
    struct TurnOutput {
        var finalText = ""
        fileprivate var work = AgentWorkReader()
        fileprivate var sawOutput = false
        fileprivate var resolvedModel: String?
        fileprivate var failure: String?
        private var wasCleared = false
        fileprivate var nextSessionID: String?
        private(set) var rawTail: String?
        private var toolNames: [String: String] = [:]
        private var suppressedToolUseIDs: Set<String> = []
        /// What each answer of the model used, which Claude sums up only once the turn ends.
        private var answers: [String: HarnessUsage] = [:]
        private var openAnswers: [String: String] = [:]
        private var sawThinkingDelta = false
        private var hasThought = false

        mutating func decode(_ line: Data) -> [String: Any]? {
            if let message = ClaudeCodeHarness.parseJSONObject(line) { return message }
            let raw = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { rawTail = raw }
            return nil
        }

        mutating func consume(_ obj: [String: Any], sink: SteerableEventSink) -> Bool {
            for event in events(from: obj) + work.claude(obj) {
                switch event {
                case .modelResolved(let id):
                    if resolvedModel != id {
                        resolvedModel = id
                        sink.yield(event)
                    }
                case .failed(let message):
                    if failure == nil { failure = message }
                case .textDelta, .reasoningDelta, .toolCallStarted:
                    sawOutput = true
                    sink.yield(event)
                default:
                    sink.yield(event)
                }
            }
            return (obj["type"] as? String) == "result"
        }

        mutating func events(from obj: [String: Any]) -> [HarnessEvent] {
            let type = (obj["type"] as? String) ?? ""
            switch type {
            case "system":
                if obj["subtype"] as? String == "init",
                    let id = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty
                {
                    return [.modelResolved(id)]
                }
                if obj["subtype"] as? String == "compact_boundary" {
                    let id = obj["uuid"] as? String ?? UUID().uuidString
                    return [
                        .toolCallStarted(name: "compact", callID: id),
                        .toolCallFinished(name: "compact", callID: id, isError: false),
                    ]
                }
                return []
            case "content_block_delta", "stream_event":
                let event = type == "content_block_delta" ? obj : obj["event"] as? [String: Any]
                if let usage = usageSoFar(event, by: obj["parent_tool_use_id"] as? String ?? "") {
                    return [.usage(usage)]
                }
                guard event?["type"] as? String == "content_block_delta", let delta = event?["delta"] as? [String: Any]
                else { return [] }
                if let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                    let starts = hasThought && !sawThinkingDelta
                    (sawThinkingDelta, hasThought) = (true, true)
                    return [.reasoningDelta(starts ? "\n\n" + thinking : thinking)]
                }
                if let text = delta["text"] as? String, !text.isEmpty {
                    finalText.append(text)
                    return [.textDelta(text)]
                }
                return []
            case "assistant":
                guard let message = obj["message"] as? [String: Any],
                    let content = message["content"] as? [[String: Any]]
                else { return [] }
                let isSubagent = (obj["parent_tool_use_id"] as? String).map { !$0.isEmpty } ?? false
                let resolvedModel =
                    isSubagent ? nil : (message["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

                var out: [HarnessEvent] = []
                if !sawThinkingDelta {
                    let thinking = content.compactMap { item -> String? in
                        guard (item["type"] as? String) == "thinking" else { return nil }
                        let val = (item["thinking"] as? String) ?? (item["text"] as? String)
                        return val?.isEmpty == false ? val : nil
                    }.joined()
                    if !thinking.isEmpty { out.append(.reasoningDelta(thinking)) }
                }
                sawThinkingDelta = false

                // Text that didn't stream is told before the tools it leads up to.
                let sawToolUse = content.contains { $0["type"] as? String == "tool_use" && $0["name"] is String }
                let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
                if !(sawToolUse && isSubagent), let suffix = HarnessEvent.unseenSuffix(of: text, after: finalText) {
                    finalText = text
                    out.append(.textDelta(suffix))
                }
                for item in content {
                    guard (item["type"] as? String) == "tool_use", let used = item["name"] as? String else { continue }
                    let id = (item["id"] as? String) ?? UUID().uuidString
                    let input = item["input"] as? [String: Any]
                    let name = HarnessToolKind.stepName(used, input)
                    let canonical = HarnessToolKind.canonicalOhmToolName(name)
                    let lowered = canonical.lowercased()
                    if lowered == "toolsearch" {
                        suppressedToolUseIDs.insert(id)
                        continue
                    }
                    let normalized = (lowered == "todowrite" || lowered == "todo_write") ? "TodoWrite" : canonical
                    toolNames[id] = normalized
                    let detail = ClaudeCodeHarness.toolDetail(name: normalized, input: input)
                    out += ClaudeCodeHarness.toolEventPair(
                        started: true, name: normalized, callID: id, kind: detail.kind, target: detail.target,
                        count: detail.count, input: input)
                }
                if sawToolUse { finalText = "" }
                if let resolvedModel, !resolvedModel.isEmpty { out.append(.modelResolved(resolvedModel)) }
                return out
            case "user":
                guard let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] else {
                    return []
                }
                return content.compactMap { item in
                    guard (item["type"] as? String) == "tool_result" else { return nil }
                    let callID = (item["tool_use_id"] as? String) ?? ""
                    guard suppressedToolUseIDs.remove(callID) == nil else { return nil }
                    let isError = (item["is_error"] as? Bool) ?? false
                    return .toolCallFinished(
                        name: toolNames.removeValue(forKey: callID) ?? "tool", callID: callID, isError: isError,
                        failure: isError ? HarnessEvent.failureText(item["content"]) : nil)
                }
            case "conversation_reset":
                wasCleared = true
                return []
            case "result":
                if wasCleared { nextSessionID = obj["session_id"] as? String }
                var events: [HarnessEvent] = []
                let resultText = obj["result"] as? String ?? ""
                let isError = (obj["is_error"] as? Bool) == true
                if !isError, !resultText.isEmpty {
                    if finalText.isEmpty { events.append(.textDelta(resultText)) }
                    finalText = resultText
                }
                let counts = obj["usage"] as? [String: Any]
                if var usage = HarnessUsage(counts, as: .claude, costUSD: obj["total_cost_usd"] as? Double) {
                    usage.reasoningTokens =
                        (counts?["output_tokens_details"] as? [String: Any])?["thinking_tokens"] as? Int
                    events.append(.usage(usage))
                }
                if isError {
                    let errors = (obj["errors"] as? [String] ?? []).joined(separator: "; ")
                    let fallback = ClaudeCodeHarness.resultErrorFallback(subtype: obj["subtype"] as? String)
                    let raw = [resultText, errors].first { !$0.isEmpty } ?? fallback
                    events.append(.failed(message: ClaudeCodeHarness.formatErrorMessage(raw)))
                }
                return events
            case "error":
                guard let msg = (obj["error"] as? [String: Any])?["message"] as? String else { return [] }
                return [.failed(message: ClaudeCodeHarness.formatErrorMessage(msg))]
            default:
                return []
            }
        }

        /// What the turn used up to `event`, when it counts an answer of `agent`, a subagent or Claude itself.
        private mutating func usageSoFar(_ event: [String: Any]?, by agent: String) -> HarnessUsage? {
            let message = event?["message"] as? [String: Any]
            if event?["type"] as? String == "message_start" { openAnswers[agent] = message?["id"] as? String }
            guard let id = openAnswers[agent],
                let counted = HarnessUsage((message ?? event)?["usage"] as? [String: Any], as: .claude)
            else { return nil }
            answers[id] = answers[id]?.updated(by: counted) ?? counted
            return answers.values.reduce(HarnessUsage(), +)
        }
    }

    private struct ModelListAnswer: Decodable {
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

    // MARK: - Static Variables

    private static let modelListDecoder = JSONDecoder()
    private static let recognizedSessionEventTypes: Set<String> = [
        "system", "assistant", "user", "result", "stream_event",
    ]
    private static let changingTools = ["Edit", "Write", "NotebookEdit", "Bash"]
    /// What tools need of the home folder, none of it secret. The rest of it stays shut to sandboxed commands.
    private static let toolchainFolders = [
        "~/.gitconfig", "~/.config/git", "~/.local/bin", "~/.local/lib", "~/.local/share/uv", "~/.swiftpm", "~/.rustup",
        "~/.cargo/bin", "~/.cargo/registry",
        "~/.nvm", "~/.bun", "~/.deno", "~/.pyenv", "~/.rbenv", "~/go", "~/Library/Developer",
        "~/Library/Caches/org.swift.swiftpm",
    ]
    private static let resumeNotFoundNeedles = [
        "no conversation found", "conversation not found", "no session found", "session not found",
        "could not find session",
    ]
    private static let authErrorNeedles = [
        "please run /login", "not logged in", "invalid api key", "api key is invalid", "invalid x-api-key",
        "authentication_error", "authentication required", "not authenticated", "unauthenticated",
        "oauth token has expired", "oauth token revoked", "failed to refresh oauth token",
    ]
    static let smallTier = HarnessSmallTier(
        signs: ["fastest", "quick", "affordable", "low-cost", "cheap", "small", "simple"],
        agingSigns: ["legacy", "previous"])
    static let listModelsArguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--tools", "",
        "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
    ]
    static let listModelsInput = Data(
        (#"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n").utf8)

    // MARK: - Variables

    public nonisolated let kind: HarnessKind = .claudeCode
    public nonisolated let offers = HarnessOffers()
    nonisolated let backgroundTasks = HarnessBackgroundTasks(answersEndedJobs: true)
    private nonisolated let toolUseHints = Mutex<(monitors: Set<String>, commands: [String: String])>(([], [:]))
    private let executablePath: String
    private let ohmBinaryPath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private let extraEnvironment: [String: String]
    var warm: WarmSessionState<WarmSession>
    public private(set) var lastSessionID: String?

    public func canResumeSession(sessionID: UUID) async -> Bool { warm.savedSessionIDs[sessionID] != nil }

    // MARK: - Initializers

    public init(
        executablePath: String, ohmBinaryPath: String = "ohm", ohmMCPBaseArgs: [String] = ["mcp"],
        idleTimeoutSeconds: TimeInterval = 180.0, warmIdleTimeoutSeconds: TimeInterval = 600.0,
        spareWarmIdleTimeoutSeconds: TimeInterval = 90.0, extraEnvironment: [String: String] = [:]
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
        // The person's MCP servers don't start before they have asked for something.
        guard request.persistSession, warm.streamTask == nil, request.activeMCPServers.isEmpty else { return }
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
        return await startTurn(
            for: request, key: key, usesPrewarm: canResumeWarm, canResume: { _ in canResumeWarm },
            start: { generation, resumed, resumeID in
                return installStream { [weak self] continuation in
                    guard let self else {
                        resumed?.end()
                        continuation.finish()
                        return
                    }
                    do {
                        try await self.runTurn(
                            request, key: key, resumed: resumed, resumeID: resumeID, generation: generation,
                            continuation: continuation)
                    } catch {
                        let reason =
                            (error as? SubprocessLifecycle.SpawnError).map {
                                "posix_spawn failed for claude (\($0.status))"
                            } ?? "Failed to configure Claude MCP access: \(error.localizedDescription)"
                        await self.finishTurn(generation: generation, with: .failed(message: reason), on: continuation)
                    }
                }
            })
    }

    /// Tracks foreground commands/subagents that can block a `priority: "next"` steer so they can be moved to the
    /// background after the grace window (matching T3 Code's `STEER_TOOL_GRACE_MS`).
    private final class ForegroundToolTracker: Sendable {
        private struct State {
            var tools: [String: Date] = [:]
            var moved: Set<String> = []
        }
        private static let movableTools: Set<String> = ["bash", "powershell", "task", "agent"]
        private let state = Mutex(State())
        private let writeFD: Int32
        private let graceSeconds: TimeInterval

        init(writeFD: Int32, graceSeconds: TimeInterval = 3.0) {
            self.writeFD = writeFD
            self.graceSeconds = graceSeconds
        }

        func record(from obj: [String: Any]) {
            switch obj["type"] as? String {
            case "assistant":
                guard let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
                let now = Date()
                state.withLock { s in
                    for item in content {
                        guard item["type"] as? String == "tool_use",
                            let name = (item["name"] as? String)?.lowercased(),
                            Self.movableTools.contains(name),
                            let id = item["id"] as? String, !id.isEmpty,
                            (item["input"] as? [String: Any])?["run_in_background"] as? Bool != true
                        else { continue }
                        s.tools[id] = now
                    }
                }
            case "user":
                guard let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
                state.withLock { s in
                    for item in content where item["type"] as? String == "tool_result" {
                        guard let id = item["tool_use_id"] as? String else { continue }
                        s.tools.removeValue(forKey: id)
                        s.moved.remove(id)
                    }
                }
            case "system":
                guard obj["subtype"] as? String == "task_started",
                    obj["is_backgrounded"] as? Bool == true,
                    let id = obj["tool_use_id"] as? String
                else { return }
                state.withLock {
                    $0.tools.removeValue(forKey: id)
                    $0.moved.remove(id)
                }
            default: break
            }
        }

        func scheduleMoves(for turn: InterruptibleTurn) {
            let candidates = state.withLock { s in
                s.tools.filter { !s.moved.contains($0.key) }
            }
            let fd = writeFD
            let grace = graceSeconds
            for (toolUseID, startedAt) in candidates {
                let delay = max(0, grace - Date().timeIntervalSince(startedAt))
                Task.detached { [weak self, weak turn] in
                    if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                    guard let self, let turn, !turn.wasInterrupted, turn.hasPendingClaudeSteers else { return }
                    let shouldMove = self.state.withLock { s -> Bool in
                        guard s.tools[toolUseID] != nil, s.moved.insert(toolUseID).inserted else { return false }
                        return true
                    }
                    guard shouldMove else { return }
                    _ = SubprocessLifecycle.writeJSONLine(
                        ClaudeCodeHarness.controlRequest(["subtype": "background_tasks", "tool_use_id": toolUseID]),
                        to: fd)
                }
            }
        }
    }

    private static let backgroundMoveInstruction =
        "\"Manually backgrounded by user\" means Ohm moved it to deliver a message, not the user."

    private nonisolated func runTurn(
        _ original: HarnessRequest, key: WarmKey, resumed: WarmSession?, resumeID savedResumeID: String?,
        generation: Int, continuation: AsyncStream<HarnessEvent>.Continuation
    ) async throws {
        var request = original
        var resumeID = savedResumeID
        var candidate = resumed
        let sink = SteerableEventSink(continuation)
        if candidate == nil { candidate = try await startSession(for: request, key: key, resumeID: resumeID) }

        while var session = candidate {
            candidate = nil
            let pid = session.child.pid
            let told = await telling(request)
            var echo = PromptEcho()
            let message: [String: Any] = [
                "type": "user", "uuid": echo.id, "message": ["role": "user", "content": Self.content(of: told)],
            ]
            guard writePrompt(message, to: session.child) else {
                let reason = session.child.stderr.annotate("claude exited before it took the prompt")
                end(session)
                await clearProcess(pid: pid)
                return await finishTurn(
                    generation: generation, with: .failed(message: Self.formatErrorMessage(reason)), on: continuation)
            }
            let turn = InterruptibleTurn(child: session.child)
            let foregroundTools = ForegroundToolTracker(writeFD: session.child.inWriteFD)
            turn.allowInterrupt(Self.controlRequest(["subtype": "interrupt"]))
            turn.allowClaudeSteer(sink: sink) { [foregroundTools, weak turn] in
                guard let turn else { return }
                foregroundTools.scheduleMoves(for: turn)
            }
            await setTurn(turn, pid: pid)
            var output = TurnOutput()
            var sawResult = false
            var isSaved = false
            var heldResult: [String: Any]?
            let clock = ActivityClock()
            let watchdog = clock.watchTurn(request, pid: pid, timeoutSeconds: idleTimeoutSeconds)
            while !Task.isCancelled,
                let line = await session.readBuffer.next(from: session.child.outReadFD, clock: clock)
            {
                guard let message = output.decode(line) else { continue }
                if let isOn = message["sandbox_enabled"] as? Bool {
                    session.isSandboxed = isOn && keepsCommandsSandboxed(for: request)
                }
                if await answersQuestion(in: message, from: session, for: request, clock: clock) { continue }
                if !isSaved, Self.isRecognizedSessionEvent(message) {
                    isSaved = true
                    await markSessionSaved(request.sessionID)
                }
                foregroundTools.record(from: message)
                if message["type"] as? String == "command_lifecycle",
                    let uuid = message["command_uuid"] as? String,
                    let lifecycleState = message["state"] as? String
                {
                    if lifecycleState == "started", turn.acknowledgeClaudeSteer(uuid) {
                        heldResult = nil
                        output.finalText = ""
                        continue
                    }
                    if ["cancelled", "discarded", "refused"].contains(lifecycleState),
                        turn.acknowledgeClaudeSteer(uuid),
                        !turn.hasPendingClaudeSteers,
                        let held = heldResult
                    {
                        heldResult = nil
                        sawResult = output.consume(held, sink: sink)
                        break
                    }
                }
                if hearsBackgroundTask(in: message)
                    || hears(message, from: session.child, in: key.process.permissionMode)
                {
                    continue
                }
                let wasHeard = echo.isHeard
                for obj in echo.take(message, isKnownSteer: { turn.isSteerUUID($0) }) {
                    if obj["type"] as? String == "user",
                        let uuid = obj["uuid"] as? String,
                        turn.acknowledgeClaudeSteer(uuid)
                    {
                        heldResult = nil
                        output.finalText = ""
                        continue
                    }
                    if obj["type"] as? String == "result" {
                        let echoed = Self.echoedPromptUUIDs(in: obj)
                        for uuid in echoed { _ = turn.acknowledgeClaudeSteer(uuid) }
                        let terminalReason = obj["terminal_reason"] as? String
                        let isError = (obj["is_error"] as? Bool) == true
                        if !turn.wasInterrupted, turn.wasSteered,
                            terminalReason == "aborted_streaming" || terminalReason == "aborted_tools"
                        {
                            heldResult = nil
                            output.finalText = ""
                            continue
                        }
                        if !isError, !turn.wasInterrupted, !echoed.isEmpty, turn.hasPendingClaudeSteers {
                            heldResult = obj
                            output.finalText = ""
                            continue
                        }
                        heldResult = nil
                    }
                    sawResult = output.consume(obj, sink: sink)
                }
                if sawResult || output.failure != nil { break }
                // An interrupt from before Claude took up the prompt ended another turn, if any.
                if !wasHeard, echo.isHeard, turn.wasInterrupted { _ = turn.interrupt() }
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
                await parkOrEnd(session, turn: turn, canPark: false)
                candidate = try await startSession(for: request, key: key, resumeID: "")
                continue
            }

            await noteTold(request, ifHeard: sawResult && output.failure == nil)
            let canPark =
                request.persistSession && sawResult && (output.failure == nil || wasInterrupted) && !Task.isCancelled
            if canPark, !isSaved { await markSessionSaved(request.sessionID) }
            if let name = output.nextSessionID { await markSessionSaved(request.sessionID, as: name) }
            await parkOrEnd(session, turn: turn, canPark: canPark)
            let outcome = Self.outcome(
                of: output, sawResult: sawResult, overflowed: session.readBuffer.didExceedLimit, clock: clock,
                stderr: session.child.stderr)
            if case .failed(let message) = outcome, message.localizedCaseInsensitiveContains("already in use") {
                await markSessionSaved(request.sessionID)
            }
            await clearProcess(pid: nil)
            await clearStreamTask(generation: generation)
            if !Task.isCancelled { sink.yield(outcome) }
            sink.finish()
        }
    }

    private nonisolated func answersQuestion(
        in message: [String: Any], from session: WarmSession, for request: HarnessRequest, clock: ActivityClock
    ) async -> Bool {
        guard message["type"] as? String == "control_request", let id = message["request_id"] as? String,
            let question = message["request"] as? [String: Any], question["subtype"] as? String == "can_use_tool"
        else { return false }
        let input = question["input"] as? [String: Any] ?? [:]
        func reply(_ answer: [String: Any]) {
            _ = SubprocessLifecycle.writeJSONLine(
                [
                    "type": "control_response",
                    "response": ["subtype": "success", "request_id": id, "response": answer],
                ],
                to: session.child.inWriteFD)
        }
        if question["tool_name"] as? String == "AskUserQuestion" {
            reply(await answer(toQuestionsIn: input, for: request, clock: clock))
            return true
        }
        let approval = (question["tool_name"] as? String).map { tool in
            if tool.hasPrefix("mcp__") {
                let name = tool.dropFirst("mcp__".count).replacing("__", with: " ", maxReplacements: 1)
                return AgentApprovalRequest.ofMCPTool(tool, summary: "Use \(name)", arguments: input)
            }
            return AgentApprovalRequest.ofOwnTool(
                tool, command: input["command"] as? String,
                path: (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String,
                host: input["host"] as? String, isReading: ["Read", "Glob", "Grep"].contains(tool),
                detail: ["old_string", "new_string", "new_source", "content"].compactMap { input[$0] as? String })
        }
        // Claude also asks about a command it can't read ahead of time, such as one with `$?`, and sandboxes it all the
        // same.
        let leavesSandbox = input["dangerouslyDisableSandbox"].map { $0 as? Bool != false } ?? false
        let isConfined = session.isSandboxed && question["tool_name"] as? String == "Bash" && !leavesSandbox
        var isAllowed = isConfined
        if !isAllowed { isAllowed = await request.allows(approval, clock: clock) }
        reply(
            isAllowed
                ? ["behavior": "allow", "updatedInput": input]
                : ["behavior": "deny", "message": request.refusalNote])
        return true
    }

    /// Whether Claude runs every command in the sandbox Ohm turns on. Settings can name some that it runs outside.
    private nonisolated func keepsCommandsSandboxed(for request: HarnessRequest) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let own = extraEnvironment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? home.appending(path: ".claude")
        let inFolder = request.spawnDirectory.appending(path: ".claude")
        let files = [
            URL(filePath: "/Library/Application Support/ClaudeCode/managed-settings.json"),
            own.appending(path: "settings.json"), inFolder.appending(path: "settings.json"),
            inFolder.appending(path: "settings.local.json"),
        ]
        return request.sandbox == .workspaceWrite
            && files.filter { FileManager.default.fileExists(atPath: $0.path) }.allSatisfy { file in
                guard let settings = (try? Data(contentsOf: file)).flatMap(Self.parseJSONObject) else { return false }
                return (settings["sandbox"] as? [String: Any])?["excludedCommands"] == nil
            }
    }

    private nonisolated func answer(
        toQuestionsIn input: [String: Any], for request: HarnessRequest, clock: ActivityClock
    ) async -> [String: Any] {
        do {
            // Claude tells its questions apart by their words, and takes the answers by them.
            let questions = try UserQuestionRequest(questions: input["questions"], idKey: "question")
            let response = await request.askUser(questions, clock: clock)
            guard response.submitted else {
                let note =
                    request.policyContext.isUnattended
                    ? "Nobody is here to answer. Choose for yourself, and say what you chose."
                    : "The user dismissed the question prompt."
                return ["behavior": "deny", "message": note]
            }
            var answered = input
            answered["answers"] = response.claudeAnswers
            return ["behavior": "allow", "updatedInput": answered]
        } catch { return ["behavior": "deny", "message": error.localizedDescription] }
    }

    private static func outcome(
        of output: TurnOutput, sawResult: Bool, overflowed: Bool, clock: ActivityClock, stderr: StderrTail
    ) -> HarnessEvent {
        if let failure = output.failure { return .failed(message: failure) }
        if overflowed { return .failed(message: lineOverflowMessage(agent: "claude")) }
        if sawResult { return .completed(finalText: output.finalText) }
        if let timeout = clock.timeoutMessage(agentName: "Claude Code") { return .failed(message: timeout) }
        let reason = "claude exited without a result"
        return .failed(message: formatErrorMessage(output.rawTail ?? stderr.annotate(reason)))
    }

    private func markSessionSaved(_ id: UUID, as name: String? = nil) {
        let name = name ?? warm.savedSessionIDs[id] ?? id.uuidString
        warm.savedSessionIDs[id] = name
        lastSessionID = name
    }

    // MARK: - Actions - Spawning & Arguments

    static func makeMCPConfig(
        ohmPath: String, baseMCPArgs: [String], request: HarnessRequest,
        writer: (String, [String], String, String?, [OhmUserMCPServer]) throws -> (URL, URL) = writeMCPConfig
    ) throws -> (URL?, String?) {
        guard let socketPath = request.mcpSocketPath else { return (nil, nil) }
        guard !socketPath.isEmpty else {
            throw CocoaError(
                .fileWriteInvalidFileName, userInfo: [NSLocalizedDescriptionKey: "Ohm MCP socket path is empty"])
        }
        let (dir, configFile) = try writer(
            ohmPath, baseMCPArgs, socketPath, request.mcpNonce, request.activeMCPServers)
        return (dir, configFile.path)
    }

    private nonisolated func startSession(
        for request: HarnessRequest, key: WarmKey, resumeID: String?
    ) async throws -> WarmSession {
        let session = try spawnSession(for: request, key: key, resumeID: resumeID)
        await recordSpawn(pid: session.child.pid)
        if (resumeID ?? "").isEmpty { await noteTold(request) }
        return session
    }

    private nonisolated func spawnSession(
        for request: HarnessRequest, key: WarmKey, resumeID: String?
    ) throws -> WarmSession {
        let (configDirectory, mcpConfigPath) = try Self.makeMCPConfig(
            ohmPath: ohmBinaryPath, baseMCPArgs: ohmMCPBaseArgs, request: request)
        let spawned = SubprocessLifecycle.spawnPersistentChild(
            arguments: Self.buildArguments(
                executablePath: executablePath, request: request, mcpConfigPath: mcpConfigPath,
                overrideResumeID: resumeID),
            environment: Self.environment(for: request, extraEnvironment: extraEnvironment),
            workingDirectory: request.spawnDirectory)
        let child: SubprocessLifecycle.PersistentChild
        do { child = try spawned.get() } catch {
            if let configDirectory { SubprocessLifecycle.removePrivateTempDir(configDirectory) }
            throw error
        }
        _ = SubprocessLifecycle.writeJSONLine(
            [
                "type": "control_request", "request_id": "offers",
                "request": ["subtype": "initialize", "promptSuggestions": request.asksForSuggestion],
            ], to: child.inWriteFD)
        return WarmSession(key: key, child: child, configDirectory: configDirectory)
    }

    static func content(of request: HarnessRequest) -> Any {
        guard let command = request.commandParts else { return request.userMessageForPersistentTurn }
        return [command.context, command.words].compactMap { $0.map { ["type": "text", "text": $0] } }
    }

    nonisolated func offer(in message: [String: Any], from _: SubprocessLifecycle.PersistentChild) -> HarnessOffer? {
        switch (message["type"] as? String, message["subtype"] as? String) {
        case ("prompt_suggestion", _): return .suggestion(from: message["suggestion"] as? String)
        case ("system", "commands_changed"): return .commands(from: message["commands"] as? [[String: Any]] ?? [])
        case ("control_response", _):
            let answer = (message["response"] as? [String: Any])?["response"] as? [String: Any]
            return (answer?["commands"] as? [[String: Any]]).map(HarnessOffer.commands(from:))
        default: return nil
        }
    }

    /// Without a prompt out, what Claude says is of a turn it took unasked or of a subagent. Neither belongs to the next
    /// prompt, and hours of it would fill what is kept for that.
    nonisolated func hearsWhileParked(_ message: [String: Any], in session: WarmSession) -> Bool {
        hearsBackgroundTask(in: message) || hears(message, in: session)
            || ["assistant", "user", "stream_event"].contains(message["type"] as? String)
    }

    private static let subagentTaskTypes: Set<String> = [
        "local_agent", "remote_agent", "in_process_teammate", "local_workflow",
    ]

    /// Notes what `message` says of Claude's background jobs, and answers whether it says nothing else.
    private nonisolated func hearsBackgroundTask(in message: [String: Any]) -> Bool {
        switch (message["type"] as? String, message["subtype"] as? String) {
        case ("assistant", _):
            if let blocks = (message["message"] as? [String: Any])?["content"] as? [[String: Any]] {
                for block in blocks where block["type"] as? String == "tool_use" {
                    guard let id = block["id"] as? String, let name = (block["name"] as? String)?.lowercased()
                    else { continue }
                    let input = block["input"] as? [String: Any]
                    if name == "monitor" {
                        toolUseHints.withLock { _ = $0.monitors.insert(id) }
                    }
                    if let cmd = SubprocessLifecycle.sanitizedNonEmpty(input?["command"] as? String) {
                        toolUseHints.withLock { $0.commands[id] = cmd }
                    }
                }
            }
            return false
        case ("system", "task_started"):
            // A command in the foreground is told of as well, once it takes a few seconds.
            if message["is_backgrounded"] as? Bool != false, let job = backgroundJob(from: message) {
                backgroundTasks.began(job)
            }
        case ("system", "background_tasks_changed"):
            guard let tasks = message["tasks"] as? [[String: Any]] else { break }
            backgroundTasks.reconcile(with: tasks.compactMap(backgroundJob(from:)))
        case ("system", "task_notification"):
            guard let id = message["task_id"] as? String else { break }
            let status = message["status"] as? String ?? "completed"
            backgroundTasks.ended(
                id, outcome: status, summary: message["summary"] as? String, wasStopped: status == "stopped")
        case ("system", "task_progress"):
            guard let id = message["task_id"] as? String else { break }
            let description = (message["description"] as? String) ?? (message["summary"] as? String)
            let chunk = (message["output"] as? String) ?? (message["delta"] as? String)
            backgroundTasks.update(id: id, title: description, appendingOutput: chunk)
        case ("system", "task_updated"):
            guard let id = message["task_id"] as? String else { break }
            let patch = message["patch"] as? [String: Any]
            let description = (patch?["description"] as? String) ?? (message["description"] as? String)
            let cmd = (patch?["command"] as? String) ?? (message["command"] as? String)
            let chunk = (patch?["output"] as? String) ?? (message["output"] as? String)
            backgroundTasks.update(id: id, title: description, command: cmd, appendingOutput: chunk)
        case ("system", "init"):
            // Claude names the prompts a turn is for, and none in a turn of its own.
            if message["user_message_uuids"] == nil {
                backgroundTasks.beganUnaskedTurn(interrupt: Self.controlRequest(["subtype": "interrupt"]))
            }
            return false
        case ("user", _):
            if let text = (message["message"] as? [String: Any])?["content"] as? String,
                text.contains("<task-notification>")
            {
                backgroundTasks.tookUp { text.contains("<task-id>\($0)</task-id>") }
            }
            return false
        default: return false
        }
        return true
    }

    /// The job `fields` describe, unless it is a subagent's, which hears of it itself.
    private nonisolated func backgroundJob(from fields: [String: Any]) -> HarnessBackgroundJob? {
        guard let id = fields["task_id"] as? String, !id.isEmpty, fields["owned_by_subagent"] as? Bool != true,
            fields["parent_task_id"] as? String == nil
        else { return nil }
        let rawKind = (fields["task_type"] as? String)?.lowercased() ?? ""
        let toolUseID = fields["tool_use_id"] as? String
        let hints = toolUseHints.withLock { h -> (isMonitor: Bool, command: String?) in
            guard let toolUseID else { return (false, nil) }
            return (h.monitors.contains(toolUseID), h.commands[toolUseID])
        }
        let kind: String =
            if hints.isMonitor {
                "monitor"
            } else if Self.subagentTaskTypes.contains(rawKind) {
                "subagent"
            } else {
                rawKind
            }
        let command = SubprocessLifecycle.sanitizedNonEmpty(fields["command"] as? String) ?? hints.command
        let title =
            SubprocessLifecycle.sanitizedNonEmpty(fields["description"] as? String)
            ?? command.map { HarnessToolKind.readableCommandTitle($0) }
            ?? SubprocessLifecycle.sanitizedNonEmpty(rawKind)
        let startedAt = (fields["start_time"] as? Double).map { Date(timeIntervalSince1970: $0 / 1_000) }
        return HarnessBackgroundJob(
            id: id, title: title, kind: kind, startedAt: startedAt ?? Date(), command: command,
            stop: Self.controlRequest(["subtype": "stop_task", "task_id": id]))
    }

    private static func controlRequest(_ request: [String: Any]) -> [String: Any] {
        ["type": "control_request", "request_id": UUID().uuidString, "request": request]
    }

    static func isRecognizedSessionEvent(_ obj: [String: Any]) -> Bool {
        if let type = obj["type"] as? String, recognizedSessionEventTypes.contains(type) { return true }
        return !((obj["session_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    static func isResumeNotFoundError(_ message: String) -> Bool { containsAny(message, resumeNotFoundNeedles) }

    private static func echoedPromptUUIDs(in obj: [String: Any]) -> [String] {
        if let uuids = obj["user_message_uuids"] as? [String] { return uuids }
        if let uuid = obj["user_message_uuid"] as? String { return [uuid] }
        return []
    }

    public static func buildArguments(
        executablePath: String, request: HarnessRequest, mcpConfigPath: String?, overrideResumeID: String? = nil
    ) -> [String] {
        var args = [
            executablePath, "-p", "--output-format", "stream-json", "--input-format", "stream-json",
            "--replay-user-messages", "--verbose", "--include-partial-messages", "--effort",
            request.reasoningEffort.claudeFlag,
            "--settings", settings(for: request),
        ]
        if let resume = overrideResumeID ?? request.resumeSessionID, !resume.isEmpty {
            args += ["--resume", resume]
        } else {
            args += ["--session-id", request.sessionID.uuidString]
        }
        if let model = request.model, !model.isEmpty { args += ["--model", model] }
        let hasMCP = !(mcpConfigPath ?? "").isEmpty
        let instructions = SubprocessLifecycle.joinedNonEmpty([
            request.staticResolvedSystemInstructions, request.usesLeanProfile ? nil : backgroundMoveInstruction,
        ])
        if let instructions {
            args += [request.usesLeanProfile ? "--system-prompt" : "--append-system-prompt", instructions]
        }
        if let mcpConfigPath, !mcpConfigPath.isEmpty {
            args += [
                "--mcp-config", mcpConfigPath, "--strict-mcp-config", "--disallowedTools",
                request.hasOrchestrationTools && !request.forbidsTools
                    ? "WebSearch,WebFetch,Agent,Task" : "WebSearch,WebFetch",
            ]
        }
        let mode = request.effectivePermissionMode
        if mode == .fullAccess {
            args += ["--permission-mode", request.isFullAccess ? "bypassPermissions" : "acceptEdits"]
            if !request.isFullAccess, hasMCP { args += ["--allowedTools", "mcp__ohm__*"] }
            // Claude offers `AskUserQuestion` only to one that answers its prompts, Full Access or not.
            let answersPrompts =
                request.questionHandler != nil || !request.isFullAccess && request.policyContext.approvalHandler != nil
            if answersPrompts { args += ["--permission-prompt-tool", "stdio"] }
            if let cwd = request.workingDirectory, !cwd.path.isEmpty { args += ["--add-dir", cwd.path] }
        } else {
            let asks = mode == .askInFolder
            let tools = mode == .guardMode ? [] : ["Read", "Glob", "Grep"] + (asks ? changingTools : [])
            if hasMCP { args += ["--allowedTools", "mcp__ohm__*"] }
            args += ["--tools", tools.joined(separator: ","), "--disable-slash-commands"]
            if !hasMCP { args.append("--strict-mcp-config") }
            // The person's own default may let Claude use any tool.
            if mode != .guardMode || !request.activeMCPServers.isEmpty { args += ["--permission-mode", "default"] }
            if asks || request.asksForMCPTools { args += ["--permission-prompt-tool", "stdio"] }
        }
        if !request.persistSession && request.resumeSessionID == nil { args.append("--no-session-persistence") }
        return args
    }

    private static func settings(for request: HarnessRequest) -> String {
        var settings: [String: Any] = ["fastMode": request.fastMode, "showThinkingSummaries": true]
        if let files = request.folderInstructions?.ruleFiles, !files.isEmpty { settings["claudeMdExcludes"] = files }
        var askedTools: [String] = []
        if [.readFolder, .askInFolder].contains(request.effectivePermissionMode) {
            settings["disableAllHooks"] = true
            askedTools = changingTools
        }
        // Asking outranks a rule in the person's own settings that would let a tool run in every mode.
        if !request.isFullAccess { askedTools += request.activeMCPServers.map { "mcp__\($0.name)__*" } }
        var rules: [String: [String]] = askedTools.isEmpty ? [:] : ["ask": askedTools]
        let folder = OhmWorkspaceService.canonicalPath(request.spawnDirectory.path) ?? request.spawnDirectory.path
        if !request.skillFolders.isEmpty, request.effectivePermissionMode != .guardMode {
            // Claude follows a link only where rules allow both the link and what it leads to.
            rules["allow"] = ([folder] + request.skillFolders.map(\.path)).map { "Read(/\($0)/**)" }
        }
        if !rules.isEmpty { settings["permissions"] = rules }
        if request.sandbox == .workspaceWrite {
            settings["sandbox"] = [
                "enabled": true, "failIfUnavailable": true, "autoAllowBashIfSandboxed": true,
                "filesystem": sandboxedFiles(for: request, in: folder),
            ]
        }
        return OhmJSON.string(settings)
    }

    /// What Claude's sandboxed commands reach besides the system and the folder: what tools need, and the skills the
    /// person named. Everything else in the home folder stays shut, as it is to Claude's own file tools.
    private static func sandboxedFiles(for request: HarnessRequest, in folder: String) -> [String: [String]] {
        let caches = [_CS_DARWIN_USER_TEMP_DIR, _CS_DARWIN_USER_CACHE_DIR].compactMap { name -> String? in
            var path = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard confstr(name, &path, path.count) > 0 else { return nil }
            return OhmWorkspaceService.canonicalPath(String(cString: path))
        }
        let history = [OhmWorkspaceService.gitDirectory(of: folder)].compactMap(\.self)
        return [
            "denyRead": ["~/", "/Volumes"],
            "allowRead": [folder] + history + request.skillFolders.map(\.path) + toolchainFolders,
            // Ohm keeps what it starts other agents with there too, for as long as they run.
            "allowWrite": caches, "denyWrite": caches.map { $0 + "/ohm-*" },
        ]
    }

    /// Child environment. Lean turns skip user CLAUDE.md and auto-memory so no user-global memory leaks in.
    static func environment(
        for request: HarnessRequest, extraEnvironment: [String: String] = [:], base: [String: String]? = nil
    ) -> [String: String] {
        var env = SubprocessLifecycle.loginEnvironment(base: base, nonce: request.mcpNonce)
        for (key, value) in extraEnvironment { env[key] = value }
        if request.mcpSocketPath != nil {
            env["ENABLE_TOOL_SEARCH"] = "false"
            env["MCP_TOOL_TIMEOUT"] = "86400000"
        }
        if request.usesLeanProfile {
            env["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
            env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        }
        if request.reasoningEffort == .off { env["MAX_THINKING_TOKENS"] = "0" }
        // Claude Code holds it to the model's window, and to its own subagents.
        if let limit = request.compactLimit { env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = "\(limit.tokens)" }
        return env
    }

    // MARK: - Actions - Model List & Diagnostics

    static func listedModels(from output: String) -> [HarnessListedModel] {
        let models = output.split(whereSeparator: \.isNewline).lazy.compactMap {
            try? modelListDecoder.decode(ModelListAnswer.self, from: Data($0.utf8)).response?.response?.models
        }.first
        guard let models else { return [] }
        let resolvedDefault = models.first { $0.value == "default" }?.resolvedModel
        return models.filter { $0.value != "default" }.map { model in
            let parts = (model.description ?? "").components(separatedBy: " · ")
            // The title before the separator includes the release even for extended context variants.
            let name = parts.count > 1 ? parts[0] : model.displayName ?? model.value
            var efforts = model.supportedEffortLevels ?? []
            let off = HarnessReasoningEffort.off.rawValue
            if model.supportsThinkingOff == true, !efforts.contains(off) { efforts.insert(off, at: 0) }
            return HarnessListedModel(
                id: model.value, name: name, summary: parts.dropFirst(parts.count > 1 ? 1 : 0).joined(separator: " · "),
                fullName: model.resolvedModel, efforts: efforts,
                supportsFast: model.supportsFastMode,
                isDefault: resolvedDefault.map { $0 == model.resolvedModel || $0 == model.value })
        }
    }

    static func isAuthError(_ message: String) -> Bool { containsAny(message, authErrorNeedles) }

    static func formatErrorMessage(_ message: String) -> String {
        isAuthError(message)
            ? "Sign in to Claude Code with `claude auth login` or check Settings → Providers." : message
    }

    static func resultErrorFallback(subtype: String?) -> String {
        switch subtype?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "error_max_turns": "Claude Code reached the maximum number of tool steps before finishing."
        case "error_during_execution": "Claude Code hit an error while running the turn."
        case "error_max_budget_usd": "Claude Code reached the configured spending limit for this turn."
        case "error_max_structured_output_retries":
            "Claude Code could not produce a valid structured response after retrying."
        case let raw? where !raw.isEmpty:
            "Claude Code turn ended with \(raw.replacingOccurrences(of: "_", with: " "))."
        default: "Claude Code turn ended with an error."
        }
    }

    static func writeMCPConfig(
        ohmBinaryPath: String, ohmMCPBaseArgs: [String] = ["mcp"], socketPath: String, nonce: String?,
        userServers: [OhmUserMCPServer] = []
    ) throws -> (URL, URL) {
        guard
            let spec = MCPSpec(
                command: ohmBinaryPath, baseArgs: ohmMCPBaseArgs, socketPath: socketPath, nonce: nonce)
        else { throw CocoaError(.fileWriteInvalidFileName) }
        let dir = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-claude-mcp")
        var servers: [String: Any] = Dictionary(
            userServers.map { ($0.name, $0.resolved().claudeEntry) }, uniquingKeysWith: { first, _ in first })
        servers["ohm"] = ["command": spec.command, "args": spec.args, "env": spec.env]
        let data = try JSONSerialization.data(
            withJSONObject: ["mcpServers": servers], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return (dir, try SubprocessLifecycle.writePrivateFile(data, named: "mcp-config.json", in: dir))
    }
}
