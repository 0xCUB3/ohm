import Darwin
import Foundation
import OhmCore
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

/// Transport B: Codex adapter supporting persistent `app-server` (`stdio://`) and `exec --json` fallback.
/// Spawns `codex` in its own process group (`POSIX_SPAWN_SETPGROUP`), parses JSONL events,
/// and supports `stop()` (`killpg` + reap) and warm-session idle hibernation.
public actor CodexHarness: WarmSessionHarness {
    // MARK: - Types

    typealias ToolDetail = (name: String, kind: HarnessToolKind, target: String?, count: Int?)

    struct WarmKey: WarmSessionKey {
        let permissionMode: HarnessPermissionMode
        let sandboxMode: CodexSandboxMode
        let approvalPolicy: String
        let workingDirPath: String
        let mcpSocketPath: String?
        let mcpNonce: String?
        let model: String?
        let baseInstructions: String?
        let persistSession: Bool
        let compactLimit: AskCompactionLimit?
        let mcpServers: String

        init(request: HarnessRequest) {
            permissionMode = request.effectivePermissionMode
            sandboxMode = request.codexSandboxMode
            approvalPolicy = CodexHarness.desiredApprovalPolicy(for: request)
            workingDirPath = request.spawnDirectory.path
            (mcpSocketPath, mcpNonce) = (request.mcpSocketPath, request.mcpNonce)
            (model, baseInstructions) = (request.model, request.staticResolvedSystemInstructions)
            persistSession = request.persistSession
            compactLimit = request.compactLimit
            mcpServers = OhmUserMCPServer.fingerprint(of: request.activeMCPServers)
        }
    }

    struct WarmSession: WarmAgentSession {
        let key: WarmKey
        let child: SubprocessLifecycle.PersistentChild
        let configDirectory: URL?
        var readBuffer: LineBuffer
        let threadID: String
        let resolvedModel: String?
        /// The person's MCP servers it was started with, as Codex names them.
        let mcpServers: Set<String>
        var nextRPCID = 3
        var didFallbackFromResume = false
    }

    private struct CatalogCacheEntry: Sendable {
        let stamp: String
        let catalogData: Data
    }

    private enum AppServerStartResult: Sendable {
        case started(WarmSession)
        case resumeFailed(String)
        case unsupported
        case failed(String)
    }

    private enum ServerStart: Sendable {
        case started(WarmSession)
        /// Codex has no app-server. `lostResume` says it also turned down the saved thread first.
        case unsupported(lostResume: Bool)
        case failed(String)
    }

    // MARK: - Static Variables

    static let unsupportedApprovalsMessage =
        "This version of Codex does not support interactive approvals via app-server. Update Codex, or choose Full Access."
    static let supportedApprovalMethods: Set<String> = [
        "item/commandExecution/requestApproval",
        "item/fileChange/requestApproval",
    ]
    /// The items that may go on past their turn.
    private static let jobItemTypes: Set<String> = ["commandExecution", "collabAgentToolCall", "dynamicToolCall"]
    private static let terminalsRequestID = "ohm-terminals"
    private static let unsupportedAppServerPatterns = [
        "unrecognized subcommand", "unknown subcommand", "unknown command", "invalid choice", "invalid subcommand",
        "no such subcommand", "unexpected argument",
    ]
    private static let primaryAuthErrorPatterns = [
        "not logged in", "authentication required", "not authenticated", "unauthenticated", "invalid api key",
        "api key is invalid", "unauthorized",
    ]
    private static let stderrAuthErrorPatterns = [
        "codex login", "not logged in", "invalid openai api key", "invalid api key", "api key is invalid",
    ]
    private static let jsonDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
    private static let catalogCache = Mutex<CatalogCacheEntry?>(nil)
    private static let supportedFeaturesCache = Mutex<[String: Set<String>]>([:])

    /// How Codex's model catalog describes its small models.
    static let smallTier = HarnessSmallTier(
        signs: ["affordable", "low-cost", "cheap", "small", "easier", "simple"], agingSigns: ["legacy", "previous"])
    /// Codex features and context blocks that only serve a local coding agent.
    static let leanDisabledFeatures = [
        "shell_tool", "apps", "browser_use", "skill_search", "multi_agent", "sleep_tool", "view_image",
        "image_generation", "plugins", "hooks", "codex_hooks", "connectors",
    ]
    /// Long-standing feature flags safe to disable when `codex features list` is unavailable.
    static let fallbackLeanDisabledFeatures = ["shell_tool", "apps", "browser_use", "multi_agent", "plugins"]
    static let leanConfigOverrides = [
        "project_doc_max_bytes=0", "web_search=\"disabled\"", "skills.include_instructions=false",
        "include_permissions_instructions=false", "include_apps_instructions=false",
        "include_collaboration_mode_instructions=false",
    ]
    static let reasoningSummaryOverride = "model_reasoning_summary=\"auto\""
    static let optionalAppServerConfigOverrides = ["thread_unload_delay_secs=0"]

    // MARK: - Variables

    public nonisolated let kind: HarnessKind = .codex
    public nonisolated let offers = HarnessOffers()
    nonisolated let backgroundTasks = HarnessBackgroundTasks()
    private let executablePath: String
    private let nativePackageRoot: String?
    private let mode: CodexTransportMode
    private let ohmBinaryPath: String
    private let ohmMCPBaseArgs: [String]
    private let idleTimeoutSeconds: TimeInterval
    private let extraEnvironment: [String: String]
    private let codexHome: URL
    private let liveHandshakePID = LivePIDBox()
    var warm: WarmSessionState<WarmSession>
    /// The thread a later run can go on with: the running turn's, or the last one's.
    public private(set) var lastSessionID: String?

    public func canResumeSession(sessionID: UUID) async -> Bool {
        warm.turn != nil || warm.savedSessionIDs[sessionID] != nil
    }

    // MARK: - Initializers

    public init(
        executablePath: String, mode: CodexTransportMode = .execJSON, ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"], idleTimeoutSeconds: TimeInterval = 180.0,
        warmIdleTimeoutSeconds: TimeInterval = 600.0, spareWarmIdleTimeoutSeconds: TimeInterval = 90.0,
        extraEnvironment: [String: String] = [:]
    ) {
        let native = Self.resolveNativeExecutable(executablePath)
        self.executablePath = native?.binary ?? executablePath
        self.nativePackageRoot = native?.packageRoot
        self.mode = mode
        self.ohmBinaryPath = ohmBinaryPath
        self.ohmMCPBaseArgs = ohmMCPBaseArgs
        self.idleTimeoutSeconds = max(1.0, idleTimeoutSeconds)
        self.extraEnvironment = extraEnvironment
        codexHome = Self.codexHomeURL(extraEnvironment: extraEnvironment)
        warm = WarmSessionState(idleTimeout: warmIdleTimeoutSeconds, spareIdleTimeout: spareWarmIdleTimeoutSeconds)
    }

    // MARK: - Actions - Lifecycle

    public func prewarm(request: HarnessRequest) async {
        // The person's MCP servers don't start before they have asked for something.
        guard usesAppServer(for: request), request.persistSession, warm.streamTask == nil,
            request.activeMCPServers.isEmpty
        else { return }
        let key = WarmKey(request: request)
        let resumeID = resumeID(for: request)
        let explicitResume = request.explicitResumeID
        await prewarm(
            key: key, where: { explicitResume == nil || explicitResume == $0.threadID },
            start: { harness in
                guard case .started(let session) = await harness.startServer(for: request, key: key, resumeID: resumeID)
                else { return nil }
                return session
            })
    }

    func endHandshake() { liveHandshakePID.takeAndTerminate() }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        let key = WarmKey(request: request)
        guard let generation = await beginTurn(key: key) else { return AsyncStream { $0.finish() } }
        let resumeID = resumeID(for: request)
        let explicitResume = request.explicitResumeID
        lastSessionID = nil
        let resumed = takeWarmSession(key: key) { explicitResume == nil || explicitResume == $0.threadID }
        return AsyncStream { continuation in
            warm.streamTask = Task.detached { [weak self] in
                guard let self else {
                    resumed?.end()
                    continuation.finish()
                    return
                }
                await self.runTurn(
                    request, key: key, resumed: resumed, resumeID: resumeID, generation: generation,
                    continuation: continuation)
            }
        }
    }

    /// Whether `request` runs in an app-server. It follows the commands the person always allows in Codex, even out of
    /// the sandbox, and only `codex exec` can leave those rules out, as Read only needs.
    private nonisolated func usesAppServer(for request: HarnessRequest) -> Bool {
        mode == .appServer && request.effectivePermissionMode != .readFolder
    }

    /// Runs the turn in an app-server, `resumed` or a new one, or in `codex exec` when Codex has none.
    private nonisolated func runTurn(
        _ original: HarnessRequest, key: WarmKey, resumed: WarmSession?, resumeID savedResumeID: String?,
        generation: Int, continuation: AsyncStream<HarnessEvent>.Continuation
    ) async {
        var (session, resumeID) = (resumed, savedResumeID)
        if session == nil, usesAppServer(for: original) {
            switch await startServer(for: original, key: key, resumeID: resumeID) {
            case .started(let started): session = started
            case .unsupported(let lostResume): if lostResume { resumeID = nil }
            case .failed(let message):
                return await finishTurn(
                    generation: generation, with: .failed(message: Self.formatAppServerFailureMessage(message)),
                    on: continuation)
            }
            if session == nil, key.approvalPolicy == "on-request" {
                return await finishTurn(
                    generation: generation, with: .failed(message: Self.unsupportedApprovalsMessage), on: continuation)
            }
        }
        let request =
            (session?.didFallbackFromResume ?? (resumeID != savedResumeID))
            ? original.withPrompt(original.fallbackPrompt) : original
        if let session {
            await runServerTurn(request, in: session, generation: generation, continuation: continuation)
        } else {
            await runExecTurn(request, resumeID: resumeID, generation: generation, continuation: continuation)
        }
    }

    private nonisolated func runServerTurn(
        _ request: HarnessRequest, in kept: WarmSession, generation: Int,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async {
        var session = kept
        session.didFallbackFromResume = false
        let sink = SteerableEventSink(continuation)
        let turn = InterruptibleTurn(child: session.child)
        await setTurn(turn, pid: session.child.pid)
        await setLastSessionID(session.threadID)
        let result = await runAppServerTurn(in: &session, request: request, turn: turn, sink: sink)
        guard result.didDispatch else {
            let message = session.child.stderr.annotate("Codex app-server exited before starting the turn")
            await parkOrEnd(session, turn: turn, canPark: false)
            await setLastSessionID(nil)
            sink.yield(.failed(message: Self.formatAppServerFailureMessage(message)))
            await clearStreamTask(generation: generation)
            sink.finish()
            return
        }
        await saveThread(session.threadID, for: request)
        let canPark =
            (result.succeeded || (turn.wasInterrupted && result.sawTurnCompleted))
            && !Task.isCancelled && request.persistSession
        await parkOrEnd(session, turn: turn, canPark: canPark)
        await clearStreamTask(generation: generation)
        sink.finish()
    }

    /// Runs the turn in a `codex exec` process that ends with it.
    private nonisolated func runExecTurn(
        _ original: HarnessRequest, resumeID: String?, generation: Int,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async {
        if Task.isCancelled { return await finishTurn(generation: generation, with: nil, on: continuation) }
        // `codex exec` keeps the system instructions prefix it started with, so resumed turns never rewrite it.
        if resumeID == nil { await noteTold(original) }
        let request = await telling(original)
        var profile: CodexLeanProfile?
        if request.usesLeanProfile, resumeID == nil,
            let (dir, written) = try? Self.writeLeanProfile(
                instructions: request.staticResolvedSystemInstructions ?? "", codexHome: codexHome)
        {
            profile = written
            await setTurnConfigDirectory(dir)
        }
        let spawned = SubprocessLifecycle.spawnJSONLChild(
            arguments: Self.buildArguments(
                executablePath: executablePath, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                request: request, leanProfile: profile, overrideResumeID: resumeID ?? "",
                packageRoot: nativePackageRoot, extraEnvironment: extraEnvironment, codexHome: codexHome),
            environment: Self.childEnvironment(
                nonce: request.mcpNonce, packageRoot: nativePackageRoot, extraEnvironment: extraEnvironment),
            workingDirectory: request.spawnDirectory)
        guard case .success(let (pid, handle)) = spawned else {
            if case .failure(let error) = spawned {
                await finishTurn(
                    generation: generation, with: .failed(message: "posix_spawn failed for codex (\(error.status))"),
                    on: continuation)
            }
            return
        }
        await recordSpawn(pid: pid)
        var (turnState, work, sawFailure) = (AppServerTurnState(), AgentWorkReader(), false)
        var (threadID, rawTail): (String?, String) = (nil, "")
        let clock = ActivityClock()
        let watchdog = clock.watchTurn(request, pid: pid, timeoutSeconds: idleTimeoutSeconds)
        let sawTurnCompleted = await SubprocessLifecycle.pumpLines(
            from: handle, clock: clock,
            onOverflow: { limit in
                if !Task.isCancelled, !sawFailure {
                    continuation.yield(.failed(message: "codex output line exceeded \(limit) bytes"))
                }
                sawFailure = true
            },
            onLine: { line in
                guard let obj = Self.parseJSONObject(line) else {
                    let raw = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !raw.isEmpty, !raw.hasPrefix("{") { rawTail = raw }
                    return false
                }
                if let id = Self.threadID(from: obj) { threadID = id }
                for event in Self.events(from: obj, state: &turnState) + work.codexExec(obj) {
                    if case .failed = event { sawFailure = true }
                    continuation.yield(event)
                }
                return (obj["type"] as? String) == "turn.completed"
            })
        await saveThread(threadID ?? resumeID, for: request)
        let completed = sawTurnCompleted && !Task.isCancelled && !sawFailure
        await noteTold(request, ifHeard: completed)
        if completed {
            continuation.yield(.completed(finalText: turnState.finalText))
        } else if !Task.isCancelled, !sawFailure {
            var status: Int32 = 0
            var waitResult: pid_t
            repeat { waitResult = waitpid(pid, &status, 0) } while waitResult < 0 && errno == EINTR
            let failure =
                clock.timeoutMessage(agentName: "Codex")
                ?? Self.exitFailureMessage(
                    waitResult: waitResult, status: status, waitErrno: errno, stderrTail: rawTail)
            continuation.yield(failure.map(HarnessEvent.failed) ?? .completed(finalText: turnState.finalText))
        }
        watchdog.cancel()
        await finishOneShot(pid: pid, generation: generation, succeeded: completed, continuation: continuation)
    }

    // MARK: - Mutators

    private func setLastSessionID(_ id: String?) { lastSessionID = id }

    private func saveThread(_ id: String?, for request: HarnessRequest) {
        guard let id else { return }
        lastSessionID = id
        if request.persistSession { warm.savedSessionIDs[request.sessionID] = id }
    }

    // MARK: - Actions - Features

    public static func resolvedExecutablePath(_ path: String) -> String {
        resolveNativeExecutable(path)?.binary ?? path
    }

    static func parseSupportedFeatures(from output: String) -> Set<String> {
        Set(
            output.split(whereSeparator: \.isNewline).compactMap { line in
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard let name = parts.first, !name.isEmpty, parts.count < 2 || parts[1].lowercased() != "removed"
                else { return nil }
                return String(name)
            })
    }

    static func effectiveDisabledFeatures(supportedFeatures: Set<String>?) -> [String] {
        guard let supportedFeatures, !supportedFeatures.isEmpty else { return fallbackLeanDisabledFeatures }
        return leanDisabledFeatures.filter(supportedFeatures.contains)
    }

    static func supportedFeatures(
        forExecutable executablePath: String, packageRoot: String? = nil, extraEnvironment: [String: String] = [:]
    ) -> Set<String>? {
        guard let expanded = HarnessDiscovery.expandTildePath(resolvedExecutablePath(executablePath)),
            FileManager.default.isExecutableFile(atPath: expanded)
        else { return nil }
        let cacheKey = SubprocessLifecycle.fileStatStamp(expanded) ?? expanded
        if let cached = supportedFeaturesCache.withLock({ $0[cacheKey] }) { return cached.isEmpty ? nil : cached }
        let env = childEnvironment(nonce: nil, packageRoot: packageRoot, extraEnvironment: extraEnvironment)
        let parsed: Set<String> = {
            guard
                let result = try? HarnessDiscovery.probe(
                    executable: expanded, arguments: ["features", "list"], environment: env, timeoutSeconds: 2.0),
                !result.output.isEmpty
            else { return [] }
            return parseSupportedFeatures(from: result.output)
        }()
        supportedFeaturesCache.withLock { $0[cacheKey] = parsed }
        return parsed.isEmpty ? nil : parsed
    }

    // MARK: - Actions - App-Server Lifecycle & Turn Execution

    private static func childEnvironment(
        nonce: String?, packageRoot: String?, extraEnvironment: [String: String]
    ) -> [String: String] {
        var environment = SubprocessLifecycle.loginEnvironment(nonce: nonce)
        environment.merge(extraEnvironment) { $1 }
        if let packageRoot {
            environment["CODEX_MANAGED_PACKAGE_ROOT"] = packageRoot
            if !environment.keys.contains(where: { $0.hasPrefix("CODEX_MANAGED_BY_") }) {
                environment["CODEX_MANAGED_BY_NPM"] = "1"
            }
        }
        return environment
    }

    static func isUnsupportedAppServerError(_ message: String) -> Bool {
        message.lowercased().contains("app-server") && containsAny(message, unsupportedAppServerPatterns)
    }

    static func isAuthError(_ message: String) -> Bool {
        let marker = message.range(of: ". stderr: ")
        let primary = String(marker.map { message[..<$0.lowerBound] } ?? message[...])
        return containsAny(primary, primaryAuthErrorPatterns)
            || marker.map { containsAny(String(message[$0.upperBound...]), stderrAuthErrorPatterns) } == true
    }

    static func formatAppServerFailureMessage(_ message: String) -> String {
        isAuthError(message) ? "Sign in to Codex with `codex login` or check Settings → Providers." : message
    }

    /// Starts an app-server on the thread named `resumeID`, or on a new one when Codex no longer has it.
    private nonisolated func startServer(
        for request: HarnessRequest, key: WarmKey, resumeID: String?
    ) async -> ServerStart {
        var result = await spawnAppServer(for: request, key: key, resumeThreadID: resumeID)
        var lostResume = false
        if case .resumeFailed = result, !Task.isCancelled {
            lostResume = true
            await forgetSession(request.sessionID)
            result = await spawnAppServer(for: request, key: key, resumeThreadID: nil)
        }
        switch result {
        case .started(var session):
            session.didFallbackFromResume = lostResume
            await countSpawn()
            return .started(session)
        case .unsupported:
            return .unsupported(lostResume: lostResume)
        case .failed(let message), .resumeFailed(let message):
            return .failed(message)
        }
    }

    private nonisolated func spawnAppServer(
        for request: HarnessRequest, key: WarmKey, resumeThreadID: String?
    ) async -> AppServerStartResult {
        let catalog = request.usesLeanProfile ? Self.writeLeanModelCatalog(codexHome: codexHome) : nil
        let spawned = SubprocessLifecycle.spawnPersistentChild(
            arguments: Self.appServerArguments(
                executablePath: executablePath, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                request: request, modelCatalogPath: catalog?.1, packageRoot: nativePackageRoot,
                extraEnvironment: extraEnvironment, codexHome: codexHome),
            environment: Self.childEnvironment(
                nonce: request.mcpNonce, packageRoot: nativePackageRoot, extraEnvironment: extraEnvironment),
            workingDirectory: request.spawnDirectory)
        guard case .success(let child) = spawned else {
            if let directory = catalog?.0 { SubprocessLifecycle.removePrivateTempDir(directory) }
            if case .failure(let error) = spawned { return .failed("posix_spawn failed for codex (\(error.status))") }
            return .failed("posix_spawn failed for codex")
        }
        liveHandshakePID.set(child.pid)
        defer { liveHandshakePID.clear(ifMatching: child.pid) }
        var buffer = LineBuffer()
        let clock = ActivityClock()
        let watchdog = Self.startPrewarmWatchdog(pid: child.pid, clock: clock, idleTimeout: idleTimeoutSeconds)
        defer { watchdog.cancel() }
        func abort(_ message: String) -> AppServerStartResult {
            SubprocessLifecycle.closeAndReap(child)
            if let directory = catalog?.0 { SubprocessLifecycle.removePrivateTempDir(directory) }
            return .failed(clock.timeoutMessage(agentName: "Codex") ?? child.stderr.annotate(message))
        }
        func call(_ method: String, id: Int, _ params: [String: Any], failure: String? = nil) async
            -> ([String: Any]?, String?)
        {
            guard SubprocessLifecycle.writeJSONLine(Self.rpc(id, method: method, params: params), to: child.inWriteFD)
            else { return (nil, nil) }
            while !Task.isCancelled, let line = await buffer.next(from: child.outReadFD, clock: clock) {
                guard let obj = Self.parseJSONObject(line), obj["id"] as? Int == id else { continue }
                if let error = obj["error"] {
                    return (nil, (error as? [String: Any])?["message"] as? String ?? failure ?? "\(method) failed")
                }
                return (obj["result"] as? [String: Any] ?? [:], nil)
            }
            return (nil, nil)
        }
        if Task.isCancelled { return abort("Cancelled") }
        let greeting = await call(
            "initialize", id: 1,
            [
                "clientInfo": ["name": "ohm", "title": "Ohm", "version": "1.0.0"],
                "capabilities": ["experimentalApi": true],
            ],
            failure: "codex app-server initialize failed")
        guard greeting.0 != nil else {
            let failure = abort(greeting.1 ?? "codex app-server exited before initialize response")
            if case .failed(let message) = failure, Self.isUnsupportedAppServerError(message) { return .unsupported }
            return failure
        }
        guard
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "method": "initialized", "params": [:]], to: child.inWriteFD)
        else { return abort("codex app-server exited after initialize") }
        let mcpTables = Self.mcpTables(for: request, codexHome: codexHome)
        let (method, params) = Self.appServerThreadParams(
            request: request, baseInstructions: key.baseInstructions, resumeThreadID: resumeThreadID,
            mcpTables: mcpTables)
        let opened = await call(method, id: 2, params)
        if let error = opened.1, method == "thread/resume" {
            _ = abort(error)
            return .resumeFailed(error)
        }
        let thread = opened.0?["thread"] as? [String: Any]
        guard let threadID = thread?["id"] as? String, !threadID.isEmpty else {
            return abort(opened.1 ?? "codex app-server exited before \(method) response")
        }
        let model = ((opened.0?["model"] as? String) ?? (thread?["model"] as? String))
            .flatMap(SubprocessLifecycle.sanitizedNonEmpty)
        if request.effectivePermissionMode == .fullAccess { Self.askForSkills(on: child) }
        return .started(
            WarmSession(
                key: key, child: child, configDirectory: catalog?.0, readBuffer: buffer, threadID: threadID,
                resolvedModel: model, mcpServers: Set(mcpTables.keys)))
    }

    private static func askForSkills(on child: SubprocessLifecycle.PersistentChild) {
        _ = SubprocessLifecycle.writeJSONLine(rpc("ohm-skills", method: "skills/list"), to: child.inWriteFD)
    }

    nonisolated func offer(
        in message: [String: Any], from child: SubprocessLifecycle.PersistentChild
    ) -> HarnessOffer? {
        let params = message["params"] as? [String: Any]
        switch message["method"] as? String {
        case "skills/changed":
            Self.askForSkills(on: child)
            return nil
        case "thread/prediction/updated":
            return .suggestion(from: (params?["result"] as? [String: Any])?["text"] as? String)
        default:
            guard message["id"] as? String == "ohm-skills",
                let folders = (message["result"] as? [String: Any])?["data"] as? [[String: Any]]
            else { return nil }
            return .commands(from: folders.flatMap { $0["skills"] as? [[String: Any]] ?? [] })
        }
    }

    /// Without a turn out, whatever Codex tells of its threads belongs to no later one.
    nonisolated func hearsWhileParked(_ message: [String: Any], in session: WarmSession) -> Bool {
        if hears(message, in: session) || hearsJob(in: message, ofThread: session.threadID) { return true }
        guard let method = message["method"] as? String else { return message["id"] is String }
        let params = message["params"] as? [String: Any]
        if method == "turn/started", let turnID = Self.turnID(in: params) {
            backgroundTasks.beganUnaskedTurn(interrupt: Self.interruptRequest(turnID, inThread: session.threadID))
        }
        return message["id"] == nil
    }

    /// Notes what `message` says of the commands and subagents thread `threadID` runs, and answers whether it says
    /// nothing else to a turn of that thread. A subagent has a thread of its own, which the same Codex tells of.
    private nonisolated func hearsJob(in message: [String: Any], ofThread threadID: String) -> Bool {
        if message["id"] as? String == Self.terminalsRequestID {
            let list = message["result"] as? [String: Any]
            if let terminals = list?["data"] as? [[String: Any]], !(list?["nextCursor"] is String) {
                let live = Set(terminals.compactMap { $0["itemId"] as? String })
                backgroundTasks.forget { $0.kind == "commandExecution" && !live.contains($0.id) }
            }
            return true
        }
        guard message["id"] == nil, let params = message["params"] as? [String: Any] else { return false }
        let thread = params["threadId"] as? String ?? threadID
        let item = params["item"] as? [String: Any]
        switch (message["method"] as? String, thread == threadID) {
        case ("turn/started", false):
            backgroundTasks.callBegan(
                HarnessBackgroundJob(
                    id: thread, title: "Subagent", kind: "subagent",
                    stop: Self.turnID(in: params).map { Self.interruptRequest($0, inThread: thread) }))
            return true
        case ("turn/completed", false):
            let turn = params["turn"] as? [String: Any]
            let outcome = turn?["status"] as? String ?? "completed"
            let wasInterrupted = ["interrupted", "cancelled"].contains(outcome.lowercased())
            let answer = (turn?["items"] as? [[String: Any]])?.last { $0["type"] as? String == "agentMessage" }
            backgroundTasks.ended(
                thread, outcome: outcome, summary: answer?["text"] as? String,
                wasStopped: wasInterrupted, suppressWake: wasInterrupted)
            return true
        case ("item/started", true):
            if let job = item.flatMap({ Self.job(from: $0, inThread: threadID) }) { backgroundTasks.callBegan(job) }
            return false
        case ("item/commandExecution/outputDelta", true):
            if let id = params["itemId"] as? String, let chunk = params["delta"] as? String, !chunk.isEmpty {
                backgroundTasks.update(id: id, appendingOutput: chunk)
            }
            return false
        case ("item/completed", true):
            guard let item, let id = item["id"] as? String else { return false }
            return backgroundTasks.ended(
                id, outcome: item["status"] as? String ?? "completed", exitCode: item["exitCode"] as? Int,
                output: item["aggregatedOutput"] as? String)
        default: return false
        }
    }

    private static func job(from item: [String: Any], inThread threadID: String) -> HarnessBackgroundJob? {
        guard let id = item["id"] as? String, let type = item["type"] as? String else { return nil }
        if isSubAgentActivity(type), (item["kind"] as? String)?.lowercased() == "started",
            let thread = item["agentThreadId"] as? String
        {
            return HarnessBackgroundJob(id: thread, title: subAgentName(from: item), kind: "subagent", stop: nil)
        }
        guard jobItemTypes.contains(type), item["status"] as? String ?? "inProgress" == "inProgress" else { return nil }
        let rawCommand = item["command"] as? String
        let title =
            rawCommand.map { HarnessToolKind.readableCommandTitle($0) }
            ?? codexToolDetail(itemType: type, item: item)?.target ?? item["tool"] as? String
        let stop = (item["processId"] as? String).map {
            rpc(
                "ohm-stop", method: "thread/backgroundTerminals/terminate",
                params: ["threadId": threadID, "processId": $0])
        }
        let kind = type == "collabAgentToolCall" ? "subagent" : type
        return HarnessBackgroundJob(id: id, title: title, kind: kind, command: rawCommand, stop: stop)
    }

    private static func turnID(in params: [String: Any]?) -> String? {
        SubprocessLifecycle.sanitizedNonEmpty(
            (params?["turn"] as? [String: Any])?["id"] as? String ?? params?["turnId"] as? String)
    }

    private static func interruptRequest(_ turnID: String, inThread threadID: String) -> [String: Any] {
        rpc("ohm-interrupt", method: "turn/interrupt", params: ["threadId": threadID, "turnId": turnID])
    }

    static func desiredApprovalPolicy(for request: HarnessRequest) -> String {
        let mode = request.effectivePermissionMode
        let asks =
            request.codexSandboxMode == .workspaceWrite
            || mode == .askInFolder
            || (mode == .guardMode && !request.policyContext.isPrivateSpace
                && request.policyContext.trustDialMode != .look)
        return asks && request.policyContext.approvalHandler != nil ? "on-request" : "never"
    }

    /// The call Codex asks about when a tool of one of `servers`, which this session was given, needs the person's
    /// approval. A question a server asks for itself isn't one.
    static func mcpToolApproval(in params: [String: Any]?, servers: Set<String>) -> AgentApprovalRequest? {
        guard let params, let meta = params["_meta"] as? [String: Any],
            meta["codex_approval_kind"] as? String == "mcp_tool_call",
            let server = params["serverName"] as? String, servers.contains(server)
        else { return nil }
        let tool = (meta["tool_name"] as? String).map { "mcp__\(server)__\($0)" } ?? server
        let summary = sanitizedNonEmpty(params["message"] as? String) ?? "Use \(server)"
        return .ofMCPTool(tool, summary: summary, arguments: meta["tool_params"])
    }

    private static func isOhmMCPApproval(_ params: [String: Any]?) -> Bool {
        guard let params else { return false }
        return ["server", "serverName", "ServerName"].contains {
            (params[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "ohm"
        }
    }

    static func sanitizedNonEmpty(_ raw: String?) -> String? {
        raw.flatMap { SubprocessLifecycle.sanitizedNonEmpty(ApprovalTextSanitizer.sanitize($0)) }
    }

    private static func extractCommand(from params: [String: Any]?) -> String? {
        guard let params else { return nil }
        for key in ["command", "argv", "parsedCmd"] {
            let raw: String? =
                switch params[key] {
                case let s as String: s
                case let list as [String]: list.joined(separator: " ")
                case let dict as [String: Any]:
                    (dict["cmd"] as? String) ?? (dict["command"] as? String)
                        ?? (dict["argv"] as? [String])?.joined(separator: " ")
                case let dicts as [[String: Any]]:
                    dicts.compactMap { sanitizedNonEmpty(($0["cmd"] as? String) ?? ($0["command"] as? String)) }
                        .joined(separator: " && ")
                default: nil
                }
            if let clean = sanitizedNonEmpty(raw) { return clean }
        }
        return nil
    }

    private static func extractFileChanges(from params: [String: Any]?) -> [String] {
        guard let params else { return [] }
        var items: [String] = []
        var seen: Set<String> = []
        func add(_ value: String?) {
            if let clean = sanitizedNonEmpty(value), seen.insert(clean).inserted { items.append(clean) }
        }
        for key in ["changes", "files"] {
            switch params[key] {
            case let dicts as [[String: Any]]:
                for entry in dicts {
                    guard let path = sanitizedNonEmpty((entry["path"] as? String) ?? (entry["filePath"] as? String))
                    else { continue }
                    add(
                        sanitizedNonEmpty((entry["kind"] as? String) ?? (entry["type"] as? String))
                            .map { "\($0) \(path)" } ?? path)
                }
            case let list as [String]: list.forEach(add)
            case let map as [String: Any]: map.keys.sorted().forEach(add)
            default: break
            }
        }
        for key in ["path", "filePath", "grantRoot"] { add(params[key] as? String) }
        return items
    }

    private static func makeApprovalRequest(method: String, params: [String: Any]?) -> AgentApprovalRequest? {
        guard supportedApprovalMethods.contains(method) else { return nil }
        let explicitTool = ["toolName", "tool"].compactMap { sanitizedNonEmpty(params?[$0] as? String) }.first
        func build(_ fallback: String, summary: String, detail: String) -> AgentApprovalRequest {
            AgentApprovalRequest(
                toolName: String((explicitTool ?? fallback).prefix(64)), domain: "",
                actionSummary: summary, reversibility: .irreversible,
                detail: ApprovalTextSanitizer.bounded(detail, limit: 16_000), kind: .command)
        }
        if method == "item/commandExecution/requestApproval" {
            guard let command = extractCommand(from: params) else { return nil }
            let cwd = sanitizedNonEmpty(params?["cwd"] as? String)
            return build(
                "command", summary: "Run command: \(ApprovalTextSanitizer.bounded(command, limit: 180))",
                detail: cwd.map { "\(command)\ncwd: \($0)" } ?? command)
        }
        let changes = extractFileChanges(from: params)
        guard !changes.isEmpty else { return nil }
        let headline = changes.count == 1 ? changes[0] : "\(changes.count) files: \(changes.joined(separator: ", "))"
        return build(
            "file_change", summary: "Modify files: \(ApprovalTextSanitizer.bounded(headline, limit: 180))",
            detail: changes.joined(separator: "\n"))
    }

    /// Puts Codex's own questions to the person. Codex names no item for them, so the step they show as is made here.
    private static func answer(
        toQuestionsIn params: [String: Any], id: Any, for request: HarnessRequest, clock: ActivityClock,
        sink: SteerableEventSink
    ) async -> [String: Any] {
        let raw = params["questions"] as? [[String: Any]] ?? []
        guard !raw.contains(where: { $0["isSecret"] as? Bool == true }) else {
            return OhmMCPProtocol.error(
                id: id, code: -32602, message: "Ask for secrets with Ohm's request_secret, which keeps them private.")
        }
        do {
            let questions = try UserQuestionRequest(questions: raw)
            let (step, tool) = (params["itemId"] as? String ?? UUID().uuidString, AgentToolCatalog.askQuestionToolName)
            sink.yield(.toolCallStarted(name: tool, callID: step))
            sink.yield(.toolCallWork(callID: step, AgentStepWork(input: questions.text)))
            let response = await request.askUser(questions, clock: clock)
            if response.submitted {
                let summary = response.answers.map(\.summary).joined(separator: "\n")
                sink.yield(.toolCallWork(callID: step, AgentStepWork(output: summary)))
            }
            sink.yield(.toolCallFinished(name: tool, callID: step, isError: false))
            return OhmMCPProtocol.result(id: id, response.codexResult)
        } catch { return OhmMCPProtocol.error(id: id, code: -32602, message: error.localizedDescription) }
    }

    /// Runs one `app-server` turn off the actor so `stop()` / Kill Switch never blocks behind `read()`.
    private nonisolated func runAppServerTurn(
        in warm: inout WarmSession, request: HarnessRequest, turn: InterruptibleTurn,
        sink: SteerableEventSink
    ) async -> (didDispatch: Bool, succeeded: Bool, sawTurnCompleted: Bool) {
        let rpcID = warm.nextRPCID
        // Reserve rpcID + 1 for a potential turn/interrupt request.
        warm.nextRPCID += 2
        let turnParams = Self.appServerTurnStartParams(threadID: warm.threadID, request: request)
        guard !Task.isCancelled,
            writePrompt(Self.rpc(rpcID, method: "turn/start", params: turnParams), to: warm.child)
        else { return (false, false, false) }

        var emittedModel = (request.model?.isEmpty == false ? request.model : nil) ?? warm.resolvedModel
        if let emittedModel, !emittedModel.isEmpty { sink.yield(.modelResolved(emittedModel)) }

        var turnState = AppServerTurnState()
        var fileChanges: [String: Any] = [:]
        var work = AgentWorkReader()
        var usage: HarnessEvent?
        var sawFailure = false
        var sawTurnCompleted = false
        var turnErrorMessage: String?

        let clock = ActivityClock()
        let watchdog = clock.watchTurn(request, pid: warm.child.pid, timeoutSeconds: idleTimeoutSeconds)
        defer { watchdog.cancel() }

        let threadID = warm.threadID
        var turnID: String?
        func noteTurnID(_ raw: String?) {
            guard let id = SubprocessLifecycle.sanitizedNonEmpty(raw) else { return }
            turnID = id
            turn.allowSteer(threadID: threadID, turnID: id, sink: sink)
            turn.allowInterrupt(
                Self.rpc(rpcID + 1, method: "turn/interrupt", params: ["threadId": threadID, "turnId": id]))
        }

        while !Task.isCancelled, let line = await warm.readBuffer.next(from: warm.child.outReadFD, clock: clock) {
            guard let obj = Self.parseJSONObject(line), !hears(obj, in: warm), !hearsJob(in: obj, ofThread: threadID)
            else { continue }

            if let reqMethod = obj["method"] as? String, let reqID = obj["id"] {
                let reply: [String: Any]
                if reqMethod.contains("requestApproval") {
                    let reqParams = obj["params"] as? [String: Any]
                    let accept: Bool
                    if request.codexSandboxMode == .fullAccess {
                        accept = true
                    } else if !Self.supportedApprovalMethods.contains(reqMethod) {
                        accept = reqMethod.lowercased().contains("mcp") && Self.isOhmMCPApproval(reqParams)
                    } else {
                        // Codex names the files a change is for only in the item it started with.
                        var about = reqParams ?? [:]
                        if let id = reqParams?["itemId"] as? String, let changes = fileChanges[id],
                            about["changes"] == nil || about["changes"] is NSNull
                        {
                            about["changes"] = changes
                        }
                        accept = await request.allows(
                            Self.makeApprovalRequest(method: reqMethod, params: about), clock: clock)
                    }
                    reply = OhmMCPProtocol.result(id: reqID, ["decision": accept ? "accept" : "decline"])
                } else if reqMethod == "mcpServer/elicitation/request",
                    let approval = Self.mcpToolApproval(
                        in: obj["params"] as? [String: Any], servers: warm.mcpServers)
                {
                    var accept = request.codexSandboxMode == .fullAccess
                    if !accept { accept = await request.allows(approval, clock: clock) }
                    reply = OhmMCPProtocol.result(id: reqID, ["action": accept ? "accept" : "decline"])
                } else if reqMethod == "item/tool/requestUserInput" {
                    reply = await Self.answer(
                        toQuestionsIn: obj["params"] as? [String: Any] ?? [:], id: reqID, for: request, clock: clock,
                        sink: sink)
                } else {
                    reply = OhmMCPProtocol.error(id: reqID, code: -32601, message: "Unsupported: \(reqMethod)")
                }
                _ = SubprocessLifecycle.writeJSONLine(reply, to: warm.child.inWriteFD)
                continue
            }
            if let steerID = obj["id"] as? String, steerID.hasPrefix("ohm-steer-") {
                let accepted = obj["error"] == nil
                if turn.resolveSteer(id: steerID, accepted: accepted), accepted {
                    turnState.noteSteered()
                }
                continue
            }
            if let id = obj["id"] as? Int, id == rpcID {
                if let err = obj["error"] as? [String: Any] {
                    sink.yield(
                        .failed(message: (err["message"] as? String) ?? "codex app-server turn/start failed"))
                    return (true, false, false)
                }
                noteTurnID(((obj["result"] as? [String: Any])?["turn"] as? [String: Any])?["id"] as? String)
                continue
            }

            let method = (obj["method"] as? String) ?? ""
            let params = obj["params"] as? [String: Any]
            if let item = params?["item"] as? [String: Any], let id = item["id"] as? String {
                fileChanges[id] = method == "item/started" ? item["changes"] : nil
            }
            if let thread = params?["threadId"] as? String, thread != threadID {
                // A subagent's calls show here, but its words are no part of this answer.
                for event in Self.callEvents(method: method, params: params) + work.codex(method, params) {
                    sink.yield(event)
                }
                continue
            }
            switch method {
            case "turn/started", "model/rerouted":
                let reported = params?["turn"] as? [String: Any]
                if method == "turn/started" { noteTurnID(Self.turnID(in: params)) }
                let rawModel =
                    (params?["toModel"] as? String) ?? (reported?["model"] as? String) ?? (params?["model"] as? String)
                if let model = SubprocessLifecycle.sanitizedNonEmpty(rawModel), model != emittedModel {
                    emittedModel = model
                    sink.yield(.modelResolved(model))
                }
            case "item/started", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta",
                "item/agentMessage/delta", "item/completed", "item/commandExecution/outputDelta", "turn/plan/updated":
                if method == "item/commandExecution/outputDelta",
                    let id = params?["itemId"] as? String, let chunk = params?["delta"] as? String, !chunk.isEmpty
                {
                    backgroundTasks.update(id: id, appendingOutput: chunk)
                }
                for event in turnState.processNotification(method: method, params: params) + work.codex(method, params)
                {
                    sink.yield(event)
                }
            case "thread/tokenUsage/updated":
                let tokenUsage = params?["tokenUsage"] as? [String: Any]
                if let counted = (tokenUsage?["total"] ?? tokenUsage?["last"]) as? [String: Any] {
                    usage = .usage(
                        inputTokens: (counted["inputTokens"] as? Int) ?? 0,
                        outputTokens: (counted["outputTokens"] as? Int) ?? 0, costMicros: 0)
                }
            case "turn/completed":
                // One Codex began unasked before this may only end now.
                if let ended = Self.turnID(in: params), ended != turnID { continue }
                sawTurnCompleted = true
                if let turn = params?["turn"] as? [String: Any], let status = turn["status"] as? String,
                    status == "failed" || status == "interrupted"
                {
                    sawFailure = true
                    turnErrorMessage =
                        ((turn["error"] as? [String: Any])?["message"] as? String)
                        ?? (status == "interrupted" ? "codex turn interrupted" : "codex turn failed")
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

        if sawTurnCompleted, backgroundTasks.hasCallOut {
            // Codex may never tell that a command cut short with its turn has ended.
            _ = SubprocessLifecycle.writeJSONLine(
                Self.rpc(
                    Self.terminalsRequestID, method: "thread/backgroundTerminals/list", params: ["threadId": threadID]),
                to: warm.child.inWriteFD)
        }
        if let usage { sink.yield(usage) }
        if Task.isCancelled { return (true, false, sawTurnCompleted) }
        if sawFailure {
            sink.yield(.failed(message: turnErrorMessage ?? "codex turn failed"))
            return (true, false, sawTurnCompleted)
        }
        guard sawTurnCompleted else {
            let message =
                clock.timeoutMessage(agentName: "Codex")
                ?? warm.child.stderr.annotate("codex app-server exited before turn.completed")
            sink.yield(.failed(message: message))
            return (true, false, false)
        }
        if request.asksForSuggestion, let turnID {
            _ = SubprocessLifecycle.writeJSONLine(
                Self.rpc(
                    "ohm-prediction", method: "thread/prediction/request",
                    params: ["threadId": threadID, "sourceTurnId": turnID]),
                to: warm.child.inWriteFD)
        }
        sink.yield(.completed(finalText: turnState.answer))
        return (true, true, true)
    }

    struct AppServerTurnState {
        private struct ItemState {
            var isCommentary = false
            var streamedReasoning = false
            var streamedText = ""
            var lastSummaryIndex: Int?
        }

        var finalText = ""
        private var pictures: [String] = []
        private var items: [String: ItemState] = [:]
        private var hasProse = false
        private var hasEmittedReasoning = false
        private var reasoningEndsWithNewline = false

        /// Clears text emitted before a mid-turn `turn/steer` so the steered turn's final answer starts clean.
        mutating func noteSteered() {
            finalText = ""
            hasProse = false
            pictures.removeAll()
        }

        /// The whole answer. What was said before a later call is no part of it, but every picture is.
        var answer: String {
            var parts = pictures.filter { !finalText.contains($0) }
            if !finalText.isEmpty { parts.append(finalText) }
            return parts.joined(separator: "\n\n")
        }

        private mutating func emitReasoning(_ text: String, needsBreak: Bool = false)
            -> [HarnessEvent]
        {
            guard !text.isEmpty else { return [] }
            let out = needsBreak && !text.hasPrefix("\n") ? "\n\n\(text)" : text
            (hasEmittedReasoning, reasoningEndsWithNewline) = (true, out.hasSuffix("\n"))
            return [.reasoningDelta(out)]
        }

        /// A message is public even when the agent supplies its phase only at completion.
        /// Keep the answer separate so the terminal snapshot never repeats a progress note.
        private mutating func message(_ text: String, id: String, commentary: Bool = false, snapshot: Bool = false)
            -> [HarnessEvent]
        {
            var item = items.removeValue(forKey: id) ?? ItemState()
            if commentary && !item.isCommentary {
                if !item.streamedText.isEmpty, finalText.hasSuffix(item.streamedText) {
                    finalText.removeLast(item.streamedText.count)
                    if finalText.hasSuffix("\n\n") { finalText.removeLast(2) }
                }
                item.isCommentary = true
            }
            defer { if !id.isEmpty { items[id] = item } }
            let chunk = snapshot ? HarnessEvent.unseenSuffix(of: text, after: item.streamedText) : text
            guard let chunk, !chunk.isEmpty else { return [] }
            let starts = item.streamedText.isEmpty && (snapshot || !id.isEmpty)
            let separate = starts && !chunk.hasPrefix("\n") && !finalText.hasSuffix("\n")
            let delta = separate && (hasProse || !finalText.isEmpty) ? "\n\n" + chunk : chunk
            if !item.isCommentary { finalText += finalText.isEmpty ? chunk : delta }
            item.streamedText += chunk
            hasProse = true
            return [.textDelta(delta)]
        }

        mutating func processNotification(method: String, params: [String: Any]?) -> [HarnessEvent] {
            switch method {
            case "item/started":
                guard let item = params?["item"] as? [String: Any] else { return [] }
                let (itemType, itemID) = ((item["type"] as? String) ?? "", (item["id"] as? String) ?? UUID().uuidString)
                if let detail = CodexHarness.codexToolDetail(itemType: itemType, item: item) {
                    finalText = ""
                    hasProse = false
                    return CodexHarness.toolEvents(started: true, callID: itemID, detail: detail, item: item)
                }
                guard ["agentMessage", "agent_message", "message"].contains(itemType) else { return [] }
                return message(
                    item["text"] as? String ?? "", id: itemID, commentary: item["phase"] as? String == "commentary",
                    snapshot: true)

            case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
                guard let delta = params?["delta"] as? String, !delta.isEmpty else { return [] }
                let itemID = (params?["itemId"] as? String) ?? ""
                var entry = items[itemID] ?? ItemState()
                var needsBreak =
                    !itemID.isEmpty && !entry.streamedReasoning && hasEmittedReasoning && !reasoningEndsWithNewline
                if !itemID.isEmpty { entry.streamedReasoning = true }
                if method == "item/reasoning/summaryTextDelta",
                    let idx = (params?["summaryIndex"] as? Int) ?? (params?["summary_index"] as? Int)
                {
                    if let prev = entry.lastSummaryIndex, idx > prev { needsBreak = true }
                    entry.lastSummaryIndex = idx
                }
                items[itemID] = entry
                return emitReasoning(delta, needsBreak: needsBreak)

            case "item/agentMessage/delta":
                guard let delta = params?["delta"] as? String, !delta.isEmpty else { return [] }
                let itemID = (params?["itemId"] as? String) ?? ""
                return message(delta, id: itemID, commentary: params?["phase"] as? String == "commentary")

            case "item/completed":
                guard let item = params?["item"] as? [String: Any] else { return [] }
                let (itemType, itemID) = ((item["type"] as? String) ?? "", (item["id"] as? String) ?? "")
                if let detail = CodexHarness.codexToolDetail(itemType: itemType, item: item) {
                    var events = CodexHarness.toolEvents(started: false, callID: itemID, detail: detail, item: item)
                    if let picture = CodexHarness.pictureMarkdown(from: item) {
                        let out = CodexHarness.joinParagraph(finalText, picture)
                        pictures.append(picture)
                        finalText.append(out)
                        events.append(.textDelta(out))
                    }
                    return events
                }
                if itemType == "reasoning" {
                    guard items[itemID]?.streamedReasoning != true,
                        let thought = CodexHarness.reasoningText(from: item)
                    else { return [] }
                    return emitReasoning(thought, needsBreak: hasEmittedReasoning && !reasoningEndsWithNewline)
                }
                guard ["agentMessage", "agent_message", "message"].contains(itemType) else { return [] }
                return message(
                    item["text"] as? String ?? "", id: itemID, commentary: item["phase"] as? String == "commentary",
                    snapshot: true)

            default: return []
            }
        }
    }

    // MARK: - Actions - Arguments & Lean Profile

    public static func combinedPrompt(for request: HarnessRequest) -> String { combinedPromptText(for: request) }

    private static func appendCommonOverrides(to args: inout [String], for request: HarnessRequest, codexHome: URL) {
        if request.fastMode { args += ["-c", "service_tier=\"\(request.fastTierID ?? "priority")\""] }
        if request.folderInstructions != nil, !request.usesLeanProfile { args += ["-c", "project_doc_max_bytes=0"] }
        guard let limit = request.compactLimit else { return }
        // Codex runs a model in less than its whole window unless told to, and would compact there first.
        let listedWindow = listedModels(codexHome: codexHome).first { $0.id == request.model }?.contextWindow
        let window = listedWindow.flatMap { $0 > 0 ? $0 : nil }
        if let window { args += ["-c", "model_context_window=\(window)"] }
        args += ["-c", "model_auto_compact_token_limit=\(limit.tokens(in: window))"]
    }

    private static func setFastAndModel(in params: inout [String: Any], for request: HarnessRequest) {
        if request.fastMode { params["serviceTier"] = request.fastTierID ?? "priority" }
        if let model = request.model, !model.isEmpty { params["model"] = model }
    }

    private static func appendLeanGuardOverrides(
        to args: inout [String], modelCatalogPath: String?, executablePath: String, packageRoot: String?,
        extraEnvironment: [String: String], isAppServer: Bool
    ) {
        let supported = supportedFeatures(
            forExecutable: executablePath, packageRoot: packageRoot, extraEnvironment: extraEnvironment)
        for feature in effectiveDisabledFeatures(supportedFeatures: supported) { args += ["--disable", feature] }
        for override in leanConfigOverrides { args += ["-c", override] }
        if isAppServer, supported != nil {
            for override in optionalAppServerConfigOverrides { args += ["-c", override] }
        }
        if let catalog = modelCatalogPath { args += ["-c", "model_catalog_json=\(tomlQuotedString(catalog))"] }
    }

    private static func appendExternalMCPServersOff(to args: inout [String], codexHome: URL) {
        guard let config = try? String(contentsOf: codexHome.appendingPathComponent("config.toml"), encoding: .utf8)
        else { return }
        let servers = configuredExternalMCPServerNames(in: config)
        let isPlain = { (name: String) in name.unicodeScalars.allSatisfy(TOMLReader.bareKeyCharacters.contains) }
        // An override's path has no quotes, so a name that needs them goes in a table. That replaces the overrides
        // before it.
        let quoted = servers.filter { !isPlain($0) }.map { "\(OhmJSON.string($0))={enabled=false}" }
        if !quoted.isEmpty { args += ["-c", "mcp_servers={\(quoted.joined(separator: ","))}"] }
        for server in servers where isPlain(server) { args += ["-c", "mcp_servers.\(server).enabled=false"] }
        for plugin in rivalPlugins(codexHome: codexHome, config: config) {
            args += ["-c", "plugins.\(plugin).enabled=false"]
        }
    }

    /// The person's Codex plugins that stand in for what Ohm does, or bring a tool server of their own. Codex's computer
    /// use tells its agent to use nothing else, which leaves Ohm's out. The others, such as for documents, stay.
    static func rivalPlugins(codexHome: URL, config: String? = nil) -> [String] {
        let config =
            config ?? (try? String(contentsOf: codexHome.appendingPathComponent("config.toml"), encoding: .utf8)) ?? ""
        return config.matches(of: /(?m)^\[plugins\."([\w@-]+)"\]/).map { String($0.1) }.filter { plugin in
            let parts = plugin.split(separator: "@", maxSplits: 1)
            guard parts.count == 2 else { return false }
            if ["browser", "computer-use", "visualize"].contains(where: parts[0].hasSuffix) { return true }
            let versions = codexHome.appendingPathComponent("plugins/cache/\(parts[1])/\(parts[0])")
            return (try? FileManager.default.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil))?
                .contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".mcp.json").path) }
                == true
        }
    }

    private static func appendToolConfigOverrides(
        to args: inout [String], ohmBinaryPath: String, ohmMCPBaseArgs: [String], request: HarnessRequest,
        codexHome: URL
    ) {
        if request.forbidsTools { return appendExternalMCPServersOff(to: &args, codexHome: codexHome) }
        guard
            let spec = MCPSpec(
                command: ohmBinaryPath, baseArgs: ohmMCPBaseArgs, socketPath: request.mcpSocketPath,
                nonce: request.mcpNonce)
        else { return }
        appendExternalMCPServersOff(to: &args, codexHome: codexHome)
        if !request.usesLeanProfile { args += ["-c", "web_search=\"disabled\""] }
        args += [
            "-c", "mcp_servers.ohm.command=\(tomlQuotedString(spec.command))",
            "-c", "mcp_servers.ohm.args=\(OhmJSON.string(spec.args, fallback: "[]"))",
            // A tool call can wait a day for the person's answer.
            "-c", "mcp_servers.ohm.tool_timeout_sec=86400",
            // Codex otherwise has the agent look a tool up first, which costs a turn in every chat.
            "-c", "mcp_servers.ohm.omit_tools_from=[\"code_mode\",\"deferred\"]",
        ]
        for tool in AgentToolCatalog.allTools {
            args += ["-c", "mcp_servers.ohm.tools.\(tool.name).approval_mode=\"approve\""]
        }
    }

    /// The tables of the person's MCP servers for this turn, by the name each has in Codex.
    static func mcpTables(for request: HarnessRequest, codexHome: URL) -> [String: [String: Any]] {
        let servers = request.activeMCPServers
        guard !servers.isEmpty else { return [:] }
        let config = try? String(contentsOf: codexHome.appendingPathComponent("config.toml"), encoding: .utf8)
        return OhmUserMCPServer.codexTables(
            for: servers.map { $0.resolved() },
            takenNames: ExternalAgentClient.codexMCPServerNames(in: config ?? "").union([ExternalAgentSetup.serverName]
            ),
            asks: !request.isFullAccess)
    }

    public static func appServerArguments(
        executablePath: String, ohmBinaryPath: String = "ohm", ohmMCPBaseArgs: [String] = ["mcp"],
        request: HarnessRequest, modelCatalogPath: String? = nil, packageRoot: String? = nil,
        extraEnvironment: [String: String] = [:], codexHome: URL? = nil
    ) -> [String] {
        var args = [executablePath, "app-server", "--listen", "stdio://", "-c", reasoningSummaryOverride]
        let codexHome = codexHome ?? codexHomeURL(extraEnvironment: extraEnvironment)
        appendCommonOverrides(to: &args, for: request, codexHome: codexHome)
        if request.usesLeanProfile {
            appendLeanGuardOverrides(
                to: &args, modelCatalogPath: modelCatalogPath, executablePath: executablePath,
                packageRoot: packageRoot, extraEnvironment: extraEnvironment, isAppServer: true)
        }
        appendToolConfigOverrides(
            to: &args, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs, request: request,
            codexHome: codexHome)
        return args
    }

    public static func buildArguments(
        executablePath: String, ohmBinaryPath: String = "ohm", ohmMCPBaseArgs: [String] = ["mcp"],
        request: HarnessRequest, leanProfile: CodexLeanProfile? = nil, overrideResumeID: String? = nil,
        packageRoot: String? = nil, extraEnvironment: [String: String] = [:], codexHome: URL? = nil
    ) -> [String] {
        let resumeID = overrideResumeID ?? request.resumeSessionID
        let isResuming = !(resumeID ?? "").isEmpty
        var args = [executablePath, "exec"]
        if isResuming { args.append("resume") }
        args += [
            "--json", "--skip-git-repo-check", "-c",
            "model_reasoning_effort=\(tomlQuotedString(request.reasoningEffort.codexValue))", "-c",
            reasoningSummaryOverride,
        ]
        if !request.persistSession && !isResuming { args.append("--ephemeral") }
        let codexHome = codexHome ?? codexHomeURL(extraEnvironment: extraEnvironment)
        appendCommonOverrides(to: &args, for: request, codexHome: codexHome)
        let sandbox = request.codexSandboxMode
        if sandbox == .fullAccess {
            args.append("--dangerously-bypass-approvals-and-sandbox")
        } else {
            args += isResuming ? ["-c", "sandbox_mode=\"\(sandbox.rawValue)\""] : ["--sandbox", sandbox.rawValue]
            if request.effectivePermissionMode == .readFolder { args.append("--ignore-rules") }
            if request.usesLeanProfile {
                appendLeanGuardOverrides(
                    to: &args, modelCatalogPath: leanProfile?.modelCatalogPath, executablePath: executablePath,
                    packageRoot: packageRoot, extraEnvironment: extraEnvironment, isAppServer: false)
                if !isResuming, let leanProfile {
                    args += ["-c", "model_instructions_file=\(tomlQuotedString(leanProfile.instructionsPath))"]
                }
            }
        }
        if let model = request.model, !model.isEmpty { args += ["--model", model] }
        if !isResuming { args += ["-C", request.spawnDirectory.path] }
        appendToolConfigOverrides(
            to: &args, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs, request: request,
            codexHome: codexHome)
        args +=
            resumeID.flatMap { $0.isEmpty ? nil : [$0, request.prompt] }
            ?? [leanProfile == nil ? combinedPrompt(for: request) : request.userMessageForPersistentTurn]
        return args
    }

    private static func cachedLeanModelCatalog(codexHome: URL) -> Data? {
        let cacheURL = codexHome.appendingPathComponent("models_cache.json")
        guard let stamp = SubprocessLifecycle.fileStatStamp(cacheURL.path) else { return nil }
        if let hit = catalogCache.withLock({ $0?.stamp == stamp ? $0?.catalogData : nil }) { return hit }
        guard let cache = try? Data(contentsOf: cacheURL), let catalog = leanModelCatalog(fromCache: cache) else {
            return nil
        }
        catalogCache.withLock { $0 = CatalogCacheEntry(stamp: stamp, catalogData: catalog) }
        return catalog
    }

    static func appServerThreadParams(
        request: HarnessRequest, baseInstructions: String?, resumeThreadID: String?,
        mcpTables: [String: [String: Any]] = [:]
    ) -> (method: String, params: [String: Any]) {
        var config: [String: Any] = [
            "features.concurrent_reasoning_summaries": true, "model_reasoning_summary": "auto",
        ]
        for (name, table) in mcpTables { config["mcp_servers.\(name)"] = table }
        var threadParams: [String: Any] = [
            "cwd": request.spawnDirectory.path,
            "sandbox": request.codexSandboxMode.rawValue,
            "approvalPolicy": desiredApprovalPolicy(for: request),
            "config": config,
        ]
        setFastAndModel(in: &threadParams, for: request)
        if let resumeID = resumeThreadID, !resumeID.isEmpty {
            threadParams["threadId"] = resumeID
            // Ohm keeps the chat itself; excludeTurns stops Codex from echoing/rewriting earlier turns & images.
            threadParams["excludeTurns"] = true
            return ("thread/resume", threadParams)
        }
        if let base = baseInstructions, !base.isEmpty { threadParams["baseInstructions"] = base }
        threadParams["ephemeral"] = !request.persistSession
        return ("thread/start", threadParams)
    }

    static func appServerTurnStartParams(threadID: String, request: HarnessRequest) -> [String: Any] {
        // What Codex lists are skills, which it knows by a `$` before the name.
        let parts =
            request.commandParts.map { [$0.context, "$" + $0.words.dropFirst()].compactMap(\.self) }
            ?? [request.userMessageForPersistentTurn]
        var turnParams: [String: Any] = [
            "threadId": threadID, "input": parts.map { ["type": "text", "text": $0] },
            "effort": request.reasoningEffort.codexValue, "summary": "auto",
        ]
        setFastAndModel(in: &turnParams, for: request)
        return turnParams
    }

    private static func writeCatalogFile(in dir: URL, codexHome: URL) -> String? {
        cachedLeanModelCatalog(codexHome: codexHome).flatMap {
            try? SubprocessLifecycle.writePrivateFile($0, named: "model-catalog.json", in: dir).path
        }
    }

    private static func writeLeanModelCatalog(codexHome: URL = codexHomeURL()) -> (URL, String)? {
        guard let dir = try? SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-codex") else { return nil }
        if let path = writeCatalogFile(in: dir, codexHome: codexHome) { return (dir, path) }
        SubprocessLifecycle.removePrivateTempDir(dir)
        return nil
    }

    static func writeLeanProfile(
        instructions: String, codexHome: URL = codexHomeURL()
    ) throws -> (URL, CodexLeanProfile) {
        let dir = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-codex")
        let instructionsURL = try SubprocessLifecycle.writePrivateFile(
            Data(instructions.utf8), named: "instructions.md", in: dir)
        return (
            dir,
            CodexLeanProfile(
                instructionsPath: instructionsURL.path,
                modelCatalogPath: writeCatalogFile(in: dir, codexHome: codexHome))
        )
    }

    /// The models Codex offers this account, from the catalog it keeps in its own folder.
    static func listedModels(codexHome: URL = codexHomeURL()) -> [HarnessListedModel] {
        struct Catalog: Decodable {
            struct Model: Decodable {
                struct Effort: Decodable { let effort: String }
                let slug: String
                let displayName: String?
                let description: String?
                let visibility: String?
                let inputModalities: [String]?
                let supportedReasoningLevels: [Effort]?
                let defaultReasoningLevel: String?
                let additionalSpeedTiers: [String]?
                let contextWindow: Int?
                let maxContextWindow: Int?
            }
            let models: [Model]
        }
        guard let data = try? Data(contentsOf: codexHome.appendingPathComponent("models_cache.json")),
            let catalog = try? jsonDecoder.decode(Catalog.self, from: data)
        else { return [] }
        return catalog.models
            .filter { ($0.visibility ?? "list") == "list" && $0.inputModalities?.contains("text") != false }
            .map { model in
                // Codex writes "GPT-6.1-Sol" beside "GPT-6.1 Terra".
                let name = (model.displayName ?? model.slug).replacing(/(\d)-([A-Z])/) {
                    "\($0.output.1) \($0.output.2)"
                }
                return HarnessListedModel(
                    id: model.slug, name: name, summary: model.description ?? "",
                    efforts: model.supportedReasoningLevels?.map(\.effort) ?? [],
                    defaultEffort: model.defaultReasoningLevel,
                    supportsFast: model.additionalSpeedTiers?.contains("fast"),
                    contextWindow: model.maxContextWindow ?? model.contextWindow)
            }
    }

    static func leanModelCatalog(fromCache data: Data) -> Data? {
        guard let root = parseJSONObject(data), let models = root["models"] as? [[String: Any]], !models.isEmpty else {
            return nil
        }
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

    static func codexHomeURL(extraEnvironment: [String: String] = [:]) -> URL {
        for raw in [extraEnvironment["CODEX_HOME"], ProcessInfo.processInfo.environment["CODEX_HOME"]] {
            if let home = HarnessDiscovery.expandTildePath(raw) { return URL(fileURLWithPath: home, isDirectory: true) }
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
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }.map {
            ($0.path, packageRoot.path)
        }
    }

    public static func configuredExternalMCPServerNames(configURL: URL? = nil) -> [String] {
        let resolvedURL = configURL ?? codexHomeURL().appendingPathComponent("config.toml")
        guard let raw = try? String(contentsOf: resolvedURL, encoding: .utf8) else { return [] }
        return configuredExternalMCPServerNames(in: raw)
    }

    private static func configuredExternalMCPServerNames(in raw: String) -> [String] {
        ExternalAgentClient.codexMCPServerNames(in: raw).subtracting([ExternalAgentSetup.serverName]).sorted()
    }

    private static func tomlQuotedString(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    // MARK: - Actions - Stream Parsing

    static func itemFailed(_ item: [String: Any]) -> Bool {
        let status = ((item["status"] as? String) ?? "").lowercased()
        let exitCode = (item["exitCode"] as? Int) ?? (item["exit_code"] as? Int) ?? 0
        return status == "failed" || exitCode != 0 || (item["error"] as? [String: Any]) != nil
            || (item["error"] as? String)?.isEmpty == false
    }

    private static func callEvents(method: String, params: [String: Any]?) -> [HarnessEvent] {
        guard ["item/started", "item/completed"].contains(method), let item = params?["item"] as? [String: Any],
            let id = item["id"] as? String,
            let detail = codexToolDetail(itemType: item["type"] as? String ?? "", item: item)
        else { return [] }
        return toolEvents(started: method == "item/started", callID: id, detail: detail, item: item)
    }

    static func toolEvents(started: Bool, callID: String, detail: ToolDetail, item: [String: Any]) -> [HarnessEvent] {
        let failed = !started && itemFailed(item)
        return toolEventPair(
            started: started, name: detail.name, callID: callID, kind: detail.kind, target: detail.target,
            count: detail.count, input: item, isError: failed,
            failure: failed ? HarnessEvent.failureText(item["error"] ?? item["result"]) : nil)
    }

    static func threadID(from obj: [String: Any]) -> String? {
        (obj["type"] as? String) == "thread.started"
            ? SubprocessLifecycle.sanitizedNonEmpty(obj["thread_id"] as? String) : nil
    }

    static func events(from obj: [String: Any], finalText: inout String) -> [HarnessEvent] {
        var state = AppServerTurnState()
        state.finalText = finalText
        let out = events(from: obj, state: &state)
        finalText = state.finalText
        return out
    }

    private static func events(from obj: [String: Any], state: inout AppServerTurnState) -> [HarnessEvent] {
        let type = (obj["type"] as? String) ?? (obj["method"] as? String) ?? ""
        switch type {
        case "thread.started", "session.configured":
            return SubprocessLifecycle.sanitizedNonEmpty(obj["model"] as? String).map { [.modelResolved($0)] } ?? []
        case "item.started", "item.updated", "item.completed":
            guard let item = obj["item"] as? [String: Any] else { return [] }
            if type == "item.updated" {
                let itemType = (item["type"] as? String) ?? ""
                let status = ((item["status"] as? String) ?? "").lowercased()
                guard
                    ["agentMessage", "agent_message", "message"].contains(itemType)
                        || status == "completed" || itemFailed(item)
                else { return [] }
            }
            return state.processNotification(
                method: type == "item.started" ? "item/started" : "item/completed", params: ["item": item])
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta", "item/agentMessage/delta":
            return state.processNotification(method: type, params: obj["params"] as? [String: Any])
        case "turn.completed":
            guard let usage = obj["usage"] as? [String: Any] else { return [] }
            return [
                .usage(
                    inputTokens: (usage["input_tokens"] as? Int) ?? 0,
                    outputTokens: (usage["output_tokens"] as? Int) ?? 0, costMicros: 0)
            ]
        case "error", "turn.failed":
            return ((obj["message"] as? String) ?? ((obj["error"] as? [String: Any])?["message"] as? String))
                .map { [.failed(message: $0)] } ?? []
        default: return []
        }
    }

    /// The picture a finished `imageGeneration` saved, as Markdown.
    static func pictureMarkdown(from item: [String: Any]) -> String? {
        guard item["type"] as? String == "imageGeneration", let path = item["savedPath"] as? String,
            let source = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["(", ")"]))
        else { return nil }
        let prompt = (item["revisedPrompt"] as? String ?? "").filter { !"[]\\".contains($0) && !$0.isNewline }
        return "![\(prompt.prefix(160))](\(source))"
    }

    static func reasoningText(from item: [String: Any]) -> String? {
        if let text = SubprocessLifecycle.sanitizedNonEmpty(item["text"] as? String) { return text }
        let lines: [String] =
            (item["summary"] as? [String])
            ?? (item["summary"] as? [[String: Any]])?.compactMap { $0["text"] as? String } ?? []
        let joined = lines.compactMap(SubprocessLifecycle.sanitizedNonEmpty).joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    static func isSubAgentActivity(_ itemType: String) -> Bool {
        itemType == "subAgentActivity" || itemType == "SubAgentActivity"
    }

    static func subAgentName(from item: [String: Any]) -> String {
        (item["agentPath"] as? String)?
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last { !$0.isEmpty } ?? "Subagent"
    }

    static func subAgentLabel(from item: [String: Any]) -> String {
        [
            subAgentName(from: item),
            SubprocessLifecycle.sanitizedNonEmpty(item["kind"] as? String)?.lowercased(),
            SubprocessLifecycle.sanitizedNonEmpty(item["model"] as? String),
        ].compactMap(\.self).joined(separator: " · ")
    }

    static func codexToolDetail(itemType: String, item: [String: Any]) -> ToolDetail? {
        switch itemType {
        case "command_execution", "commandExecution":
            let cmd = SubprocessLifecycle.sanitizedNonEmpty(item["command"] as? String) ?? ""
            if let action = (item["commandActions"] as? [[String: Any]])?.first {
                switch (action["type"] as? String) ?? "" {
                case "read":
                    return ("read", .read, HarnessToolKind.extractTarget(from: action, keys: ["path"]).target, nil)
                case "search":
                    return (
                        "grep", .codeSearch,
                        HarnessToolKind.extractTarget(from: action, keys: ["query", "pattern", "path"]).target, nil
                    )
                case "listFiles":
                    return ("locate", .read, HarnessToolKind.extractTarget(from: action, keys: ["path"]).target, nil)
                default:
                    let text = HarnessToolKind.extractTarget(from: action, keys: ["command"]).target ?? cmd
                    return ("shell", .command, text.isEmpty ? nil : HarnessToolKind.readableCommandTitle(text), nil)
                }
            }
            return ("shell", .command, cmd.isEmpty ? nil : HarnessToolKind.readableCommandTitle(cmd), nil)
        case "file_change", "fileChange":
            let changes = item["changes"] as? [[String: Any]]
            let path =
                changes?.compactMap { SubprocessLifecycle.sanitizedNonEmpty($0["path"] as? String) }.first
                ?? HarnessToolKind.extractTarget(from: item, keys: ["path", "file_path"]).target
            return (path ?? "file_change", .edit, path, (changes?.count ?? 0) > 1 ? changes?.count : nil)
        case "web_search", "webSearch":
            let query =
                HarnessToolKind.extractTarget(from: item, keys: ["query"]).target
                ?? HarnessToolKind.extractTarget(from: item["action"] as? [String: Any], keys: ["query"]).target
            return (query ?? "web_search", .webSearch, query, nil)
        case "mcp_tool_call", "mcpToolCall":
            let args =
                (item["arguments"] as? [String: Any]) ?? (item["arguments"] as? String).flatMap(OhmJSON.parseObject)
            let server = SubprocessLifecycle.sanitizedNonEmpty(item["server"] as? String)
            let rawTool = HarnessToolKind.stepName(
                (item["tool"] as? String) ?? (item["name"] as? String) ?? itemType, args, server: server)
            let tool =
                HarnessToolKind.isOhmToolName(rawTool, server: server)
                ? HarnessToolKind.canonicalOhmToolName(rawTool)
                : rawTool.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = HarnessToolKind.extractTarget(
                from: args,
                keys: ["url", "urls", "query", "file_path", "path", "pattern", "command", "cmd", "selector", "app"])
            let value = found.target ?? server.flatMap { $0.lowercased() == "ohm" ? nil : "\($0)/\(tool)" }
            return (
                tool, HarnessToolKind.ohmToolKind(for: rawTool, server: server) ?? .mcp,
                value.map(HarnessToolKind.scrubURLTarget), found.count
            )
        case "collabAgentToolCall":
            let prompt = (item["prompt"] as? String)?.split(whereSeparator: \.isNewline).first.map(String.init)
            switch item["tool"] as? String {
            case "spawnAgent", "sendInput", "sendMessage", "followupTask": return ("agent", .agent, prompt, nil)
            case "wait": return ("agent_wait", .agent, nil, nil)
            default: return nil
            }
        case "subAgentActivity", "SubAgentActivity":
            let isDone = (item["kind"] as? String)?.lowercased() == "completed"
            return (isDone ? "agent_wait" : "agent", .agent, subAgentLabel(from: item), nil)
        case "contextCompaction": return ("compact", .other, nil, nil)
        case "imageView": return ("read", .read, item["path"] as? String, nil)
        case "imageGeneration": return ("image_generation", .other, nil, nil)
        default: return nil
        }
    }
}
