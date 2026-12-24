import Foundation
import OhmCore

/// Transport D: Pi's own RPC mode (`pi --mode rpc`), one JSON record a line both ways. A small extension Ohm writes
/// for each process hands Pi Ohm's MCP server and holds Pi to the turn's permission mode.
public actor PiHarness: WarmSessionHarness {
    // MARK: - Types

    struct WarmKey: WarmSessionKey {
        let sessionID: UUID?
        let permissionMode: HarnessPermissionMode
        let workingDirPath: String
        let mcpSocketPath: String?
        let mcpNonce: String?
        let systemPrompt: String

        init(request: HarnessRequest) {
            sessionID = request.persistSession ? request.sessionID : nil
            permissionMode = request.effectivePermissionMode
            workingDirPath = request.spawnDirectory.path
            mcpSocketPath = request.mcpSocketPath
            mcpNonce = request.mcpNonce
            systemPrompt = request.staticResolvedSystemInstructions ?? ""
        }
    }

    /// A model as Pi describes it. Only a provider and an id together name one.
    struct Model: Decodable, Sendable, Equatable {
        let id: String
        let provider: String
        let name: String?
        let reasoning: Bool?
        /// How the provider spells each level. One that is null isn't offered.
        let thinkingLevelMap: [String: String?]?

        var reference: String { "\(provider)/\(id)" }

        /// The levels Pi offers for it, by Pi's own rule: the two highest only when the map has them.
        var efforts: [HarnessReasoningEffort] {
            guard reasoning == true else { return [.off] }
            return HarnessReasoningEffort.allCases.filter { level in
                switch thinkingLevelMap?[level.rawValue] {
                case .some(let spelling): spelling != nil
                case nil: level < .xhigh
                }
            }
        }
    }

    private struct Models: Decodable { let models: [Model] }

    struct State: Decodable, Sendable {
        let model: Model?
        let thinkingLevel: String?
        let sessionId: String
        let messageCount: Int
    }

    struct WarmSession: WarmAgentSession {
        let key: WarmKey
        let child: SubprocessLifecycle.PersistentChild
        let configDirectory: URL?
        /// Whether it should go on with a saved chat, which Pi starts over when it can't find it.
        var expectsHistory: Bool
        var readBuffer = LineBuffer()
        /// What Pi said about itself when it started.
        var state: State?
        var model: Model?
        var effort: HarnessReasoningEffort?
        var nextCommandID = 1
    }

    private struct CallError: Error { let message: String }

    // MARK: - Static Variables

    /// Ohm's server has a name of its own in Pi, since an `ohm` in the person's `mcp.json` would replace it.
    static let serverName = "ohm_ask"
    static let toolPrefix = "mcp__\(serverName)__"
    /// Arguments and input that have Pi list its models and exit, asking no model anything.
    static let listModelsArguments = ["--mode", "rpc", "--no-session", "--offline"]
    static let listModelsInput = Data("{\"type\":\"get_state\"}\n{\"type\":\"get_available_models\"}\n".utf8)
    private static let dialogMethods: Set<String> = ["select", "confirm", "input", "editor"]

    /// The title of the question Ohm's own hook asks, which no other extension's is taken for.
    private static let questionTitle = "ohm-approval"

    /// Everything secret comes from the environment. Pi has no permission modes, so the hook is what keeps one: Guard
    /// leaves only Ohm's tools, a folder adds reading in it and whatever else the person allows, and Full Access adds
    /// all of Pi's own but, as with the other agents, no other MCP server's.
    static let extensionSource = """
        import { realpathSync } from "node:fs";
        import { homedir } from "node:os";
        import { resolve, sep } from "node:path";
        const access = process.env.OHM_PI_ACCESS;
        const folder = realpathSync(process.cwd());
        const isInside = (path) => {
          let place = resolve(folder, String(path ?? ".").replace(/^@/, "").replace(/^~(?=$|\\/)/, homedir()));
          try { place = realpathSync(place); } catch {}
          return place === folder || place.startsWith(folder + sep);
        };
        export default function (pi) {
          pi.on("tool_call", async ({ toolName, input }, ctx) => {
            if (toolName.startsWith("\(toolPrefix)")) return;
            const off = { block: true, reason: toolName + " is off in Ohm. Use Ohm's own tools." };
            if (access === "\(HarnessPermissionMode.guardMode.rawValue)" || /^mcp__|_mcp_resource/.test(toolName)) return off;
            if (access === "\(HarnessPermissionMode.fullAccess.rawValue)") return;
            if (["read", "grep", "find", "ls"].includes(toolName) && isInside(input?.path)) return;
            if (access !== "\(HarnessPermissionMode.askInFolder.rawValue)") return { block: true, reason: "Read only: you can read the folder and change nothing." };
            if (await ctx.ui.confirm("\(questionTitle)", JSON.stringify({ toolName, input }))) return;
            return { block: true, reason: "The user didn't allow this. Don't try it another way." };
          });
          if (!process.env.OHM_PI_MCP) return;
          if (!pi.registerMcpServer) throw new Error("Ohm needs Pi 0.99 or later. Run pi update.");
          pi.registerMcpServer("\(serverName)", {
            ...JSON.parse(process.env.OHM_PI_MCP),
            env: { OHM_MCP_NONCE: process.env.OHM_MCP_NONCE ?? "" },
            exposure: "direct",
            timeout: 86400, // A tool call can wait a day for the person's answer.
          });
        }
        """

    // MARK: - Variables

    public nonisolated let kind: HarnessKind = .pi
    public nonisolated let offers = HarnessOffers()
    private let executablePath: String
    private let ohmBinaryPath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private let extraEnvironment: [String: String]
    var warm: WarmSessionState<WarmSession>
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
            guard var session = try? harness.spawn(for: request, key: key, resumeID: resumeID) else { return nil }
            await harness.countSpawn()
            let clock = ActivityClock()
            let pid = session.child.pid
            let watchdog = clock.startWatchdog(timeoutSeconds: min(harness.idleTimeoutSeconds, 20.0)) {
                SubprocessLifecycle.terminateProcessGroup(pid: pid)
            }
            defer { watchdog.cancel() }
            do throws(CallError) {
                try await harness.prepare(&session, for: request, clock: clock)
                return session
            } catch {
                session.end()
                return nil
            }
        }
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        let key = WarmKey(request: request)
        guard let generation = await beginTurn(key: key) else { return AsyncStream { $0.finish() } }
        let resumeID = resumeID(for: request)
        let explicitResume = request.explicitResumeID
        let resumed = takeWarmSession(key: key) { explicitResume == nil || explicitResume == $0.state?.sessionId }
        let session: WarmSession
        do {
            session = try resumed ?? spawn(for: request, key: key, resumeID: resumeID)
        } catch {
            let reason = (error as? SubprocessLifecycle.SpawnError)?.reason ?? error.localizedDescription
            return AsyncStream { continuation in
                continuation.yield(.failed(message: "Pi couldn't start: \(reason)."))
                continuation.finish()
            }
        }
        if resumed == nil { countSpawn() }
        // The actor knows the process before any blocking read, so stop() can always end one that hangs.
        let turn = InterruptibleTurn(child: session.child)
        setTurn(turn, pid: session.child.pid)

        return AsyncStream { continuation in
            self.warm.streamTask = Task.detached {
                await self.run(
                    request, in: session, turn: turn, generation: generation, continuation: continuation)
            }
        }
    }

    private nonisolated func run(
        _ request: HarnessRequest, in started: WarmSession, turn: InterruptibleTurn, generation: Int,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async {
        var session = started
        let clock = ActivityClock()
        let watchdog = clock.watchTurn(request, pid: session.child.pid, timeoutSeconds: idleTimeoutSeconds)
        var outcome: HarnessEvent
        var canPark = false
        do throws(CallError) {
            try await prepare(&session, for: request, clock: clock)
            if request.persistSession, let state = session.state { await record(state.sessionId, for: request) }
            if let name = session.model?.name ?? session.model?.id { continuation.yield(.modelResolved(name)) }
            let isStale = session.expectsHistory && session.state?.messageCount == 0
            session.expectsHistory = false
            var message = (isStale ? request.withPrompt(request.fallbackPrompt) : request).userMessageForPersistentTurn
            // Only Full Access has slash commands. Pi reads one only at the very start.
            if message.hasPrefix("/"), request.effectivePermissionMode != .fullAccess { message = "\n" + message }
            if let command = request.commandParts {
                // A skill reads on past its name. Whatever follows another command's is taken as its arguments.
                let context = command.words.hasPrefix("/skill:") ? command.context : nil
                message = [command.words, context].compactMap(\.self).joined(separator: " \n\n")
            }

            var output = TurnOutput()
            var work = AgentWorkReader()
            func handle(_ record: [String: Any]) {
                for event in output.events(from: record) + work.pi(record) { continuation.yield(event) }
            }
            let answer = try await call(
                "prompt", ["message": message], on: &session, for: request, clock: clock, onEvent: handle)
            turn.allowInterrupt(["type": "abort"])
            // A slash command of Pi's own is done with its answer, and no run follows.
            if answer["disposition"] as? String != "handled" {
                while !output.isSettled { handle(try await next(from: &session, for: request, clock: clock)) }
            }
            if let usage = output.usage { continuation.yield(usage) }
            outcome = output.outcome
            canPark = request.persistSession
            // An extension can add a command at any time, and Pi doesn't say so.
            askForCommands(on: session)
        } catch {
            outcome = .failed(message: clock.timeoutMessage(agentName: "Pi") ?? error.message)
        }
        watchdog.cancel()
        let wasInterrupted = turn.wasInterrupted
        turn.settle()
        await clearTurn(turn)
        let isParked = canPark && session.isRunning ? await park(session, evenIfCancelled: wasInterrupted) : false
        if !isParked {
            session.end()
            await clearProcess(pid: session.child.pid)
        }
        await finishTurn(generation: generation, with: outcome, on: continuation)
    }

    private func record(_ sessionID: String, for request: HarnessRequest) {
        warm.savedSessionIDs[request.sessionID] = sessionID
        lastSessionID = sessionID
    }

    // MARK: - Actions - Spawning & Arguments

    private nonisolated func spawn(
        for request: HarnessRequest, key: WarmKey, resumeID: String?
    ) throws -> WarmSession {
        let directory = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-pi")
        do {
            let file = try SubprocessLifecycle.writePrivateFile(
                Data(Self.extensionSource.utf8), named: "ohm.ts", in: directory)
            let environment = Self.environment(
                for: request, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                extraEnvironment: extraEnvironment)
            let child = try SubprocessLifecycle.spawnPersistentChild(
                arguments: Self.buildArguments(
                    executablePath: executablePath, request: request, extensionPath: file.path, resumeID: resumeID,
                    environment: environment),
                environment: environment,
                workingDirectory: request.spawnDirectory
            ).get()
            return WarmSession(key: key, child: child, configDirectory: directory, expectsHistory: resumeID != nil)
        } catch {
            SubprocessLifecycle.removePrivateTempDir(directory)
            throw error
        }
    }

    /// The person's own Pi extensions load, since a model can come from one, but not in a Private Space, where their
    /// code would run on what it says. Guard gives them no tool to be called by, and Pi decides on its own whether it
    /// trusts a project.
    static func buildArguments(
        executablePath: String, request: HarnessRequest, extensionPath: String, resumeID: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        var args = [executablePath, "--mode", "rpc", "--extension", extensionPath]
        if let id = resumeID ?? (request.persistSession ? request.sessionID.uuidString : nil) {
            args += ["--session-id", id]
        } else {
            args.append("--no-session")
        }
        if request.policyContext.isPrivateSpace { args += ["--no-extensions", "--extension", "builtin:mcp"] }
        let isGuard = request.effectivePermissionMode == .guardMode
        // Only Full Access runs a project's own extensions.
        if !isGuard, request.effectivePermissionMode != .fullAccess { args.append("--no-approve") }
        if request.effectivePermissionMode == .readFolder {
            args += ["--tools", (["read", "grep", "find", "ls"] + ["\(toolPrefix)*"]).joined(separator: ",")]
        }
        if isGuard {
            args += request.hasOhmMCP ? ["--tools", "\(toolPrefix)*"] : ["--no-tools"]
            args += ["--no-skills", "--no-prompt-templates", "--no-approve"]
        }
        // Ohm's instructions have the folder's files, and more of them than Pi reads. Left out with them are the
        // person's own for Pi.
        args.append("--no-context-files")
        let instructions = [
            isGuard ? nil : personInstructions(in: agentFolder(in: environment)),
            request.staticResolvedSystemInstructions,
        ]
        .compactMap(\.self).joined(separator: "\n\n")
        if !instructions.isEmpty { args += [isGuard ? "--system-prompt" : "--append-system-prompt", instructions] }
        return args
    }

    /// What the person tells Pi in every folder.
    private static func personInstructions(in agentFolder: URL) -> String? {
        ["AGENTS.override.md", "AGENTS.md", "CLAUDE.md"].lazy
            .compactMap { try? String(contentsOf: agentFolder.appending(path: $0), encoding: .utf8) }.first
    }

    /// Where Pi keeps what is the person's.
    private static func agentFolder(in environment: [String: String]) -> URL {
        let path =
            HarnessDiscovery.expandTildePath(environment["PI_CODING_AGENT_DIR"]) ?? (NSHomeDirectory() + "/.pi/agent")
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    static func environment(
        for request: HarnessRequest, ohmBinaryPath: String, ohmMCPBaseArgs: [String],
        extraEnvironment: [String: String] = [:], base: [String: String]? = nil
    ) -> [String: String] {
        var environment = SubprocessLifecycle.loginEnvironment(base: base, nonce: request.mcpNonce)
        environment.merge(extraEnvironment) { $1 }
        environment["OHM_PI_ACCESS"] = request.effectivePermissionMode.rawValue
        environment["OHM_PI_MCP"] = request.mcpSocketPath.flatMap { socket in
            guard !socket.isEmpty else { return nil }
            let server: [String: Any] = ["command": ohmBinaryPath, "args": ohmMCPBaseArgs + ["--socket", socket]]
            return SubprocessLifecycle.jsonLine(server).map { String(decoding: $0, as: UTF8.self) }
        }
        return environment
    }

    // MARK: - Actions - RPC

    /// Asks a new process what it starts with, then sets the turn's model and effort where they differ.
    private nonisolated func prepare(
        _ session: inout WarmSession, for request: HarnessRequest, clock: ActivityClock
    ) async throws(CallError) {
        if session.state == nil {
            let state: State = try decoded(try await call("get_state", on: &session, for: request, clock: clock))
            session.state = state
            session.model = state.model
            askForCommands(on: session)
        }
        let named = request.model.flatMap { $0.isEmpty || $0 == "default" ? nil : $0 }
        if request.policyContext.isPrivateSpace {
            let models: Models = try decoded(
                try await call("get_available_models", on: &session, for: request, clock: clock))
            guard named.map({ name in models.models.contains { $0.reference == name } }) ?? !models.models.isEmpty
            else {
                throw CallError(
                    message: models.models.isEmpty
                        ? "Pi can't be used in a Private Space here: without its extensions, which stay off there, it has no model."
                        : "That model comes from a Pi extension, which stays off in a Private Space. Choose another model."
                )
            }
        }
        if let target = named ?? session.state?.model?.reference, target != session.model?.reference {
            let parts = target.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw CallError(message: "Pi has no model called \(target).") }
            session.model = try decoded(
                try await call(
                    "set_model", ["provider": parts[0], "modelId": parts[1]], on: &session, for: request, clock: clock))
            session.effort = nil
        }
        if session.effort != request.reasoningEffort {
            _ = try await call(
                "set_thinking_level", ["level": request.reasoningEffort.rawValue], on: &session, for: request,
                clock: clock)
            session.effort = request.reasoningEffort
        }
    }

    private nonisolated func askForCommands(on session: WarmSession) {
        guard session.key.permissionMode == .fullAccess else { return }
        _ = SubprocessLifecycle.writeJSONLine(["id": "offers", "type": "get_commands"], to: session.child.inWriteFD)
    }

    nonisolated func offer(
        in message: [String: Any], from _: SubprocessLifecycle.PersistentChild
    ) -> HarnessOffer? {
        guard message["type"] as? String == "response", message["command"] as? String == "get_commands" else {
            return nil
        }
        return .commands(from: (message["data"] as? [String: Any])?["commands"] as? [[String: Any]] ?? [])
    }

    /// Sends one command and reads until its answer, handing on every event that comes first.
    private nonisolated func call(
        _ command: String, _ fields: [String: Any] = [:], on session: inout WarmSession, for request: HarnessRequest,
        clock: ActivityClock, onEvent: ([String: Any]) -> Void = { _ in }
    ) async throws(CallError) -> [String: Any] {
        let id = "ohm-\(session.nextCommandID)"
        session.nextCommandID += 1
        // A process that is already gone says why on its way out, which `next` reads.
        _ = SubprocessLifecycle.writeJSONLine(
            fields.merging(["id": id, "type": command]) { $1 }, to: session.child.inWriteFD)
        while true {
            let record = try await next(from: &session, for: request, clock: clock)
            guard record["type"] as? String == "response", record["id"] as? String == id else {
                onEvent(record)
                continue
            }
            guard record["success"] as? Bool == true else {
                throw CallError(message: Self.plain(record["error"] as? String ?? "Pi refused \(command)."))
            }
            return record["data"] as? [String: Any] ?? [:]
        }
    }

    /// The next record. The question Ohm's own hook asks goes to the person. A dialog one of their extensions opens is
    /// dismissed, since nobody can see it.
    private nonisolated func next(
        from session: inout WarmSession, for request: HarnessRequest, clock: ActivityClock
    ) async throws(CallError) -> [String: Any] {
        while !Task.isCancelled, let line = session.readBuffer.next(from: session.child.outReadFD, clock: clock) {
            guard let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if hears(record, from: session.child, in: session.key.permissionMode) { continue }
            guard record["type"] as? String == "extension_ui_request" else { return record }
            if let id = record["id"], record["title"] as? String == Self.questionTitle {
                let isAllowed = await request.allows(
                    Self.approval(asked: record["message"] as? String ?? ""), clock: clock)
                _ = SubprocessLifecycle.writeJSONLine(
                    ["type": "extension_ui_response", "id": id, "confirmed": isAllowed], to: session.child.inWriteFD)
            } else if let id = record["id"], Self.dialogMethods.contains(record["method"] as? String ?? "") {
                _ = SubprocessLifecycle.writeJSONLine(
                    ["type": "extension_ui_response", "id": id, "cancelled": true], to: session.child.inWriteFD)
            }
        }
        throw CallError(
            message: session.readBuffer.didExceedLimit
                ? "Pi output line exceeded \(LineBuffer.maxIncompleteLineBytes) bytes"
                : session.child.stderr.annotate("Pi stopped before it answered"))
    }

    private nonisolated func decoded<Value: Decodable>(_ object: [String: Any]) throws(CallError) -> Value {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
            let value = try? JSONDecoder().decode(Value.self, from: data)
        else { throw CallError(message: "Pi answered in a way Ohm can't read. Run pi update.") }
        return value
    }

    /// What the hook's question is about.
    private static func approval(asked question: String) -> AgentApprovalRequest? {
        guard let call = OhmJSON.parseObject(question), let tool = call["toolName"] as? String else { return nil }
        let input = call["input"] as? [String: Any] ?? [:]
        return .ofOwnTool(
            tool, command: input["command"] as? String, path: input["path"] as? String,
            isReading: ["read", "grep", "find", "ls"].contains(tool),
            detail: [input["content"] as? String].compactMap(\.self)
                + (input["edits"] as? [[String: Any]] ?? []).flatMap {
                    [$0["oldText"] as? String, $0["newText"] as? String].compactMap(\.self)
                })
    }

    /// Pi's own advice names commands that only its terminal has.
    static func plain(_ message: String) -> String {
        message.contains("/login") || message.localizedCaseInsensitiveContains("no api key")
            ? "Sign in to Pi first: run `pi` in Terminal, then /login." : message
    }

    // MARK: - Actions - Model List

    /// The models Pi offers, its own default first, and that default's provider, from its answers to `listModelsInput`.
    static func listedModels(from output: String) -> (models: [HarnessListedModel], provider: String?)? {
        struct Answer: Decodable {
            struct Contents: Decodable {
                let models: [Model]?
                let model: Model?
                let thinkingLevel: String?
            }
            let data: Contents?
        }
        let decoder = JSONDecoder()
        let answers = output.split(whereSeparator: \.isNewline).compactMap {
            try? decoder.decode(Answer.self, from: Data($0.utf8)).data
        }
        guard let models = answers.lazy.compactMap(\.models).first else { return nil }
        let state = answers.first { $0.model != nil }
        let isShared = Set(models.map(\.provider)).count > 1
        let ordered = models.filter { $0 == state?.model } + models.filter { $0 != state?.model }
        return (
            ordered.map { model in
                let name = model.name ?? model.id
                return HarnessListedModel(
                    id: model.reference, name: isShared ? "\(name) (\(model.provider))" : name, summary: "",
                    fullName: model.id, efforts: model.efforts.map(\.rawValue), defaultEffort: state?.thinkingLevel)
            }, models.isEmpty ? nil : state?.model?.provider
        )
    }

    // MARK: - Actions - Stream Parsing

    /// `name` without what marks a tool as Ohm's own.
    static func plainToolName(_ name: String) -> String {
        name.hasPrefix(toolPrefix) ? String(name.dropFirst(toolPrefix.count)) : name
    }

    /// What a turn has said so far.
    struct TurnOutput {
        private(set) var isSettled = false
        private var finalText = ""
        private var stopReason = ""
        private var failure: String?
        private var tokens = (input: 0, output: 0, cost: 0.0)

        var usage: HarnessEvent? {
            guard tokens.input + tokens.output > 0 else { return nil }
            return .usage(
                inputTokens: tokens.input, outputTokens: tokens.output,
                costMicros: Int64((tokens.cost * 1_000_000).rounded()))
        }

        var outcome: HarnessEvent {
            if stopReason == "error" {
                return .failed(message: PiHarness.plain(failure ?? "Pi stopped with an error."))
            }
            if finalText.isEmpty, let reason = ["aborted": "cancelled", "length": "max_tokens"][stopReason] {
                return .failed(message: ACPHarness.emptyResponseFailureMessage(stopReason: reason, agentName: "Pi"))
            }
            return .completed(finalText: finalText)
        }

        mutating func events(from record: [String: Any]) -> [HarnessEvent] {
            let message = record["message"] as? [String: Any]
            let isAnswer = message?["role"] as? String == "assistant"
            switch record["type"] as? String {
            case "message_start" where isAnswer:
                finalText = ""
            case "message_update":
                let update = record["assistantMessageEvent"] as? [String: Any]
                guard let delta = update?["delta"] as? String, !delta.isEmpty else { break }
                if update?["type"] as? String == "thinking_delta" { return [.reasoningDelta(delta)] }
                guard update?["type"] as? String == "text_delta" else { break }
                finalText += delta
                return [.textDelta(delta)]
            case "message_end" where isAnswer:
                stopReason = message?["stopReason"] as? String ?? ""
                failure = message?["errorMessage"] as? String
                let usage = message?["usage"] as? [String: Any]
                tokens.input += ["input", "cacheRead", "cacheWrite"].reduce(0) { $0 + (usage?[$1] as? Int ?? 0) }
                tokens.output += usage?["output"] as? Int ?? 0
                tokens.cost += (usage?["cost"] as? [String: Any])?["total"] as? Double ?? 0
                let blocks = message?["content"] as? [[String: Any]] ?? []
                let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
                guard finalText.isEmpty, !text.isEmpty else { break }
                finalText = text
                return [.textDelta(text)]
            case "tool_execution_start":
                let (name, callID) = call(in: record)
                let input = record["args"] as? [String: Any]
                let detail = ClaudeCodeHarness.toolDetail(name: name, input: input)
                return [
                    .toolCallStarted(name: name, callID: callID),
                    .toolCallDetail(
                        callID: callID, kind: detail.kind, target: detail.target, count: detail.count,
                        intent: HarnessToolKind.intent(in: input)),
                ]
            case "tool_execution_end":
                let (name, callID) = call(in: record)
                let isError = record["isError"] as? Bool ?? false
                return [
                    .toolCallFinished(
                        name: name, callID: callID, isError: isError,
                        failure: isError ? HarnessEvent.failureText(record["result"]) : nil)
                ]
            case "agent_settled":
                isSettled = true
            default: break
            }
            return []
        }

        private func call(in record: [String: Any]) -> (name: String, callID: String) {
            let name = record["toolName"] as? String ?? "tool"
            return (PiHarness.plainToolName(name), record["toolCallId"] as? String ?? "")
        }
    }
}
