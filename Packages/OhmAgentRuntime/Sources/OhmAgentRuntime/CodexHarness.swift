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
    public nonisolated let kind: HarnessKind = .codex
    public nonisolated let offers = HarnessOffers()

    struct WarmKey: WarmSessionKey {
        let permissionMode: HarnessPermissionMode
        let approvalPolicy: String
        let workingDirPath: String
        let mcpSocketPath: String?
        let mcpNonce: String?
        let model: String?
        let baseInstructions: String?
        let persistSession: Bool

        init(request: HarnessRequest) {
            self.permissionMode = request.effectivePermissionMode
            self.approvalPolicy = CodexHarness.desiredApprovalPolicy(for: request)
            self.workingDirPath = request.spawnDirectory.path
            self.mcpSocketPath = request.mcpSocketPath
            self.mcpNonce = request.mcpNonce
            self.model = request.model
            self.baseInstructions = request.staticResolvedSystemInstructions
            self.persistSession = request.persistSession
        }
    }

    struct WarmSession: WarmAgentSession {
        let key: WarmKey
        let child: SubprocessLifecycle.PersistentChild
        let configDirectory: URL?
        var readBuffer: LineBuffer
        let threadID: String
        let resolvedModel: String?
        var nextRPCID = 3
        var didFallbackFromResume = false
    }

    private struct CatalogCacheEntry: Sendable {
        let path: String
        let modifiedTime: TimeInterval
        let fileSize: Int64
        let catalogData: Data
    }

    private enum AppServerStartResult: Sendable {
        case started(WarmSession)
        case resumeFailed(String)
        case unsupported(String)
        case failed(String)
    }

    // MARK: - Static Variables

    private enum CachedFeatures: Sendable {
        case advertised(Set<String>)
        case unavailable
    }

    static let appServerFailureTTL: TimeInterval = 30.0
    static let unsupportedApprovalsMessage =
        "This version of Codex does not support interactive approvals via app-server. Update Codex, or choose Full Access."
    private static let failedAppServerExecutables = Mutex<[String: Date]>([:])
    private static let catalogCache = Mutex<CatalogCacheEntry?>(nil)
    private static let supportedFeaturesCache = Mutex<[String: CachedFeatures]>([:])

    /// How Codex's model catalog describes its small models.
    static let smallTier = HarnessSmallTier(
        signs: ["affordable", "low-cost", "cheap", "small", "easier", "simple"], agingSigns: ["legacy", "previous"])
    /// Codex features and context blocks that only serve a local coding agent.
    static let leanDisabledFeatures = [
        "shell_tool", "apps", "browser_use", "skill_search", "multi_agent",
        "sleep_tool", "view_image", "image_generation", "plugins",
        "hooks", "codex_hooks", "connectors",
    ]
    /// Long-standing feature flags safe to disable when `codex features list` is unavailable.
    static let fallbackLeanDisabledFeatures = [
        "shell_tool", "apps", "browser_use", "multi_agent", "plugins",
    ]
    static let leanConfigOverrides = [
        "project_doc_max_bytes=0",
        "web_search=\"disabled\"",
        "skills.include_instructions=false",
        "include_permissions_instructions=false",
        "include_apps_instructions=false",
        "include_collaboration_mode_instructions=false",
        "model_reasoning_summary=\"auto\"",
    ]
    static let optionalAppServerConfigOverrides = [
        "thread_unload_delay_secs=0"
    ]

    // MARK: - Variables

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
        executablePath: String,
        mode: CodexTransportMode = .execJSON,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        idleTimeoutSeconds: TimeInterval = 180.0,
        warmIdleTimeoutSeconds: TimeInterval = 600.0,
        spareWarmIdleTimeoutSeconds: TimeInterval = 90.0,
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
        guard usesAppServer(for: request), request.persistSession, warm.streamTask == nil,
            !Self.isAppServerUnavailable(forExecutable: executablePath)
        else { return }
        let key = WarmKey(request: request)
        let resumeID = resumeID(for: request)
        let explicitResume = request.explicitResumeID
        await prewarm(
            key: key, where: { explicitResume == nil || explicitResume == $0.threadID },
            start: { harness in
                guard
                    case .started(let session) = await harness.startServer(
                        for: request, key: key, resumeID: resumeID)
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
            let task = Task.detached { [weak self] in
                guard let self else {
                    resumed?.end()
                    continuation.finish()
                    return
                }
                await self.runTurn(
                    request, key: key, resumed: resumed, resumeID: resumeID, generation: generation,
                    continuation: continuation)
            }
            self.warm.streamTask = task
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
        var session = resumed
        var resumeID = savedResumeID
        if session == nil, usesAppServer(for: original) {
            if !Self.isAppServerUnavailable(forExecutable: executablePath) {
                switch await startServer(for: original, key: key, resumeID: resumeID) {
                case .started(let started):
                    session = started
                case .unsupported(let lostResume):
                    if lostResume { resumeID = nil }
                case .failed(let message):
                    let failure = Self.formatAppServerFailureMessage(message)
                    await finishTurn(generation: generation, with: .failed(message: failure), on: continuation)
                    return
                }
            }
            if session == nil, key.approvalPolicy == "on-request" {
                await finishTurn(
                    generation: generation, with: .failed(message: Self.unsupportedApprovalsMessage), on: continuation)
                return
            }
        }
        let lostResume = session?.didFallbackFromResume ?? (resumeID != savedResumeID)
        let request = lostResume ? original.withPrompt(original.fallbackPrompt) : original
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
        let pid = session.child.pid
        let turn = InterruptibleTurn(child: session.child)
        await setTurn(turn, pid: pid)
        await setLastSessionID(session.threadID)
        let result = await runAppServerTurn(in: &session, request: request, turn: turn, continuation: continuation)
        turn.settle()
        await clearTurn(turn)
        guard result.didDispatch else {
            let message = session.child.stderr.annotate("Codex app-server exited before starting the turn")
            session.end()
            await clearProcess(pid: pid)
            await setLastSessionID(nil)
            await finishTurn(
                generation: generation, with: .failed(message: Self.formatAppServerFailureMessage(message)),
                on: continuation)
            return
        }
        await saveThread(session.threadID, for: request)
        let canPark =
            (result.succeeded || (turn.wasInterrupted && result.sawTurnCompleted))
            && !Task.isCancelled && request.persistSession && session.isRunning
        let isParked = if canPark { await park(session) } else { false }
        if !isParked {
            session.end()
            await clearProcess(pid: pid)
        }
        await clearStreamTask(generation: generation)
        continuation.finish()
    }

    /// Runs the turn in a `codex exec` process that ends with it.
    private nonisolated func runExecTurn(
        _ original: HarnessRequest, resumeID: String?, generation: Int,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async {
        if Task.isCancelled {
            await finishTurn(generation: generation, with: nil, on: continuation)
            return
        }
        // `codex exec` goes on in a saved thread with the instructions it first had.
        if resumeID == nil { await noteTold(original) }
        let request = await telling(original)
        var profile: CodexLeanProfile?
        if request.usesLeanProfile,
            let (directory, written) = try? Self.writeLeanProfile(
                instructions: request.resolvedSystemInstructions ?? "", codexHome: codexHome)
        {
            profile = written
            await setTurnConfigDirectory(directory)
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
        var finalText = ""
        var work = AgentWorkReader()
        var hasThought = false
        var threadID: String?
        var rawTail = ""
        var sawFailure = false
        let clock = ActivityClock()
        let watchdog = clock.watchTurn(request, pid: pid, timeoutSeconds: idleTimeoutSeconds)
        let sawTurnCompleted = SubprocessLifecycle.pumpLines(
            from: handle, clock: clock,
            onOverflow: { limit in
                defer { sawFailure = true }
                if !Task.isCancelled, !sawFailure {
                    continuation.yield(.failed(message: "codex output line exceeded \(limit) bytes"))
                }
            },
            onLine: { line in
                guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                    let raw = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !raw.isEmpty, !raw.hasPrefix("{") { rawTail = raw }
                    return false
                }
                if let id = Self.threadID(from: obj) { threadID = id }
                for event in Self.events(from: obj, finalText: &finalText) + work.codexExec(obj) {
                    if case .failed = event { sawFailure = true }
                    if case .reasoningDelta(let thought) = event {
                        // Each thought is a paragraph of its own.
                        continuation.yield(.reasoningDelta(hasThought ? "\n\n" + thought : thought))
                        hasThought = true
                    } else {
                        continuation.yield(event)
                    }
                }
                return (obj["type"] as? String) == "turn.completed"
            })

        await saveThread(threadID ?? resumeID, for: request)
        let completed = sawTurnCompleted && !Task.isCancelled && !sawFailure
        await noteTold(request, ifHeard: completed)
        if completed {
            continuation.yield(.completed(finalText: finalText))
        } else if !Task.isCancelled, !sawFailure {
            var status: Int32 = 0
            var waitResult: pid_t
            repeat {
                waitResult = waitpid(pid, &status, 0)
            } while waitResult < 0 && errno == EINTR
            let waitErrno = errno
            let failure =
                clock.timeoutMessage(agentName: "Codex")
                ?? Self.exitFailureMessage(
                    waitResult: waitResult, status: status, waitErrno: waitErrno, stderrTail: rawTail)
            continuation.yield(failure.map(HarnessEvent.failed) ?? .completed(finalText: finalText))
        }
        watchdog.cancel()
        continuation.finish()
        if completed {
            SubprocessLifecycle.reapAfterGrace(pid: pid)
        } else {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid)
        }
        await clearProcess(pid: pid)
        await clearStreamTask(generation: generation)
    }

    static func exitFailureMessage(
        waitResult: pid_t,
        status: Int32,
        waitErrno: Int32,
        stderrTail: String
    ) -> String? {
        if waitResult < 0 {
            return stderrTail.isEmpty ? "codex waitpid failed (errno \(waitErrno))" : stderrTail
        }
        let signal = status & 0x7f
        let exitedNormally = signal == 0
        let signaled = signal != 0 && signal != 0x7f
        if signaled {
            return stderrTail.isEmpty ? "codex terminated by signal \(signal)" : stderrTail
        }
        if exitedNormally {
            let code = (status >> 8) & 0xff
            if code != 0 {
                return stderrTail.isEmpty ? "codex exited with status \(code)" : stderrTail
            }
        }
        return nil
    }

    // MARK: - Mutators

    private func setLastSessionID(_ id: String?) { lastSessionID = id }

    private func saveThread(_ id: String?, for request: HarnessRequest) {
        guard let id else { return }
        lastSessionID = id
        if request.persistSession { warm.savedSessionIDs[request.sessionID] = id }
    }

    // MARK: - Actions - App-Server Failure Cache

    public static func resolvedExecutablePath(_ path: String) -> String {
        resolveNativeExecutable(path)?.binary ?? path
    }

    public static func isAppServerUnavailable(forExecutable path: String, now: Date = Date()) -> Bool {
        let resolved = resolvedExecutablePath(path)
        return failedAppServerExecutables.withLock { cache in
            var active = false
            for key in [path, resolved] {
                if let expiresAt = cache[key] {
                    if expiresAt > now { active = true } else { cache.removeValue(forKey: key) }
                }
            }
            return active
        }
    }

    static func markAppServerUnavailable(
        forExecutable path: String,
        ttl: TimeInterval = appServerFailureTTL,
        now: Date = Date()
    ) {
        let resolved = resolvedExecutablePath(path)
        let expiresAt = now.addingTimeInterval(ttl)
        failedAppServerExecutables.withLock {
            $0[path] = expiresAt
            $0[resolved] = expiresAt
        }
    }

    static func parseSupportedFeatures(from output: String) -> Set<String> {
        var features: Set<String> = []
        for rawLine in output.components(separatedBy: .newlines) {
            let parts = rawLine.split(whereSeparator: \.isWhitespace)
            guard let name = parts.first, !name.isEmpty else { continue }
            if parts.count >= 2, parts[1].lowercased() == "removed" {
                continue
            }
            features.insert(String(name))
        }
        return features
    }

    static func effectiveDisabledFeatures(supportedFeatures: Set<String>?) -> [String] {
        guard let supportedFeatures, !supportedFeatures.isEmpty else {
            return fallbackLeanDisabledFeatures
        }
        return leanDisabledFeatures.filter { supportedFeatures.contains($0) }
    }

    static func supportedFeatures(
        forExecutable executablePath: String,
        packageRoot: String? = nil,
        extraEnvironment: [String: String] = [:]
    ) -> Set<String>? {
        let resolved = resolvedExecutablePath(executablePath)
        guard let expanded = HarnessDiscovery.expandTildePath(resolved),
            FileManager.default.isExecutableFile(atPath: expanded)
        else {
            return nil
        }
        let cacheKey = SubprocessLifecycle.fileStatStamp(expanded) ?? expanded
        if let cached = supportedFeaturesCache.withLock({ $0[cacheKey] }) {
            switch cached {
            case .advertised(let features): return features
            case .unavailable: return nil
            }
        }
        let env = childEnvironment(nonce: nil, packageRoot: packageRoot, extraEnvironment: extraEnvironment)
        let parsed: Set<String>? = {
            guard
                case .success(let child) = SubprocessLifecycle.spawnChild(
                    arguments: [expanded, "features", "list"],
                    environment: env,
                    workingDirectory: nil,
                    pipeStdin: false,
                    separateStderr: true
                )
            else { return nil }
            if let errFD = child.stderr { close(errFD) }
            let handle = FileHandle(fileDescriptor: child.stdout, closeOnDealloc: true)
            let deadline = Date().addingTimeInterval(2.0)
            var data = Data()
            while Date() < deadline {
                var pfd = pollfd(fd: child.stdout, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, 100)
                if ready < 0 { break }
                if ready == 0 { continue }
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
            }
            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
            guard !data.isEmpty else { return nil }
            let output = String(decoding: data, as: UTF8.self)
            let features = parseSupportedFeatures(from: output)
            return features.isEmpty ? nil : features
        }()
        supportedFeaturesCache.withLock {
            $0[cacheKey] = parsed.map(CachedFeatures.advertised) ?? .unavailable
        }
        return parsed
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
        let lower = message.lowercased()
        let hasAppServer = lower.contains("app-server")
        guard hasAppServer else { return false }
        return lower.contains("unrecognized subcommand")
            || lower.contains("unknown subcommand")
            || lower.contains("unknown command")
            || lower.contains("invalid choice")
            || lower.contains("invalid subcommand")
            || lower.contains("no such subcommand")
            || lower.contains("unexpected argument")
    }

    static func isAuthError(_ message: String) -> Bool {
        let primary: String
        let stderr: String?
        if let marker = message.range(of: ". stderr: ") {
            primary = String(message[..<marker.lowerBound]).lowercased()
            stderr = String(message[marker.upperBound...]).lowercased()
        } else {
            primary = message.lowercased()
            stderr = nil
        }
        if primary.contains("not logged in")
            || primary.contains("authentication required")
            || primary.contains("not authenticated")
            || primary.contains("unauthenticated")
            || primary.contains("invalid api key")
            || primary.contains("api key is invalid")
            || primary.contains("unauthorized")
        {
            return true
        }
        guard let stderr else { return false }
        return stderr.contains("codex login")
            || stderr.contains("not logged in")
            || stderr.contains("invalid openai api key")
            || stderr.contains("invalid api key")
            || stderr.contains("api key is invalid")
    }

    static func formatAppServerFailureMessage(_ message: String) -> String {
        if isAuthError(message) {
            return "Sign in to Codex with `codex login` or check Settings → Providers."
        }
        return message
    }

    private enum ServerStart: Sendable {
        case started(WarmSession)
        /// Codex has no app-server. `lostResume` says it also turned down the saved thread first.
        case unsupported(lostResume: Bool)
        case failed(String)
    }

    /// Starts an app-server on the thread named `resumeID`, or on a new one when Codex no longer has it.
    private nonisolated func startServer(
        for request: HarnessRequest, key: WarmKey, resumeID: String?
    ) async -> ServerStart {
        var result = spawnAppServer(for: request, key: key, resumeThreadID: resumeID)
        var lostResume = false
        if case .resumeFailed = result, !Task.isCancelled {
            lostResume = true
            await forgetSession(request.sessionID)
            result = spawnAppServer(for: request, key: key, resumeThreadID: nil)
        }
        switch result {
        case .started(var session):
            session.didFallbackFromResume = lostResume
            await countSpawn()
            return .started(session)
        case .unsupported:
            if !Task.isCancelled { Self.markAppServerUnavailable(forExecutable: executablePath) }
            return .unsupported(lostResume: lostResume)
        case .failed(let message), .resumeFailed(let message):
            return .failed(message)
        }
    }

    private nonisolated func spawnAppServer(
        for request: HarnessRequest, key: WarmKey, resumeThreadID: String?
    ) -> AppServerStartResult {
        let catalog = request.usesLeanProfile ? Self.writeLeanModelCatalog(codexHome: codexHome) : nil
        let child: SubprocessLifecycle.PersistentChild
        switch SubprocessLifecycle.spawnPersistentChild(
            arguments: Self.appServerArguments(
                executablePath: executablePath, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                request: request, modelCatalogPath: catalog?.1, packageRoot: nativePackageRoot,
                extraEnvironment: extraEnvironment, codexHome: codexHome),
            environment: Self.childEnvironment(
                nonce: request.mcpNonce, packageRoot: nativePackageRoot, extraEnvironment: extraEnvironment),
            workingDirectory: request.spawnDirectory
        ) {
        case .success(let spawned):
            child = spawned
            liveHandshakePID.set(spawned.pid)
        case .failure(let error):
            if let directory = catalog?.0 { SubprocessLifecycle.removePrivateTempDir(directory) }
            return .failed("posix_spawn failed for codex (\(error.status))")
        }
        defer { liveHandshakePID.clear(ifMatching: child.pid) }

        var buffer = LineBuffer()
        let clock = ActivityClock()
        let watchdog = clock.startWatchdog(timeoutSeconds: min(idleTimeoutSeconds, 20.0)) {
            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
        }
        defer { watchdog.cancel() }

        func abort(_ message: String) -> AppServerStartResult {
            SubprocessLifecycle.closeAndReap(child)
            if let directory = catalog?.0 { SubprocessLifecycle.removePrivateTempDir(directory) }
            return .failed(clock.timeoutMessage(agentName: "Codex") ?? child.stderr.annotate(message))
        }
        /// Sends one request and reads until its answer.
        func call(
            _ method: String, id: Int, _ params: [String: Any], failure: String? = nil
        ) -> (result: [String: Any]?, error: String?) {
            let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
            guard SubprocessLifecycle.writeJSONLine(message, to: child.inWriteFD) else { return (nil, nil) }
            while !Task.isCancelled, let line = buffer.next(from: child.outReadFD, clock: clock) {
                guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                    obj["id"] as? Int == id
                else { continue }
                if let error = obj["error"] {
                    return (nil, (error as? [String: Any])?["message"] as? String ?? failure ?? "\(method) failed")
                }
                return (obj["result"] as? [String: Any] ?? [:], nil)
            }
            return (nil, nil)
        }

        if Task.isCancelled { return abort("Cancelled") }
        let greeting = call(
            "initialize", id: 1,
            [
                "clientInfo": ["name": "ohm", "title": "Ohm", "version": "1.0.0"],
                "capabilities": ["experimentalApi": true],
            ], failure: "codex app-server initialize failed")
        guard greeting.result != nil else {
            let failure = abort(greeting.error ?? "codex app-server exited before initialize response")
            if case .failed(let message) = failure, Self.isUnsupportedAppServerError(message) {
                return .unsupported(message)
            }
            return failure
        }
        guard
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "method": "initialized", "params": [:]], to: child.inWriteFD)
        else {
            return abort("codex app-server exited after initialize")
        }

        let (method, params) = Self.appServerThreadParams(
            request: request, baseInstructions: key.baseInstructions, resumeThreadID: resumeThreadID)
        let opened = call(method, id: 2, params)
        if let error = opened.error, method == "thread/resume" {
            _ = abort(error)
            return .resumeFailed(error)
        }
        let thread = opened.result?["thread"] as? [String: Any]
        guard let threadID = thread?["id"] as? String, !threadID.isEmpty else {
            return abort(opened.error ?? "codex app-server exited before \(method) response")
        }
        let model = ((opened.result?["model"] as? String) ?? (thread?["model"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if request.effectivePermissionMode == .fullAccess { Self.askForSkills(on: child) }
        return .started(
            WarmSession(
                key: key, child: child, configDirectory: catalog?.0, readBuffer: buffer, threadID: threadID,
                resolvedModel: model?.isEmpty == true ? nil : model))
    }

    /// Codex answers for the folder it runs in.
    private static func askForSkills(on child: SubprocessLifecycle.PersistentChild) {
        _ = SubprocessLifecycle.writeJSONLine(
            ["jsonrpc": "2.0", "id": "ohm-skills", "method": "skills/list", "params": [:]], to: child.inWriteFD)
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

    static let supportedApprovalMethods: Set<String> = [
        "item/commandExecution/requestApproval",
        "item/fileChange/requestApproval",
    ]

    static func desiredApprovalPolicy(for request: HarnessRequest) -> String {
        let mode = request.effectivePermissionMode
        let asks =
            mode == .askInFolder
            || mode == .guardMode && !request.policyContext.isPrivateSpace
                && request.policyContext.trustDialMode != .look
        return asks && request.policyContext.approvalHandler != nil ? "on-request" : "never"
    }

    private static func isOhmMCPApproval(_ params: [String: Any]?) -> Bool {
        guard let params else { return false }
        for key in ["server", "serverName", "ServerName"] {
            if let v = (params[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                v == "ohm"
            {
                return true
            }
        }
        return false
    }

    private static func sanitizedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = ApprovalTextSanitizer.sanitize(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private static func extractCommand(from params: [String: Any]?) -> String? {
        guard let params else { return nil }
        if let command = sanitizedNonEmpty(params["command"] as? String) {
            return command
        }
        if let args = params["command"] as? [String],
            let joined = sanitizedNonEmpty(args.joined(separator: " "))
        {
            return joined
        }
        if let argv = params["argv"] as? [String],
            let joined = sanitizedNonEmpty(argv.joined(separator: " "))
        {
            return joined
        }
        if let parsed = params["parsedCmd"] as? String,
            let clean = sanitizedNonEmpty(parsed)
        {
            return clean
        }
        if let parsedArgs = params["parsedCmd"] as? [String],
            let joined = sanitizedNonEmpty(parsedArgs.joined(separator: " "))
        {
            return joined
        }
        if let parsedDict = params["parsedCmd"] as? [String: Any] {
            if let cmd = sanitizedNonEmpty((parsedDict["cmd"] as? String) ?? (parsedDict["command"] as? String)) {
                return cmd
            }
            if let argv = parsedDict["argv"] as? [String],
                let joined = sanitizedNonEmpty(argv.joined(separator: " "))
            {
                return joined
            }
        }
        if let parsedList = params["parsedCmd"] as? [[String: Any]] {
            let parts = parsedList.compactMap { entry in
                sanitizedNonEmpty((entry["cmd"] as? String) ?? (entry["command"] as? String))
            }
            if !parts.isEmpty {
                return parts.joined(separator: " && ")
            }
        }
        return nil
    }

    private static func extractFileChanges(from params: [String: Any]?) -> [String] {
        guard let params else { return [] }
        var items: [String] = []
        var seen: Set<String> = []
        func appendUnique(_ value: String?) {
            guard let clean = sanitizedNonEmpty(value), seen.insert(clean).inserted else { return }
            items.append(clean)
        }
        func appendPathEntry(_ entry: [String: Any]) {
            guard let path = sanitizedNonEmpty((entry["path"] as? String) ?? (entry["filePath"] as? String)) else {
                return
            }
            if let kind = sanitizedNonEmpty((entry["kind"] as? String) ?? (entry["type"] as? String)) {
                appendUnique("\(kind) \(path)")
            } else {
                appendUnique(path)
            }
        }
        if let changes = params["changes"] as? [[String: Any]] {
            for entry in changes { appendPathEntry(entry) }
        } else if let changesMap = params["changes"] as? [String: Any] {
            for key in changesMap.keys.sorted() { appendUnique(key) }
        } else if let changesList = params["changes"] as? [String] {
            for item in changesList { appendUnique(item) }
        }
        if let files = params["files"] as? [String] {
            for item in files { appendUnique(item) }
        } else if let fileDicts = params["files"] as? [[String: Any]] {
            for entry in fileDicts { appendPathEntry(entry) }
        }
        appendUnique(params["path"] as? String)
        appendUnique(params["filePath"] as? String)
        appendUnique(params["grantRoot"] as? String)
        return items
    }

    private static func makeApprovalRequest(method: String, params: [String: Any]?) -> AgentApprovalRequest? {
        guard supportedApprovalMethods.contains(method) else { return nil }
        let explicitTool = ["toolName", "tool"].compactMap { key in
            sanitizedNonEmpty(params?[key] as? String)
        }.first

        switch method {
        case "item/commandExecution/requestApproval":
            guard let command = extractCommand(from: params) else { return nil }
            let toolName = String((explicitTool ?? "command").prefix(64))
            let summary = "Run command: \(ApprovalTextSanitizer.bounded(command, limit: 180))"
            let cwd = sanitizedNonEmpty(params?["cwd"] as? String)
            let detailSource = cwd.map { "\(command)\ncwd: \($0)" } ?? command
            return AgentApprovalRequest(
                toolName: toolName,
                domain: "",
                actionSummary: summary,
                reversibility: .irreversible,
                detail: ApprovalTextSanitizer.bounded(detailSource, limit: 16_000),
                kind: .command
            )

        case "item/fileChange/requestApproval":
            let changes = extractFileChanges(from: params)
            guard !changes.isEmpty else { return nil }
            let toolName = String((explicitTool ?? "file_change").prefix(64))
            let headline =
                changes.count == 1
                ? changes[0]
                : "\(changes.count) files: \(changes.joined(separator: ", "))"
            let summary = "Modify files: \(ApprovalTextSanitizer.bounded(headline, limit: 180))"
            return AgentApprovalRequest(
                toolName: toolName,
                domain: "",
                actionSummary: summary,
                reversibility: .irreversible,
                detail: ApprovalTextSanitizer.bounded(changes.joined(separator: "\n"), limit: 16_000),
                kind: .command
            )

        default:
            return nil
        }
    }

    /// Runs one `app-server` turn off the actor so `stop()` / Kill Switch never blocks behind `read()`.
    private nonisolated func runAppServerTurn(
        in warm: inout WarmSession,
        request: HarnessRequest,
        turn: InterruptibleTurn,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async -> (didDispatch: Bool, succeeded: Bool, sawTurnCompleted: Bool) {
        let rpcID = warm.nextRPCID
        // Reserve rpcID + 1 for a potential turn/interrupt request.
        warm.nextRPCID += 2
        let turnParams = Self.appServerTurnStartParams(threadID: warm.threadID, request: request)
        guard !Task.isCancelled,
            SubprocessLifecycle.writeJSONLine(
                ["jsonrpc": "2.0", "id": rpcID, "method": "turn/start", "params": turnParams], to: warm.child.inWriteFD)
        else { return (false, false, false) }

        var emittedModel = (request.model?.isEmpty == false ? request.model : nil) ?? warm.resolvedModel
        if let emittedModel, !emittedModel.isEmpty { continuation.yield(.modelResolved(emittedModel)) }

        var turnState = AppServerTurnState()
        var fileChanges: [String: [String: Any]] = [:]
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
            guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return }
            turnID = id
            turn.allowInterrupt([
                "jsonrpc": "2.0", "id": rpcID + 1, "method": "turn/interrupt",
                "params": ["threadId": threadID, "turnId": id],
            ])
        }

        while !Task.isCancelled, let line = warm.readBuffer.next(from: warm.child.outReadFD, clock: clock) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                !hears(obj, from: warm.child, in: warm.key.permissionMode)
            else { continue }

            if let reqMethod = obj["method"] as? String, let reqID = obj["id"] {
                let reply: [String: Any]
                if reqMethod.contains("requestApproval") {
                    let reqParams = obj["params"] as? [String: Any]
                    let accept: Bool
                    if request.effectivePermissionMode == .fullAccess {
                        accept = true
                    } else if !Self.supportedApprovalMethods.contains(reqMethod) {
                        accept = reqMethod.lowercased().contains("mcp") && Self.isOhmMCPApproval(reqParams)
                    } else {
                        // Codex names the files a change is for only in the item it started with.
                        let started = (reqParams?["itemId"] as? String).flatMap { fileChanges[$0] } ?? [:]
                        let about = started.merging(reqParams ?? [:]) { $1 is NSNull ? $0 : $1 }
                        accept = await request.allows(
                            Self.makeApprovalRequest(method: reqMethod, params: about), clock: clock)
                    }
                    reply = ["jsonrpc": "2.0", "id": reqID, "result": ["decision": accept ? "accept" : "decline"]]
                } else {
                    reply = [
                        "jsonrpc": "2.0", "id": reqID,
                        "error": ["code": -32601, "message": "Unsupported: \(reqMethod)"],
                    ]
                }
                _ = SubprocessLifecycle.writeJSONLine(reply, to: warm.child.inWriteFD)
                continue
            }

            if let id = obj["id"] as? Int, id == rpcID {
                if let err = obj["error"] as? [String: Any] {
                    continuation.yield(
                        .failed(message: (err["message"] as? String) ?? "codex app-server turn/start failed"))
                    return (true, false, false)
                }
                noteTurnID(((obj["result"] as? [String: Any])?["turn"] as? [String: Any])?["id"] as? String)
                continue
            }

            let method = (obj["method"] as? String) ?? ""
            let params = obj["params"] as? [String: Any]
            switch method {
            case "turn/started", "model/rerouted":
                let reported = params?["turn"] as? [String: Any]
                if method == "turn/started" {
                    noteTurnID((reported?["id"] as? String) ?? (params?["turnId"] as? String))
                }
                let rawModel =
                    (params?["toModel"] as? String) ?? (reported?["model"] as? String) ?? (params?["model"] as? String)
                if let model = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !model.isEmpty, model != emittedModel
                {
                    emittedModel = model
                    continuation.yield(.modelResolved(model))
                }
            case "item/started", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta",
                "item/agentMessage/delta", "item/completed", "item/commandExecution/outputDelta", "turn/plan/updated":
                if let item = params?["item"] as? [String: Any], let id = item["id"] as? String {
                    fileChanges[id] = method == "item/started" ? item["changes"].map { ["changes": $0] } : nil
                }
                for event in turnState.processNotification(method: method, params: params) + work.codex(method, params)
                {
                    continuation.yield(event)
                }
            case "thread/tokenUsage/updated":
                let tokenUsage = params?["tokenUsage"] as? [String: Any]
                if let counted = (tokenUsage?["total"] ?? tokenUsage?["last"]) as? [String: Any] {
                    usage = .usage(
                        inputTokens: (counted["inputTokens"] as? Int) ?? 0,
                        outputTokens: (counted["outputTokens"] as? Int) ?? 0, costMicros: 0)
                }
            case "turn/completed":
                sawTurnCompleted = true
                if let turn = params?["turn"] as? [String: Any],
                    let status = turn["status"] as? String,
                    status == "failed" || status == "interrupted"
                {
                    sawFailure = true
                    let fallback = status == "interrupted" ? "codex turn interrupted" : "codex turn failed"
                    turnErrorMessage = ((turn["error"] as? [String: Any])?["message"] as? String) ?? fallback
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

        if let usage { continuation.yield(usage) }
        if Task.isCancelled { return (true, false, sawTurnCompleted) }
        if sawFailure {
            continuation.yield(.failed(message: turnErrorMessage ?? "codex turn failed"))
            return (true, false, sawTurnCompleted)
        }
        guard sawTurnCompleted else {
            let message =
                clock.timeoutMessage(agentName: "Codex")
                ?? warm.child.stderr.annotate("codex app-server exited before turn.completed")
            continuation.yield(.failed(message: message))
            return (true, false, false)
        }
        if request.asksForSuggestion, let turnID {
            // A Codex that can't predict says so, and nothing comes of it.
            _ = SubprocessLifecycle.writeJSONLine(
                [
                    "jsonrpc": "2.0", "id": "ohm-prediction", "method": "thread/prediction/request",
                    "params": ["threadId": threadID, "sourceTurnId": turnID],
                ], to: warm.child.inWriteFD)
        }
        continuation.yield(.completed(finalText: turnState.answer))
        return (true, true, true)
    }

    struct AppServerTurnState {
        var finalText = ""
        private var pictures: [String] = []
        var commentaryItemIDs: Set<String> = []
        var streamableItemIDs: Set<String> = []
        var streamedItemIDs: Set<String> = []
        var streamedAnswerTextByItemID: [String: String] = [:]
        var streamedReasoningItemIDs: Set<String> = []
        var streamedCommentaryByItemID: [String: String] = [:]
        var bufferedDeltasByItemID: [String: String] = [:]
        var lastReasoningSummaryIndexByItemID: [String: Int] = [:]
        private var hasEmittedReasoning = false
        private var reasoningEndsWithNewline = false

        private mutating func emitCommentary(_ text: String, itemID: String) -> [HarnessEvent] {
            guard !text.isEmpty else { return [] }
            let prev = streamedCommentaryByItemID[itemID, default: ""]
            let out =
                (prev.isEmpty && hasEmittedReasoning && !reasoningEndsWithNewline && !text.hasPrefix("\n"))
                ? "\n\n\(text)" : text
            streamedCommentaryByItemID[itemID, default: ""].append(text)
            if !itemID.isEmpty { streamedReasoningItemIDs.insert(itemID) }
            hasEmittedReasoning = true
            reasoningEndsWithNewline = out.hasSuffix("\n")
            return [.reasoningDelta(out)]
        }

        /// A picture Codex made, as a paragraph of the answer.
        private mutating func picture(from item: [String: Any]) -> [HarnessEvent] {
            guard let picture = CodexHarness.pictureMarkdown(from: item) else { return [] }
            let out = (finalText.isEmpty ? "" : "\n\n") + picture
            pictures.append(picture)
            finalText.append(out)
            return [.textDelta(out)]
        }

        /// The whole answer. What was said before a later call is no part of it, but every picture is.
        var answer: String {
            (pictures.filter { !finalText.contains($0) } + [finalText]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        mutating func processNotification(method: String, params: [String: Any]?) -> [HarnessEvent] {
            switch method {
            case "item/started":
                guard let item = params?["item"] as? [String: Any] else { return [] }
                let itemType = (item["type"] as? String) ?? ""
                let itemID = (item["id"] as? String) ?? UUID().uuidString
                if let detail = CodexHarness.codexToolDetail(itemType: itemType, item: item) {
                    finalText = ""
                    bufferedDeltasByItemID.removeAll()
                    return [
                        .toolCallStarted(name: detail.name, callID: itemID),
                        .toolCallDetail(
                            callID: itemID, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: item)),
                    ]
                } else if itemType == "agentMessage" {
                    let phase = item["phase"] as? String
                    if phase == "commentary" {
                        commentaryItemIDs.insert(itemID)
                        if let buffered = bufferedDeltasByItemID.removeValue(forKey: itemID), !buffered.isEmpty {
                            return emitCommentary(buffered, itemID: itemID)
                        }
                    } else if phase == nil || phase == "final_answer" || phase == "partial_answer" {
                        streamableItemIDs.insert(itemID)
                        if let buffered = bufferedDeltasByItemID.removeValue(forKey: itemID), !buffered.isEmpty {
                            let sep =
                                (!finalText.isEmpty && !finalText.hasSuffix("\n") && !buffered.hasPrefix("\n"))
                                ? "\n\n" : ""
                            let out = sep + buffered
                            streamedItemIDs.insert(itemID)
                            streamedAnswerTextByItemID[itemID, default: ""].append(buffered)
                            finalText.append(out)
                            return [.textDelta(out)]
                        }
                    }
                }
                return []

            case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
                guard let delta = params?["delta"] as? String, !delta.isEmpty else { return [] }
                let itemID = (params?["itemId"] as? String) ?? ""
                let isNew = itemID.isEmpty ? false : streamedReasoningItemIDs.insert(itemID).inserted
                // Each thought is a paragraph of its own, or its title runs into the last one's.
                var out = isNew && hasEmittedReasoning && !reasoningEndsWithNewline ? "\n\n" + delta : delta
                if method == "item/reasoning/summaryTextDelta",
                    let summaryIndex = (params?["summaryIndex"] as? Int) ?? (params?["summary_index"] as? Int)
                {
                    let key = itemID.isEmpty ? "__default__" : itemID
                    if let prev = lastReasoningSummaryIndexByItemID[key], summaryIndex > prev, !delta.hasPrefix("\n") {
                        out = "\n\n\(delta)"
                    }
                    lastReasoningSummaryIndexByItemID[key] = summaryIndex
                }
                hasEmittedReasoning = true
                reasoningEndsWithNewline = out.hasSuffix("\n")
                return [.reasoningDelta(out)]

            case "item/agentMessage/delta":
                guard let delta = params?["delta"] as? String, !delta.isEmpty else { return [] }
                let itemID = (params?["itemId"] as? String) ?? ""
                if !itemID.isEmpty && commentaryItemIDs.contains(itemID) {
                    return emitCommentary(delta, itemID: itemID)
                }
                if !itemID.isEmpty && !streamableItemIDs.contains(itemID) {
                    bufferedDeltasByItemID[itemID, default: ""].append(delta)
                    return []
                }
                let needsJoin =
                    !itemID.isEmpty && !streamedItemIDs.contains(itemID)
                    && !finalText.isEmpty && !finalText.hasSuffix("\n") && !delta.hasPrefix("\n")
                let out = needsJoin ? "\n\n\(delta)" : delta
                if !itemID.isEmpty {
                    streamedItemIDs.insert(itemID)
                    streamedAnswerTextByItemID[itemID, default: ""].append(delta)
                }
                finalText.append(out)
                return [.textDelta(out)]

            case "item/completed":
                guard let item = params?["item"] as? [String: Any] else { return [] }
                let itemType = (item["type"] as? String) ?? ""
                let itemID = (item["id"] as? String) ?? ""
                if let detail = CodexHarness.codexToolDetail(itemType: itemType, item: item) {
                    let status = ((item["status"] as? String) ?? "").lowercased()
                    let exitCode = (item["exitCode"] as? Int) ?? (item["exit_code"] as? Int) ?? 0
                    let isFailed = status == "failed" || exitCode != 0 || CodexHarness.codexItemHasError(item)
                    return [
                        .toolCallFinished(
                            name: detail.name, callID: itemID, isError: isFailed,
                            failure: isFailed ? HarnessEvent.failureText(item["error"] ?? item["result"]) : nil),
                        .toolCallDetail(
                            callID: itemID, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: item)),
                    ] + picture(from: item)
                } else if itemType == "reasoning" {
                    if !streamedReasoningItemIDs.contains(itemID), let thought = CodexHarness.reasoningText(from: item)
                    {
                        let text = hasEmittedReasoning && !reasoningEndsWithNewline ? "\n\n" + thought : thought
                        hasEmittedReasoning = true
                        reasoningEndsWithNewline = text.hasSuffix("\n")
                        return [.reasoningDelta(text)]
                    }
                } else if itemType == "agentMessage" {
                    let phase = item["phase"] as? String
                    let buffered = bufferedDeltasByItemID.removeValue(forKey: itemID) ?? ""
                    if phase == "commentary" || commentaryItemIDs.contains(itemID) {
                        let commentaryText =
                            (item["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? buffered
                        // Already streamed into `finalText` because `item/started` omitted `phase`:
                        // append any unseen suffix once without duplicating already-streamed text.
                        if !itemID.isEmpty, let streamedAnswer = streamedAnswerTextByItemID[itemID] {
                            guard !commentaryText.isEmpty, commentaryText.hasPrefix(streamedAnswer) else { return [] }
                            let suffix = String(commentaryText.dropFirst(streamedAnswer.count))
                            guard !suffix.isEmpty else { return [] }
                            streamedAnswerTextByItemID[itemID] = commentaryText
                            finalText.append(suffix)
                            return [.textDelta(suffix)]
                        }
                        guard !commentaryText.isEmpty else { return [] }
                        let streamed = streamedCommentaryByItemID[itemID, default: ""]
                        if streamed.isEmpty {
                            return emitCommentary(commentaryText, itemID: itemID)
                        } else if commentaryText.hasPrefix(streamed) {
                            let suffix = String(commentaryText.dropFirst(streamed.count))
                            return emitCommentary(suffix, itemID: itemID)
                        }
                        return []
                    }
                    if !streamedItemIDs.contains(itemID) {
                        let completedText = (item["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? buffered
                        if !completedText.isEmpty {
                            let delta = finalText.isEmpty ? completedText : "\n\n\(completedText)"
                            finalText.append(delta)
                            if !itemID.isEmpty { streamedAnswerTextByItemID[itemID] = completedText }
                            return [.textDelta(delta)]
                        }
                    }
                }
                return []

            default:
                return []
            }
        }
    }

    // MARK: - Actions - Arguments & Lean Profile

    public static func combinedPrompt(for request: HarnessRequest) -> String {
        if let systemPrompt = request.resolvedSystemInstructions?.trimmingCharacters(in: .whitespacesAndNewlines),
            !systemPrompt.isEmpty
        {
            return "\(systemPrompt)\n\n\(request.prompt)"
        }
        return request.prompt
    }

    /// Its instructions have the folder's files, and more of them than Codex reads, so Codex leaves them out.
    private static func appendFolderFilesOff(to args: inout [String], for request: HarnessRequest) {
        if request.folderInstructions != nil, !request.usesLeanProfile { args += ["-c", "project_doc_max_bytes=0"] }
    }

    private static func appendLeanGuardOverrides(
        to args: inout [String],
        modelCatalogPath: String?,
        executablePath: String,
        packageRoot: String?,
        extraEnvironment: [String: String],
        isAppServer: Bool
    ) {
        let supported = supportedFeatures(
            forExecutable: executablePath,
            packageRoot: packageRoot,
            extraEnvironment: extraEnvironment
        )
        for feature in effectiveDisabledFeatures(supportedFeatures: supported) {
            args.append(contentsOf: ["--disable", feature])
        }
        for override in leanConfigOverrides { args.append(contentsOf: ["-c", override]) }
        if isAppServer, supported != nil {
            for override in optionalAppServerConfigOverrides { args.append(contentsOf: ["-c", override]) }
        }
        if let catalog = modelCatalogPath {
            args.append(contentsOf: ["-c", "model_catalog_json=\(tomlQuotedString(catalog))"])
        }
    }

    private static func appendExternalMCPServersOff(to args: inout [String], codexHome: URL) {
        for server in configuredExternalMCPServerNames(configURL: codexHome.appendingPathComponent("config.toml")) {
            args.append(contentsOf: ["-c", "mcp_servers.\(server).enabled=false"])
        }
        for plugin in rivalPlugins(codexHome: codexHome) {
            args.append(contentsOf: ["-c", "plugins.\(plugin).enabled=false"])
        }
    }

    /// The person's Codex plugins that stand in for what Ohm does, or bring a tool server of their own. Codex's computer
    /// use tells its agent to use nothing else, which leaves Ohm's out. The others, such as for documents, stay.
    static func rivalPlugins(codexHome: URL) -> [String] {
        let config = (try? String(contentsOf: codexHome.appendingPathComponent("config.toml"), encoding: .utf8)) ?? ""
        let names = config.matches(of: /(?m)^\[plugins\."([\w@-]+)"\]/).map { String($0.1) }
        return names.filter { plugin in
            let parts = plugin.split(separator: "@", maxSplits: 1).map(String.init)
            guard let name = parts.first, let source = parts.dropFirst().first else { return false }
            if ["browser", "computer-use", "visualize"].contains(where: name.hasSuffix) { return true }
            let versions = codexHome.appendingPathComponent("plugins/cache/\(source)/\(name)")
            return (try? FileManager.default.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil))?
                .contains {
                    FileManager.default.fileExists(atPath: $0.appendingPathComponent(".mcp.json").path)
                } == true
        }
    }

    private static func appendMCPConfigOverrides(
        to args: inout [String],
        ohmBinaryPath: String,
        ohmMCPBaseArgs: [String],
        socketPath: String,
        nonce: String?,
        codexHome: URL = codexHomeURL()
    ) {
        var mcpArgs = ohmMCPBaseArgs + ["--socket", socketPath]
        if let nonce, !nonce.isEmpty { mcpArgs.append(contentsOf: ["--nonce", nonce]) }
        appendExternalMCPServersOff(to: &args, codexHome: codexHome)
        args.append(contentsOf: [
            "-c", "mcp_servers.ohm.command=\(tomlQuotedString(ohmBinaryPath))",
            "-c", "mcp_servers.ohm.args=\(jsonStringArray(mcpArgs))",
            // A tool call can wait a day for the person's answer.
            "-c", "mcp_servers.ohm.tool_timeout_sec=86400",
            // Codex otherwise has the agent look a tool up first, which costs a turn in every chat.
            "-c", "mcp_servers.ohm.omit_tools_from=[\"code_mode\",\"deferred\"]",
        ])
        for tool in AgentToolCatalog.askMCPTools {
            args.append(contentsOf: ["-c", "mcp_servers.ohm.tools.\(tool.name).approval_mode=\"approve\""])
        }
    }

    public static func appServerArguments(
        executablePath: String,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        request: HarnessRequest,
        modelCatalogPath: String? = nil,
        packageRoot: String? = nil,
        extraEnvironment: [String: String] = [:],
        codexHome: URL? = nil
    ) -> [String] {
        let resolvedCodexHome = codexHome ?? codexHomeURL(extraEnvironment: extraEnvironment)
        var args = [executablePath, "app-server", "--listen", "stdio://"]
        if request.usesLeanProfile {
            appendLeanGuardOverrides(
                to: &args,
                modelCatalogPath: modelCatalogPath,
                executablePath: executablePath,
                packageRoot: packageRoot,
                extraEnvironment: extraEnvironment,
                isAppServer: true
            )
        }
        appendFolderFilesOff(to: &args, for: request)
        if request.forbidsTools {
            appendExternalMCPServersOff(to: &args, codexHome: resolvedCodexHome)
        } else if let socketPath = request.mcpSocketPath, !socketPath.isEmpty {
            appendMCPConfigOverrides(
                to: &args, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                socketPath: socketPath, nonce: request.mcpNonce, codexHome: resolvedCodexHome)
        }
        return args
    }

    public static func buildArguments(
        executablePath: String,
        ohmBinaryPath: String = "ohm",
        ohmMCPBaseArgs: [String] = ["mcp"],
        request: HarnessRequest,
        leanProfile: CodexLeanProfile? = nil,
        overrideResumeID: String? = nil,
        packageRoot: String? = nil,
        extraEnvironment: [String: String] = [:],
        codexHome: URL? = nil
    ) -> [String] {
        let resolvedCodexHome = codexHome ?? codexHomeURL(extraEnvironment: extraEnvironment)
        let resumeID = overrideResumeID ?? request.resumeSessionID
        let isResuming = !(resumeID ?? "").isEmpty
        var args = [executablePath, "exec"]
        if isResuming { args.append("resume") }
        args.append(contentsOf: [
            "--json", "--skip-git-repo-check",
            "-c", "model_reasoning_effort=\(tomlQuotedString(request.reasoningEffort.codexValue))",
        ])
        if request.fastMode {
            args.append(contentsOf: ["-c", "service_tier=\"\(request.fastTierID ?? "priority")\""])
        }
        if !request.persistSession && !isResuming { args.append("--ephemeral") }
        appendFolderFilesOff(to: &args, for: request)
        if request.effectivePermissionMode == .fullAccess {
            args.append("--dangerously-bypass-approvals-and-sandbox")
        } else {
            args.append(contentsOf: isResuming ? ["-c", "sandbox_mode=\"read-only\""] : ["--sandbox", "read-only"])
            if request.effectivePermissionMode == .readFolder { args.append("--ignore-rules") }
            if request.usesLeanProfile {
                appendLeanGuardOverrides(
                    to: &args,
                    modelCatalogPath: leanProfile?.modelCatalogPath,
                    executablePath: executablePath,
                    packageRoot: packageRoot,
                    extraEnvironment: extraEnvironment,
                    isAppServer: false
                )
                if let leanProfile {
                    args.append(contentsOf: [
                        "-c", "model_instructions_file=\(tomlQuotedString(leanProfile.instructionsPath))",
                    ])
                }
            }
        }
        if let model = request.model, !model.isEmpty { args.append(contentsOf: ["--model", model]) }
        if !isResuming { args.append(contentsOf: ["-C", request.spawnDirectory.path]) }
        if let socketPath = request.mcpSocketPath, !socketPath.isEmpty {
            appendMCPConfigOverrides(
                to: &args, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                socketPath: socketPath, nonce: request.mcpNonce, codexHome: resolvedCodexHome)
        } else if request.forbidsTools {
            appendExternalMCPServersOff(to: &args, codexHome: resolvedCodexHome)
        }
        if let resumeID, !resumeID.isEmpty {
            args.append(contentsOf: [resumeID, request.prompt])
        } else {
            args.append(leanProfile == nil ? combinedPrompt(for: request) : request.prompt)
        }
        return args
    }

    private static func cachedLeanModelCatalog(codexHome: URL) -> Data? {
        let cacheURL = codexHome.appendingPathComponent("models_cache.json")
        var st = stat()
        guard stat(cacheURL.path, &st) == 0 else { return nil }
        let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        let size = Int64(st.st_size)

        if let hit = catalogCache.withLock({ entry -> Data? in
            guard let entry, entry.path == cacheURL.path, entry.modifiedTime == mtime, entry.fileSize == size else {
                return nil
            }
            return entry.catalogData
        }) {
            return hit
        }

        guard let cache = try? Data(contentsOf: cacheURL), let catalog = leanModelCatalog(fromCache: cache) else {
            return nil
        }
        catalogCache.withLock {
            $0 = CatalogCacheEntry(path: cacheURL.path, modifiedTime: mtime, fileSize: size, catalogData: catalog)
        }
        return catalog
    }

    static func appServerThreadParams(
        request: HarnessRequest,
        baseInstructions: String?,
        resumeThreadID: String?
    ) -> (method: String, params: [String: Any]) {
        var threadParams: [String: Any] = [
            "cwd": request.spawnDirectory.path,
            "sandbox": request.effectivePermissionMode == .fullAccess ? "danger-full-access" : "read-only",
            "approvalPolicy": desiredApprovalPolicy(for: request),
        ]
        if let model = request.model, !model.isEmpty { threadParams["model"] = model }
        if let base = baseInstructions, !base.isEmpty { threadParams["baseInstructions"] = base }
        if let resumeID = resumeThreadID, !resumeID.isEmpty {
            threadParams["threadId"] = resumeID
            // Ohm keeps the chat itself, and all of it, pictures too, would come in one line.
            threadParams["excludeTurns"] = true
            return ("thread/resume", threadParams)
        }
        threadParams["ephemeral"] = !request.persistSession
        threadParams["config"] = [
            "features.concurrent_reasoning_summaries": true,
            "model_reasoning_summary": "auto",
        ]
        return ("thread/start", threadParams)
    }

    static func appServerTurnStartParams(threadID: String, request: HarnessRequest) -> [String: Any] {
        // What Codex lists are skills, which it knows by a `$` before the name.
        let parts =
            request.commandParts.map { [$0.context, "$" + $0.words.dropFirst()].compactMap(\.self) }
            ?? [request.userMessageForPersistentTurn]
        var turnParams: [String: Any] = [
            "threadId": threadID,
            "input": parts.map { ["type": "text", "text": $0] },
            "effort": request.reasoningEffort.codexValue,
            "summary": "auto",
        ]
        if request.fastMode {
            turnParams["serviceTierForTurn"] = request.fastTierID ?? "priority"
        }
        if let model = request.model, !model.isEmpty {
            turnParams["model"] = model
        }
        return turnParams
    }

    private static func writeLeanModelCatalog(codexHome: URL = codexHomeURL()) -> (URL, String)? {
        guard let catalog = cachedLeanModelCatalog(codexHome: codexHome),
            let dir = try? SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-codex")
        else { return nil }
        guard let fileURL = try? SubprocessLifecycle.writePrivateFile(catalog, named: "model-catalog.json", in: dir)
        else {
            SubprocessLifecycle.removePrivateTempDir(dir)
            return nil
        }
        return (dir, fileURL.path)
    }

    static func writeLeanProfile(
        instructions: String,
        codexHome: URL = codexHomeURL()
    ) throws -> (URL, CodexLeanProfile) {
        let dir = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-codex")
        let instructionsURL = try SubprocessLifecycle.writePrivateFile(
            Data(instructions.utf8), named: "instructions.md", in: dir)
        var catalogPath: String?
        if let catalog = cachedLeanModelCatalog(codexHome: codexHome) {
            catalogPath = try? SubprocessLifecycle.writePrivateFile(catalog, named: "model-catalog.json", in: dir).path
        }
        return (dir, CodexLeanProfile(instructionsPath: instructionsURL.path, modelCatalogPath: catalogPath))
    }

    /// The models Codex offers this account, from the catalog it keeps in its own folder.
    static func listedModels(codexHome: URL = codexHomeURL()) -> [HarnessListedModel] {
        struct Catalog: Decodable {
            struct Model: Decodable {
                enum CodingKeys: String, CodingKey {
                    case slug, description, visibility
                    case displayName = "display_name"
                    case inputs = "input_modalities"
                    case efforts = "supported_reasoning_levels"
                    case defaultEffort = "default_reasoning_level"
                    case speeds = "additional_speed_tiers"
                }
                struct Effort: Decodable { let effort: String }

                let slug: String
                let displayName: String?
                let description: String?
                let visibility: String?
                let inputs: [String]?
                let efforts: [Effort]?
                let defaultEffort: String?
                let speeds: [String]?
            }
            let models: [Model]
        }
        guard let data = try? Data(contentsOf: codexHome.appendingPathComponent("models_cache.json")),
            let catalog = try? JSONDecoder().decode(Catalog.self, from: data)
        else { return [] }
        return catalog.models
            .filter { $0.visibility ?? "list" == "list" && $0.inputs?.contains("text") != false }
            .map { model in
                // Codex writes "GPT-6.1-Sol" beside "GPT-6.1 Terra".
                let name = (model.displayName ?? model.slug).replacing(/(\d)-([A-Z])/) {
                    "\($0.output.1) \($0.output.2)"
                }
                return HarnessListedModel(
                    id: model.slug, name: name, summary: model.description ?? "",
                    efforts: model.efforts?.map(\.effort) ?? [], defaultEffort: model.defaultEffort,
                    supportsFast: model.speeds?.contains("fast"))
            }
    }

    static func leanModelCatalog(fromCache data: Data) -> Data? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let models = root["models"] as? [[String: Any]], !models.isEmpty
        else { return nil }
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
        if let home = HarnessDiscovery.expandTildePath(extraEnvironment["CODEX_HOME"]) {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        if let home = HarnessDiscovery.expandTildePath(ProcessInfo.processInfo.environment["CODEX_HOME"]) {
            return URL(fileURLWithPath: home, isDirectory: true)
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
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            return nil
        }
        return (binary.path, packageRoot.path)
    }

    public static func configuredExternalMCPServerNames(configURL: URL? = nil) -> [String] {
        let resolvedURL = configURL ?? codexHomeURL().appendingPathComponent("config.toml")
        guard let raw = try? String(contentsOf: resolvedURL, encoding: .utf8) else { return [] }
        var seen: Set<String> = []
        var names: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[mcp_servers."), trimmed.hasSuffix("]") else { continue }
            let inner = String(trimmed.dropFirst("[mcp_servers.".count).dropLast())
            let serverName =
                inner.split(separator: ".").first.map(String.init)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) ?? ""
            guard !serverName.isEmpty, serverName != "ohm",
                serverName.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
                seen.insert(serverName).inserted
            else { continue }
            names.append(serverName)
        }
        return names
    }

    private static func tomlQuotedString(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func jsonStringArray(_ values: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.withoutEscapingSlashes]),
            let json = String(data: data, encoding: .utf8)
        else { return "[]" }
        return json
    }

    // MARK: - Actions - Stream Parsing

    static func threadID(from obj: [String: Any]) -> String? {
        guard (obj["type"] as? String) == "thread.started", let id = obj["thread_id"] as? String, !id.isEmpty else {
            return nil
        }
        return id
    }

    static func events(from obj: [String: Any], finalText: inout String) -> [HarnessEvent] {
        let type = (obj["type"] as? String) ?? (obj["method"] as? String) ?? ""

        if type == "thread.started" || type == "session.configured",
            let model = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty
        {
            return [.modelResolved(model)]
        }

        if type == "item.started" || type == "item.updated" || type == "item.completed",
            let item = obj["item"] as? [String: Any]
        {
            let itemType = (item["type"] as? String) ?? ""
            if type == "item.completed" || type == "item.updated",
                itemType == "agent_message" || itemType == "message"
            {
                if let text = item["text"] as? String, !text.isEmpty {
                    if (item["phase"] as? String) == "commentary" {
                        return [.reasoningDelta(text)]
                    }
                    let delta = finalText.isEmpty ? text : "\n\n\(text)"
                    finalText.append(delta)
                    return [.textDelta(delta)]
                }
            } else if type == "item.completed" && itemType == "reasoning" {
                if let text = reasoningText(from: item) { return [.reasoningDelta(text)] }
            } else if let detail = codexToolDetail(itemType: itemType, item: item) {
                let id = (item["id"] as? String) ?? UUID().uuidString
                let status = ((item["status"] as? String) ?? "").lowercased()
                let exitCode = (item["exitCode"] as? Int) ?? (item["exit_code"] as? Int) ?? 0
                let isFailed = status == "failed" || exitCode != 0 || codexItemHasError(item)
                if type == "item.started" {
                    finalText = ""
                    return [
                        .toolCallStarted(name: detail.name, callID: id),
                        .toolCallDetail(
                            callID: id, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: item)),
                    ]
                }
                if type == "item.completed" || (type == "item.updated" && (status == "completed" || isFailed)) {
                    return [
                        .toolCallFinished(
                            name: detail.name, callID: id, isError: isFailed,
                            failure: isFailed ? HarnessEvent.failureText(item["error"] ?? item["result"]) : nil),
                        .toolCallDetail(
                            callID: id, kind: detail.kind, target: detail.target, count: detail.count,
                            intent: HarnessToolKind.intent(in: item)),
                    ]
                }
                return []
            }
        }

        if type == "item/reasoning/summaryTextDelta" || type == "item/reasoning/textDelta",
            let delta = (obj["params"] as? [String: Any])?["delta"] as? String, !delta.isEmpty
        {
            return [.reasoningDelta(delta)]
        }
        if type == "item/agentMessage/delta",
            let delta = (obj["params"] as? [String: Any])?["delta"] as? String, !delta.isEmpty
        {
            finalText.append(delta)
            return [.textDelta(delta)]
        }
        if type == "turn.completed", let usage = obj["usage"] as? [String: Any] {
            return [
                .usage(
                    inputTokens: (usage["input_tokens"] as? Int) ?? 0,
                    outputTokens: (usage["output_tokens"] as? Int) ?? 0, costMicros: 0)
            ]
        }
        if type == "error" || type == "turn.failed",
            let msg = (obj["message"] as? String) ?? ((obj["error"] as? [String: Any])?["message"] as? String)
        {
            return [.failed(message: msg)]
        }
        return []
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
        if let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text
        }
        if let summary = item["summary"] as? [String] {
            let joined = summary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .joined(separator: "\n")
            if !joined.isEmpty { return joined }
        }
        if let summaryObjs = item["summary"] as? [[String: Any]] {
            let joined = summaryObjs.compactMap {
                ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }.joined(separator: "\n")
            if !joined.isEmpty { return joined }
        }
        return nil
    }

    static func codexItemHasError(_ item: [String: Any]) -> Bool {
        (item["error"] as? [String: Any]) != nil || (item["error"] as? String)?.isEmpty == false
    }

    static func codexToolDetail(
        itemType: String,
        item: [String: Any]
    ) -> (name: String, kind: HarnessToolKind, target: String?, count: Int?)? {
        switch itemType {
        case "command_execution", "commandExecution":
            let cmd = ((item["command"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = !cmd.isEmpty ? cmd : ((item["name"] as? String) ?? itemType)
            if let action = (item["commandActions"] as? [[String: Any]])?.first {
                let actionType = (action["type"] as? String) ?? ""
                switch actionType {
                case "read":
                    return (name, .read, HarnessToolKind.extractTarget(from: action, keys: ["path"]).target, nil)
                case "search":
                    return (
                        name, .codeSearch,
                        HarnessToolKind.extractTarget(from: action, keys: ["query", "pattern", "path"]).target, nil
                    )
                case "listFiles":
                    return (
                        "Listed files", .read, HarnessToolKind.extractTarget(from: action, keys: ["path"]).target, nil
                    )
                default:
                    let actionCmd = HarnessToolKind.extractTarget(from: action, keys: ["command"]).target ?? cmd
                    return (
                        name, .command, actionCmd.isEmpty ? nil : HarnessToolKind.firstProgramToken(from: actionCmd),
                        nil
                    )
                }
            }
            return (name, .command, cmd.isEmpty ? nil : HarnessToolKind.firstProgramToken(from: cmd), nil)

        case "file_change", "fileChange":
            let changes = item["changes"] as? [[String: Any]]
            let firstPath =
                changes?.compactMap { ($0["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
                ?? HarnessToolKind.extractTarget(from: item, keys: ["path", "file_path"]).target
            return (firstPath ?? "file_change", .edit, firstPath, (changes?.count ?? 0) > 1 ? changes?.count : nil)

        case "web_search", "webSearch":
            let query =
                HarnessToolKind.extractTarget(from: item, keys: ["query"]).target
                ?? HarnessToolKind.extractTarget(from: item["action"] as? [String: Any], keys: ["query"]).target
            return (query ?? "web_search", .webSearch, query, nil)

        case "mcp_tool_call", "mcpToolCall":
            let rawTool = (item["tool"] as? String) ?? (item["name"] as? String) ?? itemType
            let server = (item["server"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let isOhm = HarnessToolKind.isOhmToolName(rawTool, server: server)
            let tool =
                isOhm
                ? HarnessToolKind.canonicalOhmToolName(rawTool)
                : rawTool.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = HarnessToolKind.ohmToolKind(for: rawTool, server: server) ?? .mcp
            let arguments: [String: Any]? =
                if let dict = item["arguments"] as? [String: Any] {
                    dict
                } else {
                    (item["arguments"] as? String).flatMap(OhmJSON.parseObject)
                }
            let extracted = HarnessToolKind.extractTarget(
                from: arguments,
                keys: ["url", "urls", "query", "file_path", "path", "pattern", "command", "cmd", "selector"]
            )
            let target: String? =
                if let extractedTarget = extracted.target {
                    extractedTarget
                } else if let server, !server.isEmpty, server.lowercased() != "ohm" {
                    "\(server)/\(tool)"
                } else {
                    nil
                }
            return (tool, kind, target.map(HarnessToolKind.scrubURLTarget), extracted.count)

        case "collabAgentToolCall":
            let prompt = (item["prompt"] as? String)?.split(whereSeparator: \.isNewline).first.map(String.init)
            switch item["tool"] as? String {
            case "spawnAgent", "sendInput", "sendMessage", "followupTask": return ("agent", .agent, prompt, nil)
            case "wait": return ("agent_wait", .agent, nil, nil)
            default: return nil
            }

        case "contextCompaction": return ("compact", .other, nil, nil)
        case "imageView": return ("read", .read, item["path"] as? String, nil)
        case "imageGeneration": return ("image_generation", .other, nil, nil)

        default:
            return nil
        }
    }
}
