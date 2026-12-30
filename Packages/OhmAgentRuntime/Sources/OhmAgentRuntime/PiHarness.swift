import Foundation
import OhmCore

/// Transport D: Pi's own RPC mode (`pi --mode rpc`), one JSON record a line both ways. A small extension Ohm writes
/// for each process hands Pi Ohm's MCP server and holds Pi to the turn's permission mode.
public actor PiHarness: WarmSessionHarness {
    // MARK: - Types

    struct WarmKey: WarmSessionKey {
        // MARK: - Variables

        let process: HarnessProcessIdentity
        let sessionID: UUID?
        let isHandsFree: Bool
        let systemPrompt: String

        // MARK: - Initializers

        init(request: HarnessRequest) {
            process = request.processIdentity
            sessionID = request.persistSession ? request.sessionID : nil
            isHandsFree = request.policyContext.trustDialMode == .handsFree
            systemPrompt = request.staticResolvedSystemInstructions ?? ""
        }
    }

    struct Model: Decodable, Sendable, Equatable {
        let id: String
        let provider: String
        let name: String?
        let reasoning: Bool?
        let thinkingLevelMap: [String: String?]?

        var reference: String { "\(provider)/\(id)" }

        var efforts: [HarnessReasoningEffort] {
            guard reasoning == true else { return [.off] }
            // Pi supplies basic levels implicitly. A null entry removes a level.
            var levels: Set<HarnessReasoningEffort> = [.off, .minimal, .low, .medium, .high]
            guard let thinkingLevelMap else { return levels.sorted() }
            guard thinkingLevelMap.values.contains(where: { $0 != nil }) else { return [.off] }
            for (id, spelling) in thinkingLevelMap {
                guard let level = HarnessReasoningEffort(rawValue: id) else { continue }
                if spelling == nil { levels.remove(level) } else { levels.insert(level) }
            }
            return levels.isEmpty ? [.off] : levels.sorted()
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
        var expectsHistory: Bool
        var readBuffer = LineBuffer()
        var state: State?
        var model: Model?
        var effort: HarnessReasoningEffort?
        var nextCommandID = 1
    }

    private struct CallError: Error { let message: String }

    // MARK: - Static Variables

    private static var abortCommand: [String: Any] { ["type": "abort"] }
    static let serverName = "ohm_ask"
    static let toolPrefix = "mcp__\(serverName)__"
    static let listModelsArguments = ["--mode", "rpc", "--no-session", "--offline"]
    static let listModelsInput = Data("{\"type\":\"get_state\"}\n{\"type\":\"get_available_models\"}\n".utf8)
    private static let dialogMethods: Set<String> = ["select", "confirm", "input", "editor"]
    private static let readTools: Set<String> = ["read", "grep", "find", "ls"]
    private static let emptyStopReasons = ["aborted": "cancelled", "length": "max_tokens"]
    private static let questionTitle = "ohm-approval"

    /// Everything secret comes from the environment. Pi has no permission modes, so the hook is what keeps one: Guard
    /// leaves only Ohm's tools, a folder adds reading in it and whatever else the person allows, and Full Access adds
    /// all of Pi's own but, as with the other agents, no other MCP server's.
    static let extensionSource = """
        import { lstatSync, realpathSync } from "node:fs";
        import { homedir } from "node:os";
        import { dirname, join, resolve, sep } from "node:path";
        const access = process.env.OHM_PI_ACCESS;
        const folder = realpathSync(process.cwd());
        const canonicalize = (target) => {
          let cursor = target;
          const tail = [];
          while (true) {
            try {
              lstatSync(cursor);
              const real = realpathSync(cursor);
              return tail.length ? join(real, ...tail.reverse()) : real;
            } catch (err) {
              if (!err || err.code !== "ENOENT") return null;
              try {
                if (lstatSync(cursor).isSymbolicLink()) return null;
              } catch (lerr) {
                if (!lerr || lerr.code !== "ENOENT") return null;
              }
              const parent = dirname(cursor);
              if (parent === cursor) return null;
              tail.push(cursor.slice(parent.endsWith(sep) ? parent.length : parent.length + 1));
              cursor = parent;
            }
          }
        };
        const checkOne = (candidate, allowRoot) => {
          const expanded = resolve(folder, candidate.replace(/^~(?=$|\\/)/, homedir()));
          const place = canonicalize(expanded);
          if (!place) return false;
          return allowRoot ? (place === folder || place.startsWith(folder + sep)) : place.startsWith(folder + sep);
        };
        const isInside = (path, allowRoot = true) => {
          if (typeof path !== "string") return allowRoot && path == null;
          if (!path) return allowRoot;
          if (path !== path.trim()) return false;
          if (/^file:/i.test(path) || path.includes("://")) return false;
          const forms = (p) => {
            const nfd = p.normalize("NFD");
            return [p, p.replace(/ (AM|PM)\\./gi, "\\u202F$1."), nfd, p.replace(/'/g, "\\u2019"), nfd.replace(/'/g, "\\u2019")];
          };
          const variants = new Set(
            [path, path.replace(/^@/, "")]
              .flatMap((p) => [p, p.replace(/[\\u00A0\\u2000-\\u200A\\u202F\\u205F\\u3000]/g, " ")])
              .flatMap(forms)
          );
          for (const v of variants) {
            if (!v || /^file:/i.test(v) || v.includes("://") || !checkOne(v, allowRoot)) return false;
          }
          return true;
        };
        export default function (pi) {
          pi.on("tool_call", async ({ toolName, input }, ctx) => {
            if (toolName.startsWith("\(toolPrefix)")) return;
            const off = { block: true, reason: toolName + " is off in Ohm. Use Ohm's own tools." };
            if (access === "\(HarnessPermissionMode.guardMode.rawValue)" || /^mcp__|_mcp_resource/.test(toolName)) return off;
            if (access === "\(HarnessPermissionMode.fullAccess.rawValue)") return;
            if (["read", "grep", "find", "ls"].includes(toolName) && isInside(input?.path ?? ".", true)) return;
            if (access !== "\(HarnessPermissionMode.askInFolder.rawValue)") return { block: true, reason: "Read only: you can read the folder and change nothing." };
            if (["edit", "write"].includes(toolName) && typeof input?.path === "string" && isInside(input.path, false)) return;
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
    nonisolated let backgroundTasks = HarnessBackgroundTasks(stopsTogether: true)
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
        (self.executablePath, self.ohmBinaryPath, self.ohmMCPBaseArgs) = (executablePath, ohmBinaryPath, ohmMCPBaseArgs)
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
            let watchdog = Self.startPrewarmWatchdog(
                pid: session.child.pid, clock: clock, idleTimeout: harness.idleTimeoutSeconds)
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
        return await startTurn(
            for: request, key: key,
            canResume: { request.explicitResumeID == nil || request.explicitResumeID == $0.state?.sessionId },
            start: { generation, resumed, resumeID in
                let session: WarmSession
                do {
                    session = try resumed ?? spawn(for: request, key: key, resumeID: resumeID)
                } catch {
                    let reason = (error as? SubprocessLifecycle.SpawnError)?.reason ?? error.localizedDescription
                    return failedStream("Pi couldn't start: \(reason).")
                }
                if resumed == nil { countSpawn() }
                let turn = InterruptibleTurn(child: session.child)
                setTurn(turn, pid: session.child.pid)
                return installStream { continuation in
                    await self.run(request, in: session, turn: turn, generation: generation, continuation: continuation)
                }
            })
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
            let isUnrestricted =
                request.effectivePermissionMode == .fullAccess && request.policyContext.trustDialMode == .handsFree
            if message.hasPrefix("/"), !isUnrestricted { message = "\n" + message }
            if let command = request.commandParts {
                let context = command.words.hasPrefix("/skill:") ? command.context : nil
                message = context.map { "\(command.words) \n\n\($0)" } ?? command.words
            }
            var output = TurnOutput()
            var work = AgentWorkReader()
            func handle(_ record: [String: Any]) {
                for event in output.events(from: record) + work.pi(record) { continuation.yield(event) }
            }
            let answer = try await call(
                "prompt", ["message": message], on: &session, for: request, clock: clock, onEvent: handle)
            turn.allowInterrupt(Self.abortCommand)
            if answer["disposition"] as? String != "handled" {
                while !output.isSettled { handle(try await next(from: &session, for: request, clock: clock)) }
            }
            if let usage = output.usage { continuation.yield(usage) }
            outcome = output.outcome
            canPark = request.persistSession
            askForCommands(on: session)
        } catch {
            outcome = .failed(message: clock.timeoutMessage(agentName: "Pi") ?? error.message)
        }
        watchdog.cancel()
        await parkOrEnd(session, turn: turn, canPark: canPark)
        await finishTurn(generation: generation, with: outcome, on: continuation)
    }

    private func record(_ sessionID: String, for request: HarnessRequest) {
        warm.savedSessionIDs[request.sessionID] = sessionID
        lastSessionID = sessionID
    }

    // MARK: - Actions - Spawning & Arguments

    private nonisolated func spawn(for request: HarnessRequest, key: WarmKey, resumeID: String?) throws -> WarmSession {
        let directory = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-pi")
        do {
            let file = try SubprocessLifecycle.writePrivateFile(
                Data(Self.extensionSource.utf8), named: "ohm.ts", in: directory)
            let environment = Self.environment(
                for: request, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                extraEnvironment: extraEnvironment)
            let args = Self.buildArguments(
                executablePath: executablePath, request: request, extensionPath: file.path, resumeID: resumeID,
                environment: environment)
            let child = try SubprocessLifecycle.spawnPersistentChild(
                arguments: args, environment: environment, workingDirectory: request.spawnDirectory
            ).get()
            return WarmSession(key: key, child: child, configDirectory: directory, expectsHistory: resumeID != nil)
        } catch {
            SubprocessLifecycle.removePrivateTempDir(directory)
            throw error
        }
    }

    /// Loads user extensions outside Private Spaces; Guard disables tools, skills, templates, and approvals.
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
        let mode = request.effectivePermissionMode
        let isHandsFree = mode == .fullAccess && request.policyContext.trustDialMode == .handsFree
        let isGuard = mode == .guardMode
        if !isGuard, !isHandsFree { args.append("--no-approve") }
        if mode == .readFolder { args += ["--tools", "read,grep,find,ls,\(toolPrefix)*"] }
        if isGuard {
            args += request.hasOhmMCP ? ["--tools", "\(toolPrefix)*"] : ["--no-tools"]
            args += ["--no-skills", "--no-prompt-templates", "--no-approve"]
        }
        args.append("--no-context-files")
        let personal = isGuard ? nil : personInstructions(in: agentFolder(in: environment))
        let resolved = request.staticResolvedSystemInstructions
        let instructions =
            if let personal, let resolved { "\(personal)\n\n\(resolved)" } else { personal ?? resolved ?? "" }
        if !instructions.isEmpty { args += [isGuard ? "--system-prompt" : "--append-system-prompt", instructions] }
        return args
    }

    private static func personInstructions(in agentFolder: URL) -> String? {
        ["AGENTS.override.md", "AGENTS.md", "CLAUDE.md"].lazy
            .compactMap { try? String(contentsOf: agentFolder.appending(path: $0), encoding: .utf8) }.first
    }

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
        let isHandsFree =
            request.effectivePermissionMode == .fullAccess && request.policyContext.trustDialMode == .handsFree
        let piAccess: HarnessPermissionMode =
            if request.effectivePermissionMode == .fullAccess {
                isHandsFree ? .fullAccess : .askInFolder
            } else {
                request.effectivePermissionMode
            }
        environment["OHM_PI_ACCESS"] = piAccess.rawValue
        environment["OHM_PI_MCP"] = MCPSpec(
            command: ohmBinaryPath, baseArgs: ohmMCPBaseArgs, socketPath: request.mcpSocketPath, nonce: nil
        ).flatMap { spec in
            SubprocessLifecycle.jsonLine(["command": spec.command, "args": spec.args]).map {
                String(decoding: $0, as: UTF8.self)
            }
        }
        return environment
    }

    // MARK: - Actions - RPC

    private nonisolated func prepare(
        _ session: inout WarmSession, for request: HarnessRequest, clock: ActivityClock
    ) async throws(CallError) {
        if session.state == nil {
            let state: State = try decoded(try await call("get_state", on: &session, for: request, clock: clock))
            (session.state, session.model) = (state, state.model)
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
                        ? "Pi can't be used in a Private Space here: without its extensions, which stay off there, "
                            + "it has no model."
                        : "That model comes from a Pi extension, which stays off in a Private Space. "
                            + "Choose another model.")
            }
        }
        if let target = named ?? session.state?.model?.reference, target != session.model?.reference {
            let parts = target.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw CallError(message: "Pi has no model called \(target).") }
            let data = try await call(
                "set_model", ["provider": parts[0], "modelId": parts[1]], on: &session, for: request, clock: clock)
            session.model = try decoded(data)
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
        guard session.key.process.permissionMode == .fullAccess, session.key.isHandsFree else { return }
        _ = SubprocessLifecycle.writeJSONLine(["id": "offers", "type": "get_commands"], to: session.child.inWriteFD)
    }

    nonisolated func offer(in message: [String: Any], from _: SubprocessLifecycle.PersistentChild) -> HarnessOffer? {
        guard message["type"] as? String == "response", message["command"] as? String == "get_commands" else {
            return nil
        }
        return .commands(from: (message["data"] as? [String: Any])?["commands"] as? [[String: Any]] ?? [])
    }

    /// Without a prompt out, what Pi tells of a run belongs to no later one.
    nonisolated func hearsWhileParked(_ record: [String: Any], in session: WarmSession) -> Bool {
        if hears(record, in: session) { return true }
        let type = record["type"] as? String ?? ""
        if type == "agent_start" { backgroundTasks.beganUnaskedTurn(interrupt: Self.abortCommand) }
        return hearsJob(in: record) || !["response", "extension_ui_request"].contains(type)
    }

    /// Notes what `record` says of Pi's tools, and answers whether it is about one of an earlier turn.
    private nonisolated func hearsJob(in record: [String: Any]) -> Bool {
        guard let id = record["toolCallId"] as? String, !id.isEmpty else { return false }
        switch record["type"] as? String {
        // A call within another one ends with it.
        case "tool_execution_start" where record["parentToolCallId"] as? String == nil:
            let name = Self.plainToolName(record["toolName"] as? String ?? "tool")
            let command = (record["args"] as? [String: Any])?["command"] as? String
            let kind = name.lowercased() == "subagent" ? "subagent" : name
            backgroundTasks.callBegan(
                HarnessBackgroundJob(
                    id: id, title: command.map { HarnessToolKind.readableCommandTitle($0) } ?? name, kind: kind,
                    command: command, stop: Self.abortCommand))
            return false
        case "tool_execution_update":
            let blocks = (record["partialResult"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            let chunk = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if !chunk.isEmpty { backgroundTasks.update(id: id, appendingOutput: chunk) }
            return pendingBackgroundTasks.contains { $0.id == id }
        case "tool_execution_end":
            let blocks = (record["result"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return backgroundTasks.ended(
                id, outcome: record["isError"] as? Bool == true ? "failed" : "completed",
                output: blocks.compactMap { $0["text"] as? String }.joined(separator: "\n"))
        default: return pendingBackgroundTasks.contains { $0.id == id }
        }
    }

    private nonisolated func call(
        _ command: String, _ fields: [String: Any] = [:], on session: inout WarmSession, for request: HarnessRequest,
        clock: ActivityClock, onEvent: ([String: Any]) -> Void = { _ in }
    ) async throws(CallError) -> [String: Any] {
        let id = "ohm-\(session.nextCommandID)"
        session.nextCommandID += 1
        let message = fields.merging(["id": id, "type": command]) { $1 }
        _ =
            command == "prompt"
            ? writePrompt(message, to: session.child)
            : SubprocessLifecycle.writeJSONLine(message, to: session.child.inWriteFD)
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

    private nonisolated func next(
        from session: inout WarmSession, for request: HarnessRequest, clock: ActivityClock
    ) async throws(CallError) -> [String: Any] {
        while !Task.isCancelled, let line = await session.readBuffer.next(from: session.child.outReadFD, clock: clock) {
            guard let record = Self.parseJSONObject(line) else { continue }
            if hears(record, in: session) || hearsJob(in: record) { continue }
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
                ? Self.lineOverflowMessage(agent: "Pi")
                : session.child.stderr.annotate("Pi stopped before it answered"))
    }

    private nonisolated func decoded<Value: Decodable>(_ object: [String: Any]) throws(CallError) -> Value {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
            let value = try? JSONDecoder().decode(Value.self, from: data)
        else { throw CallError(message: "Pi answered in a way Ohm can't read. Run pi update.") }
        return value
    }

    private static func approval(asked question: String) -> AgentApprovalRequest? {
        guard let call = OhmJSON.parseObject(question), let tool = call["toolName"] as? String else { return nil }
        let input = call["input"] as? [String: Any] ?? [:]
        let detail = (input["content"] as? String).map { [$0] } ?? []
        let edits = (input["edits"] as? [[String: Any]] ?? []).flatMap {
            [$0["oldText"] as? String, $0["newText"] as? String].compactMap(\.self)
        }
        return .ofOwnTool(
            tool, command: input["command"] as? String, path: input["path"] as? String,
            isReading: readTools.contains(tool), detail: detail + edits)
    }

    static func plain(_ message: String) -> String {
        message.contains("/login") || message.localizedCaseInsensitiveContains("no api key")
            ? "Sign in to Pi first: run `pi` in Terminal, then /login." : message
    }

    // MARK: - Actions - Model List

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
        let current = state?.model?.reference
        let ordered = models.filter { $0.reference == current } + models.filter { $0.reference != current }
        let listed = ordered.map { model in
            let name = model.name ?? model.id
            return HarnessListedModel(
                id: model.reference, name: isShared ? "\(name) (\(model.provider))" : name, summary: "",
                fullName: model.id, efforts: model.efforts.map(\.rawValue),
                defaultEffort: model.reference == current ? state?.thinkingLevel : nil,
                isDefault: model.reference == current)
        }
        return (listed, models.isEmpty ? nil : state?.model?.provider)
    }

    // MARK: - Actions - Stream Parsing

    /// `input` with what a code tool of Pi's shows for the call, as `{name:"Check the folder"}`, as its intent.
    static func labelled(_ input: [String: Any]?) -> [String: Any]? {
        guard var input, input["intent"] == nil else { return input }
        let label =
            (input["display"] as? [String: Any])?["name"] as? String
            ?? (input["display"] as? String)?.firstMatch(of: /"?name"?\s*:\s*"([^"]+)"/).map { String($0.1) }
        input["intent"] = label
        return input
    }

    static func plainToolName(_ name: String) -> String {
        name.hasPrefix(toolPrefix) ? String(name.dropFirst(toolPrefix.count)) : name
    }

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
            if finalText.isEmpty, let reason = PiHarness.emptyStopReasons[stopReason] {
                return .failed(message: PiHarness.emptyResponseFailureMessage(stopReason: reason, agentName: "Pi"))
            }
            return .completed(finalText: finalText)
        }

        mutating func events(from record: [String: Any]) -> [HarnessEvent] {
            let message = record["message"] as? [String: Any]
            let isAnswer = message?["role"] as? String == "assistant"
            switch record["type"] as? String {
            case "message_start" where isAnswer: finalText = ""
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
                tokens.input +=
                    (usage?["input"] as? Int ?? 0) + (usage?["cacheRead"] as? Int ?? 0)
                    + (usage?["cacheWrite"] as? Int ?? 0)
                tokens.output += usage?["output"] as? Int ?? 0
                tokens.cost += (usage?["cost"] as? [String: Any])?["total"] as? Double ?? 0
                let blocks = message?["content"] as? [[String: Any]] ?? []
                let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
                guard let suffix = HarnessEvent.unseenSuffix(of: text, after: finalText) else { break }
                finalText = text
                return [.textDelta(suffix)]
            case "tool_execution_start":
                finalText = ""
                let (name, callID) = call(in: record)
                let input = PiHarness.labelled(record["args"] as? [String: Any])
                let detail = PiHarness.toolDetail(name: name, input: input)
                return PiHarness.toolEventPair(
                    started: true, name: name, callID: callID, kind: detail.kind, target: detail.target,
                    count: detail.count, input: input)
            case "tool_execution_end":
                let (name, callID) = call(in: record)
                let isError = record["isError"] as? Bool ?? false
                return [
                    .toolCallFinished(
                        name: name, callID: callID, isError: isError,
                        failure: isError ? HarnessEvent.failureText(record["result"]) : nil)
                ]
            case "agent_settled": isSettled = true
            default: break
            }
            return []
        }

        private func call(in record: [String: Any]) -> (name: String, callID: String) {
            let name = PiHarness.plainToolName(record["toolName"] as? String ?? "tool")
            return (
                HarnessToolKind.stepName(name, record["args"] as? [String: Any]), record["toolCallId"] as? String ?? ""
            )
        }
    }
}
