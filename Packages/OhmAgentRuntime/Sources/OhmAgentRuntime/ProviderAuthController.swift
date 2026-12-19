import Darwin
import Foundation
import Observation
import OhmCore
import Synchronization

#if os(macOS)
    import AppKit
#endif

/// Drives interactive local sign-in, cancellation, code/API-key submission, and sign-out
/// for Antigravity, Codex, and Claude directly from Settings without opening Terminal.
@MainActor
@Observable
public final class ProviderAuthController {
    // MARK: - Types

    public enum Phase: String, Sendable, Equatable {
        case idle, starting, waiting, verifying, succeeded, failed, cancelled
    }

    public enum CodeInputKind: Sendable, Equatable {
        case code, apiKey
    }

    public struct SignInRequest: Sendable {
        public let providerID: String
        public let baseKindID: String
        public let executablePath: String
        public let method: String
        public let homePath: String?
        public let gcpProject: String?
        public let gcpLocation: String?
        public let apiKey: String?
        public let hasSavedAPIKey: Bool

        public init(
            providerID: String, baseKindID: String, executablePath: String, method: String,
            homePath: String? = nil, gcpProject: String? = nil, gcpLocation: String? = nil,
            apiKey: String? = nil, hasSavedAPIKey: Bool = false
        ) {
            self.providerID = providerID
            self.baseKindID = baseKindID
            self.executablePath = executablePath
            self.method = method
            self.homePath = homePath
            self.gcpProject = gcpProject
            self.gcpLocation = gcpLocation
            self.apiKey = apiKey
            self.hasSavedAPIKey = hasSavedAPIKey
        }
    }

    private struct ProcessState: Sendable {
        var generation: UInt64 = 0
        var pid: pid_t = 0
        var stdinFD: Int32 = -1
    }

    private final class ProcessBox: Sendable {
        private let state = Mutex(ProcessState())

        deinit {
            let old = state.withLock { Self.take(&$0) }
            Self.closeAndTerminate(old)
        }

        func beginGeneration() -> UInt64 {
            let (gen, old) = state.withLock { s -> (UInt64, (pid_t, Int32)) in
                s.generation &+= 1
                return (s.generation, Self.take(&s))
            }
            Self.closeAndTerminate(old)
            return gen
        }

        func isCurrent(_ generation: UInt64) -> Bool { state.withLock { $0.generation == generation } }

        func hasOpenStdin(forGeneration generation: UInt64) -> Bool {
            state.withLock { $0.generation == generation && $0.stdinFD >= 0 }
        }

        func attach(pid: pid_t, stdinFD: Int32, generation: UInt64) -> Bool {
            let (attached, old) = state.withLock { s -> (Bool, (pid_t, Int32)) in
                guard s.generation == generation else { return (false, (0, -1)) }
                let previous = Self.take(&s)
                s.pid = pid
                s.stdinFD = stdinFD
                return (true, previous)
            }
            if attached { Self.closeAndTerminate(old) }
            return attached
        }

        func detachAndTerminate(ifGeneration expected: UInt64? = nil) {
            let old = state.withLock { s -> (pid_t, Int32)? in
                if let expected, s.generation != expected { return nil }
                return Self.take(&s)
            }
            if let old { Self.closeAndTerminate(old) }
        }

        @discardableResult
        func writeLine(_ line: String, expectedGeneration: UInt64) -> Bool {
            guard let data = (line + "\n").data(using: .utf8) else { return false }
            return state.withLock { s in
                guard s.generation == expectedGeneration, s.stdinFD >= 0 else { return false }
                return data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return false }
                    var written = 0
                    while written < raw.count {
                        let n = Darwin.write(s.stdinFD, base.advanced(by: written), raw.count - written)
                        if n <= 0 { return false }
                        written += n
                    }
                    return true
                }
            }
        }

        @discardableResult
        func writeJSONLine(_ object: [String: Any], expectedGeneration: UInt64) -> Bool {
            guard let data = try? JSONSerialization.data(withJSONObject: object),
                let line = String(data: data, encoding: .utf8)
            else { return false }
            return writeLine(line, expectedGeneration: expectedGeneration)
        }

        private static func take(_ s: inout ProcessState) -> (pid_t, Int32) {
            defer {
                s.pid = 0
                s.stdinFD = -1
            }
            return (s.pid, s.stdinFD)
        }

        private static func closeAndTerminate(_ target: (pid: pid_t, fd: Int32)) {
            if target.fd >= 0 { close(target.fd) }
            if target.pid > 0 { SubprocessLifecycle.terminateProcessGroup(pid: target.pid) }
        }
    }

    private struct CodexStreamResult: Sendable {
        var loginID: String?
        var succeeded = false
        var failureMessage: String?
    }

    // MARK: - Static Variables

    public static let credentialsDidChangeNotification = Notification.Name(
        "OhmAgentRuntime.ProviderCredentialsDidChange"
    )

    // MARK: - Variables

    public private(set) var phase: Phase = .idle
    public private(set) var activeProviderID: String?
    public private(set) var authorizationURL: URL?
    public private(set) var acceptsInput: Bool = false
    public private(set) var inputKind: CodeInputKind = .code
    public private(set) var inputPrompt: String?
    public private(set) var statusMessage: String?
    public private(set) var errorMessage: String?
    public private(set) var credentialEpochByProvider: [String: Int] = [:]

    public var isBusy: Bool { phase == .starting || phase == .waiting || phase == .verifying }

    private var flowTask: Task<Void, Never>?
    private let processBox = ProcessBox()
    private var activeCodexLoginID: String?
    private var activeRequest: SignInRequest?
    private var activeCompletion: (@MainActor () async -> Void)?
    private var flowGeneration: UInt64 = 0

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions - Lifecycle

    public func resetIfIdle(for providerID: String?) {
        guard !isBusy, activeProviderID != providerID else { return }
        activeProviderID = providerID
        resetUI(phase: .idle)
    }

    public func startSignIn(_ request: SignInRequest, onComplete: @escaping @MainActor () async -> Void) {
        let generation = teardownAndAdvanceGeneration()
        activeProviderID = request.providerID
        activeRequest = request
        activeCompletion = onComplete
        inputKind = .code
        resetUI(phase: .starting, status: "Starting sign-in…")

        switch request.baseKindID {
        case "antigravity": startAntigravitySignIn(request, generation: generation, onComplete: onComplete)
        case "codex": startCodexSignIn(request, generation: generation, onComplete: onComplete)
        case "claude": startClaudeSignIn(request, generation: generation, onComplete: onComplete)
        default: fail("In-app sign-in is not available for this provider.")
        }
    }

    public func submitInput(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isBusy, let request = activeRequest else { return }

        if request.baseKindID == "codex", inputKind == .apiKey {
            let onComplete = activeCompletion ?? {}
            let generation = flowGeneration
            resetUI(phase: .verifying, status: "Verifying OpenAI API key…")
            flowTask?.cancel()
            processBox.detachAndTerminate(ifGeneration: generation)
            flowTask = Task { [weak self] in
                await self?.runCodexFlow(
                    request: request, apiKey: trimmed, generation: generation, onComplete: onComplete
                )
            }
            return
        }

        let payload: String
        if request.baseKindID == "antigravity" {
            guard let code = Self.extractAntigravityLoginCode(from: trimmed) else {
                errorMessage = "Paste the code from the Antigravity page, or that page's full URL."
                return
            }
            payload = code
        } else {
            guard trimmed.count <= 4096, !trimmed.contains(where: \.isWhitespace) else {
                errorMessage = "Paste the one-time code from the sign-in page."
                return
            }
            payload = trimmed
        }

        guard processBox.hasOpenStdin(forGeneration: flowGeneration) else {
            errorMessage = "Sign-in session is no longer waiting for a code."
            return
        }
        resetUI(phase: .verifying, status: "Completing sign-in…")
        processBox.writeLine(payload, expectedGeneration: flowGeneration)
    }

    public func cancel() {
        guard isBusy else { return }
        if let loginID = activeCodexLoginID {
            processBox.writeJSONLine(
                [
                    "jsonrpc": "2.0", "id": "cancel-\(UUID().uuidString)",
                    "method": "account/login/cancel", "params": ["loginId": loginID],
                ],
                expectedGeneration: flowGeneration
            )
        }
        _ = teardownAndAdvanceGeneration()
        resetUI(phase: .cancelled, status: "Sign-in cancelled.")
    }

    public func openAuthorizationURL() {
        guard let url = authorizationURL else { return }
        #if os(macOS)
            NSWorkspace.shared.open(url)
        #endif
    }

    public func signOut(
        providerID: String, baseKindID: String, executablePath: String?, method: String,
        homePath: String? = nil, onComplete: @escaping @MainActor () async -> Void
    ) {
        let generation = teardownAndAdvanceGeneration()
        activeProviderID = providerID
        resetUI(phase: .verifying, status: "Signing out…")

        flowTask = Task { [weak self] in
            guard let self else { return }
            let errorText = await Task.detached(priority: .userInitiated) {
                Self.performSignOut(
                    providerID: providerID, baseKindID: baseKindID,
                    executablePath: executablePath, method: method, homePath: homePath
                )
            }.value
            guard self.flowGeneration == generation else { return }
            if let errorText {
                self.fail(errorText)
            } else {
                self.resetUI(phase: .idle, status: "Signed out.")
                self.recordCredentialsChanged(for: providerID)
            }
            await onComplete()
        }
    }

    // MARK: - Actions - Provider Flows

    private func startAntigravitySignIn(
        _ request: SignInRequest, generation: UInt64, onComplete: @escaping @MainActor () async -> Void
    ) {
        let method = AntigravityProfileSupport.normalizedAuthMethod(request.method)
        let isGeminiKey = method == AntigravityAuthMethod.geminiAPIKey.rawValue
        let isPlatform = method == AntigravityAuthMethod.agentPlatform.rawValue
        if isGeminiKey || isPlatform {
            let hasKey =
                !(request.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
                || request.hasSavedAPIKey
            let hasGCP =
                !(request.gcpProject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
                && !(request.gcpLocation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
            guard isGeminiKey ? hasKey : (hasKey || hasGCP) else {
                return fail(
                    isGeminiKey
                        ? "Enter a Gemini API key first."
                        : "Enter an API key, or both a GCP project and location."
                )
            }
            _ = AntigravityProfileSupport.prepareProfile(
                instanceID: request.providerID, authMethod: method,
                gcpProject: request.gcpProject, gcpLocation: request.gcpLocation
            )
            return succeed(
                isGeminiKey ? "Connected with Gemini API key." : "Connected to Vertex AI / Agent Platform.",
                providerID: request.providerID, onComplete: onComplete
            )
        }

        let profileDir = AntigravityProfileSupport.prepareProfile(
            instanceID: request.providerID, authMethod: method,
            gcpProject: request.gcpProject, gcpLocation: request.gcpLocation
        )
        var env = Self.baseEnvironment(stripping: AntigravityProfileSupport.strippedEnvironmentKeys)
        env.removeValue(forKey: "DISPLAY")
        env.removeValue(forKey: "WAYLAND_DISPLAY")
        env.merge(AntigravityProfileSupport.environment(profileDir: profileDir, authMethod: method)) { $1 }

        startOAuthFlow(
            executablePath: request.executablePath,
            arguments: ["acp", "--gemini-dir", profileDir.path, "--app-data-dir", "antigravity-acp", "--login"],
            environment: env, label: "Antigravity", linkName: "Google",
            inputPrompt: "Paste code from Antigravity page", successStatus: "Signed in with Google.",
            providerID: request.providerID, generation: generation,
            extractURL: { Self.extractGoogleAuthURL(from: $0) },
            onSuccess: { AntigravityProfileSupport.clearSignedOutMarker(profileDir: profileDir) },
            onComplete: onComplete
        )
    }

    private func startClaudeSignIn(
        _ request: SignInRequest, generation: UInt64, onComplete: @escaping @MainActor () async -> Void
    ) {
        var env = Self.baseEnvironment(stripping: [], homeKey: "CLAUDE_CONFIG_DIR", homePath: request.homePath)
        // Prevent the CLI from opening a second browser tab while Ohm opens and tracks the URL.
        env["BROWSER"] = "true"
        let args =
            ["auth", "login"]
            + (["claudeai", "console", "sso"].contains(request.method) ? ["--\(request.method)"] : [])

        startOAuthFlow(
            executablePath: request.executablePath, arguments: args, environment: env,
            label: "Claude", linkName: "Claude", inputPrompt: "Paste code from claude.ai",
            successStatus: "Signed in to Claude.", providerID: request.providerID, generation: generation,
            extractURL: { Self.extractClaudeAuthURL(from: $0) }, onSuccess: nil, onComplete: onComplete
        )
    }

    private func startOAuthFlow(
        executablePath: String, arguments: [String], environment: [String: String],
        label: String, linkName: String, inputPrompt: String, successStatus: String,
        providerID: String, generation: UInt64,
        extractURL: @escaping @Sendable (String) -> URL?,
        onSuccess: (@Sendable () -> Void)?,
        onComplete: @escaping @MainActor () async -> Void
    ) {
        guard
            let child = Self.spawnAndAttach(
                executablePath: executablePath, arguments: arguments, environment: environment,
                separateStderr: false, box: processBox, generation: generation
            )
        else { return fail("Could not start \(label) sign-in.") }
        statusMessage = "Waiting for \(linkName) sign-in link…"

        let box = processBox
        flowTask = Task { [weak self] in
            let exitStatus = await Self.streamLines(
                from: child.stdout, pid: child.pid, box: box, generation: generation
            ) { line in
                guard let url = extractURL(line) else { return false }
                await MainActor.run {
                    guard let self, self.flowGeneration == generation, self.authorizationURL == nil else { return }
                    self.authorizationURL = url
                    self.acceptsInput = true
                    self.inputKind = .code
                    self.inputPrompt = inputPrompt
                    self.phase = .waiting
                    self.statusMessage = "Open the \(linkName) link and paste the code below."
                    self.openAuthorizationURL()
                }
                return false
            }

            await MainActor.run {
                guard let self, self.flowGeneration == generation else { return }
                self.processBox.detachAndTerminate(ifGeneration: generation)
                if exitStatus == 0 {
                    onSuccess?()
                    self.succeed(successStatus, providerID: providerID, onComplete: onComplete)
                } else {
                    self.fail("\(linkName) sign-in did not complete. Try again.")
                }
            }
        }
    }

    private func startCodexSignIn(
        _ request: SignInRequest, generation: UInt64, onComplete: @escaping @MainActor () async -> Void
    ) {
        if request.method == "apiKey" {
            let key = request.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if key.isEmpty {
                phase = .waiting
                acceptsInput = true
                inputKind = .apiKey
                inputPrompt = "OpenAI API key"
                statusMessage = "Enter an OpenAI API key to connect Codex."
                return
            }
            phase = .verifying
            statusMessage = "Verifying OpenAI API key…"
            flowTask = Task { [weak self] in
                await self?.runCodexFlow(request: request, apiKey: key, generation: generation, onComplete: onComplete)
            }
            return
        }

        statusMessage = "Starting ChatGPT sign-in…"
        flowTask = Task { [weak self] in
            await self?.runCodexFlow(request: request, apiKey: nil, generation: generation, onComplete: onComplete)
        }
    }

    private func runCodexFlow(
        request: SignInRequest, apiKey: String?, generation: UInt64,
        onComplete: @escaping @MainActor () async -> Void
    ) async {
        let env = Self.baseEnvironment(stripping: [], homeKey: "CODEX_HOME", homePath: request.homePath)
        let box = processBox
        guard box.isCurrent(generation), !Task.isCancelled,
            let child = Self.spawnAndAttach(
                executablePath: request.executablePath, arguments: ["app-server"], environment: env,
                separateStderr: true, box: box, generation: generation
            )
        else {
            if flowGeneration == generation { fail("Could not start Codex.") }
            return
        }

        let isAPIKey = apiKey != nil
        box.writeJSONLine(
            [
                "jsonrpc": "2.0", "id": "init-1", "method": "initialize",
                "params": ["clientInfo": ["name": "ohm", "title": "Ohm", "version": "1.0.0"]],
            ],
            expectedGeneration: generation
        )

        let state = Mutex(CodexStreamResult())
        _ = await Self.streamLines(
            from: child.stdout, pid: child.pid, timeoutSeconds: isAPIKey ? 20.0 : nil,
            box: box, generation: generation
        ) { [weak self] line in
            guard box.isCurrent(generation), let data = line.data(using: .utf8),
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { return false }

            let msgID = (obj["id"] as? String) ?? obj["id"].map { "\($0)" }
            if msgID == "init-1" {
                let params: [String: Any] =
                    apiKey.map { ["type": "apiKey", "apiKey": $0] } ?? ["type": "chatgpt"]
                box.writeJSONLine(
                    ["jsonrpc": "2.0", "method": "initialized", "params": [:]], expectedGeneration: generation
                )
                box.writeJSONLine(
                    ["jsonrpc": "2.0", "id": "login-2", "method": "account/login/start", "params": params],
                    expectedGeneration: generation
                )
            } else if msgID == "login-2" {
                if let rawError = obj["error"], !(rawError is NSNull) {
                    let fallback = isAPIKey ? "Codex did not accept the API key." : "Codex sign-in did not complete."
                    let msg = (rawError as? [String: Any])?["message"] as? String
                    state.withLock { $0.failureMessage = isAPIKey ? fallback : (msg ?? fallback) }
                    return true
                }
                if isAPIKey {
                    box.writeJSONLine(
                        [
                            "jsonrpc": "2.0", "id": "read-3", "method": "account/read",
                            "params": ["refreshToken": false],
                        ],
                        expectedGeneration: generation
                    )
                } else if let result = obj["result"] as? [String: Any],
                    let id = result["loginId"] as? String,
                    let urlString = result["authUrl"] as? String,
                    let url = URL(string: urlString)
                {
                    state.withLock { $0.loginID = id }
                    await MainActor.run {
                        guard let self, self.flowGeneration == generation else { return }
                        self.activeCodexLoginID = id
                        self.authorizationURL = url
                        self.phase = .waiting
                        self.statusMessage = "Finish signing in with ChatGPT in your browser."
                        self.openAuthorizationURL()
                    }
                }
            } else if !isAPIKey, obj["method"] as? String == "account/login/completed",
                let params = obj["params"] as? [String: Any]
            {
                let expected = state.withLock { $0.loginID }
                guard expected == nil || params["loginId"] as? String == expected else { return false }
                if params["success"] as? Bool ?? false {
                    await MainActor.run {
                        guard let self, self.flowGeneration == generation else { return }
                        self.activeCodexLoginID = nil
                        self.authorizationURL = nil
                        self.phase = .verifying
                        self.statusMessage = "Confirming Codex account…"
                    }
                    box.writeJSONLine(
                        [
                            "jsonrpc": "2.0", "id": "read-3", "method": "account/read",
                            "params": ["refreshToken": false],
                        ],
                        expectedGeneration: generation
                    )
                } else {
                    let msg = (params["error"] as? String) ?? "ChatGPT sign-in did not complete."
                    state.withLock { $0.failureMessage = msg }
                    return true
                }
            } else if msgID == "read-3" {
                let hasAccount = (obj["result"] as? [String: Any])?["account"].map { !($0 is NSNull) } ?? false
                state.withLock {
                    if hasAccount {
                        $0.succeeded = true
                    } else {
                        $0.failureMessage =
                            isAPIKey
                            ? "Codex did not confirm the API key sign-in."
                            : "Codex did not report a signed-in account."
                    }
                }
                return true
            }
            return false
        }

        guard flowGeneration == generation else { return }
        processBox.detachAndTerminate(ifGeneration: generation)
        activeCodexLoginID = nil
        let final = state.withLock { $0 }
        if final.succeeded {
            succeed(
                isAPIKey ? "Signed in with API key." : "Signed in with ChatGPT.",
                providerID: request.providerID, onComplete: onComplete
            )
        } else {
            let fallback = isAPIKey ? "Codex did not accept the API key." : "Codex sign-in did not complete."
            fail(final.failureMessage ?? fallback)
        }
    }

    // MARK: - Helpers - State & Subprocess Runner

    private func resetUI(phase: Phase, status: String? = nil, error: String? = nil) {
        self.phase = phase
        authorizationURL = nil
        acceptsInput = false
        inputPrompt = nil
        statusMessage = status
        errorMessage = error
    }

    private func succeed(_ message: String, providerID: String, onComplete: @escaping @MainActor () async -> Void) {
        resetUI(phase: .succeeded, status: message)
        recordCredentialsChanged(for: providerID)
        Task { await onComplete() }
    }

    private func fail(_ message: String) { resetUI(phase: .failed, error: message) }

    private func recordCredentialsChanged(for providerID: String) {
        credentialEpochByProvider[providerID, default: 0] += 1
        NotificationCenter.default.post(
            name: Self.credentialsDidChangeNotification, object: nil, userInfo: ["providerID": providerID]
        )
    }

    private func teardownAndAdvanceGeneration() -> UInt64 {
        flowTask?.cancel()
        flowTask = nil
        activeCodexLoginID = nil
        let next = processBox.beginGeneration()
        flowGeneration = next
        return next
    }

    nonisolated private static func spawnAndAttach(
        executablePath: String, arguments: [String], environment: [String: String],
        separateStderr: Bool, box: ProcessBox, generation: UInt64
    ) -> SubprocessLifecycle.SpawnedChild? {
        guard let expanded = HarnessDiscovery.expandTildePath(executablePath),
            FileManager.default.isExecutableFile(atPath: expanded),
            let child = try? SubprocessLifecycle.spawnChild(
                arguments: [expanded] + arguments, environment: environment,
                workingDirectory: nil, pipeStdin: true, separateStderr: separateStderr
            ).get(),
            let stdinFD = child.stdin
        else { return nil }
        if let errFD = child.stderr { close(errFD) }
        SubprocessLifecycle.disableSigpipe(fd: stdinFD)
        guard box.attach(pid: child.pid, stdinFD: stdinFD, generation: generation) else {
            close(stdinFD)
            close(child.stdout)
            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
            return nil
        }
        return child
    }

    nonisolated private static func streamLines(
        from stdoutFD: Int32, pid: pid_t, timeoutSeconds: TimeInterval? = nil,
        box: ProcessBox, generation: UInt64,
        onLine: @escaping @Sendable (String) async -> Bool
    ) async -> Int32 {
        await Task.detached(priority: .userInitiated) {
            defer { close(stdoutFD) }
            var buffer = Data()
            var readBuf = [UInt8](repeating: 0, count: 8192)
            let deadline = timeoutSeconds.map { Date().addingTimeInterval($0) }
            let isCancelled: () -> Bool = { !box.isCurrent(generation) || Task.isCancelled }
            var stoppedEarly = false

            while !isCancelled() {
                if let deadline, Date() >= deadline {
                    stoppedEarly = true
                    break
                }
                var pfd = pollfd(fd: stdoutFD, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, 200)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                if ready < 0 { break }
                let count = readBuf.withUnsafeMutableBytes { Darwin.read(stdoutFD, $0.baseAddress, $0.count) }
                if count == 0 || (count < 0 && errno != EINTR) { break }
                if count < 0 { continue }
                buffer.append(contentsOf: readBuf[..<count])
                while !isCancelled(), let nl = buffer.firstRange(of: Data([0x0A])) {
                    let line = String(decoding: buffer.subdata(in: buffer.startIndex..<nl.lowerBound), as: UTF8.self)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    buffer.removeSubrange(buffer.startIndex...nl.lowerBound)
                    if !line.isEmpty, await onLine(line) {
                        stoppedEarly = true
                        break
                    }
                }
                if stoppedEarly { break }
            }

            if !stoppedEarly, !isCancelled(), !buffer.isEmpty {
                let line = String(decoding: buffer, as: UTF8.self).trimmingCharacters(
                    in: CharacterSet(charactersIn: "\r"))
                if !line.isEmpty { _ = await onLine(line) }
            }
            if stoppedEarly || isCancelled() { box.detachAndTerminate(ifGeneration: generation) }
            var status: Int32 = 0
            var waited: pid_t
            repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
            SubprocessLifecycle.reap(pid: pid)
            return waited == pid && (status & 0x7F) == 0 ? ((status >> 8) & 0xFF) : -1
        }.value
    }

    nonisolated private static func performSignOut(
        providerID: String, baseKindID: String, executablePath: String?, method: String, homePath: String?
    ) -> String? {
        switch baseKindID {
        case "antigravity":
            // Only remove Ohm's profile token and record `.signed-out` so existing `settings.json`
            // (including GCP project/location) is preserved and terminal `agy` stays signed in.
            AntigravityProfileSupport.markSignedOut(
                profileDir: AntigravityProfileSupport.profileDirectory(for: providerID)
            )
            return nil
        case "codex", "claude":
            let isCodex = baseKindID == "codex"
            let name = isCodex ? "Codex" : "Claude"
            let failure = "Could not sign out of \(name)."
            guard let expanded = HarnessDiscovery.expandTildePath(executablePath),
                FileManager.default.isExecutableFile(atPath: expanded),
                let child = try? SubprocessLifecycle.spawnChild(
                    arguments: [expanded] + (isCodex ? ["logout"] : ["auth", "logout"]),
                    environment: baseEnvironment(
                        stripping: [], homeKey: isCodex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR", homePath: homePath
                    ),
                    workingDirectory: nil
                ).get()
            else {
                return HarnessDiscovery.expandTildePath(executablePath).map {
                    FileManager.default.isExecutableFile(atPath: $0) ? failure : "\(name) CLI is not available."
                } ?? "\(name) CLI is not available."
            }
            defer { close(child.stdout) }
            let deadline = Date().addingTimeInterval(10.0)
            var status: Int32 = 0
            var drainBuf = [UInt8](repeating: 0, count: 4096)
            var stdoutOpen = true
            while Date() < deadline {
                if stdoutOpen {
                    var pfd = pollfd(fd: child.stdout, events: Int16(POLLIN), revents: 0)
                    if Darwin.poll(&pfd, 1, 20) > 0 {
                        let n = drainBuf.withUnsafeMutableBytes { Darwin.read(child.stdout, $0.baseAddress, $0.count) }
                        if n == 0 || (n < 0 && errno != EINTR) { stdoutOpen = false }
                    }
                } else {
                    usleep(20_000)
                }
                let waited = waitpid(child.pid, &status, WNOHANG)
                if waited == child.pid {
                    SubprocessLifecycle.reap(pid: child.pid)
                    return (status & 0x7F) == 0 && ((status >> 8) & 0xFF) == 0 ? nil : failure
                }
                if waited < 0 && errno != EINTR { break }
            }
            SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
            return failure
        default:
            return nil
        }
    }

    nonisolated private static func baseEnvironment(
        stripping keys: Set<String>, homeKey: String? = nil, homePath: String? = nil
    ) -> [String: String] {
        let upper = Set(keys.map { $0.uppercased() })
        var env = ProcessInfo.processInfo.environment.filter { !upper.contains($0.key.uppercased()) }
        let pathEntries = HarnessDiscovery.captureLoginPATH()
        if !pathEntries.isEmpty { env["PATH"] = pathEntries.joined(separator: ":") }
        if let homeKey, let expanded = HarnessDiscovery.expandTildePath(homePath) { env[homeKey] = expanded }
        return env
    }

    // MARK: - Helpers - Parsing

    nonisolated private static func stripANSIEscapes(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\u{001B}(?:\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)|\\[[0-9;?]*[ -/]*[@-~])",
            with: "", options: .regularExpression
        )
    }

    nonisolated private static func trimTrailingPunctuation(_ raw: Substring) -> String {
        var candidate = String(raw)
        while let last = candidate.last, ".,;:!?)>]\'\"".contains(last) { candidate.removeLast() }
        return candidate
    }

    nonisolated public static func extractGoogleAuthURL(from line: String) -> URL? {
        let clean = stripANSIEscapes(line)
        guard let range = clean.range(of: #"https://accounts\.google\.com/\S+"#, options: .regularExpression),
            let url = URL(string: trimTrailingPunctuation(clean[range])),
            url.scheme == "https", url.host?.lowercased() == "accounts.google.com"
        else { return nil }
        return url
    }

    nonisolated public static func extractClaudeAuthURL(from line: String) -> URL? {
        let clean = stripANSIEscapes(line)
        var start = clean.startIndex
        while let range = clean.range(of: #"https://\S+"#, options: .regularExpression, range: start..<clean.endIndex) {
            start = range.upperBound
            guard let url = URL(string: trimTrailingPunctuation(clean[range])),
                url.scheme == "https",
                let host = url.host?.lowercased(),
                host == "claude.ai" || host.hasSuffix(".claude.ai")
                    || host == "claude.com" || host.hasSuffix(".claude.com")
                    || host == "anthropic.com" || host.hasSuffix(".anthropic.com")
            else { continue }
            if url.path.lowercased().range(of: #"^/(?:oauth|authorize|login)(?:/|$)"#, options: .regularExpression)
                != nil
            {
                return url
            }
        }
        return nil
    }

    nonisolated public static func extractAntigravityLoginCode(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 16_384 else { return nil }
        if let components = URLComponents(string: trimmed),
            components.scheme == "https" || components.scheme == "http",
            let code = components.queryItems?.first(where: { $0.name == "code" })?.value,
            !code.isEmpty
        {
            return code
        }
        return trimmed.contains(where: \.isWhitespace) ? nil : trimmed
    }
}
