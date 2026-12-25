import Darwin
import Foundation
import OSLog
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
        case idle, starting, waiting, verifying, configured, succeeded, failed, cancelled
    }

    public enum CodeInputKind: Sendable, Equatable {
        case code, apiKey
    }

    public enum ProviderKind: String, Sendable, Equatable {
        case antigravity, codex, claude
    }

    public enum CodexAuthMethod: String, CaseIterable, Sendable, Equatable {
        case chatgpt, apiKey

        public var title: String { self == .chatgpt ? "ChatGPT" : "API key" }
        public var symbolName: String { self == .chatgpt ? "person.crop.circle" : "key" }
    }

    public enum ClaudeAuthMethod: String, CaseIterable, Sendable, Equatable {
        case claudeai, console, sso

        public var title: String { info.title }
        public var symbolName: String { info.symbol }

        private var info: (title: String, symbol: String) {
            switch self {
            case .claudeai: ("Claude.ai", "person.crop.circle")
            case .console: ("Console", "key")
            case .sso: ("SSO", "building.2")
            }
        }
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

        public var providerKind: ProviderKind? { ProviderKind(rawValue: baseKindID) }
        public var codexAuthMethod: CodexAuthMethod { CodexAuthMethod(rawValue: method) ?? .chatgpt }
        public var claudeAuthMethod: ClaudeAuthMethod? { ClaudeAuthMethod(rawValue: method) }

        public init(
            providerID: String, baseKindID: String, executablePath: String, method: String,
            homePath: String? = nil, gcpProject: String? = nil, gcpLocation: String? = nil,
            apiKey: String? = nil, hasSavedAPIKey: Bool = false
        ) {
            (self.providerID, self.baseKindID, self.executablePath, self.method) = (
                providerID, baseKindID, executablePath, method
            )
            (self.homePath, self.gcpProject, self.gcpLocation) = (homePath, gcpProject, gcpLocation)
            (self.apiKey, self.hasSavedAPIKey) = (apiKey, hasSavedAPIKey)
        }
    }

    struct ProcessHandle: Sendable {
        let pid: pid_t
        let stdinFD: Int32
        var hasWork: Bool { pid > 0 || stdinFD >= 0 }
    }

    private struct ProcessState: Sendable {
        var generation: UInt64 = 0
        var pid: pid_t = 0
        var stdinFD: Int32 = -1
    }

    final class ProcessBox: Sendable {
        private let state = Mutex(ProcessState())

        deinit {
            Self.closeAndTerminate(state.withLock { Self.take(&$0) })
        }

        func beginGeneration() -> (generation: UInt64, previous: ProcessHandle) {
            state.withLock { s in
                s.generation &+= 1
                return (s.generation, Self.take(&s))
            }
        }

        func isCurrent(_ generation: UInt64) -> Bool { state.withLock { $0.generation == generation } }

        func hasOpenStdin(forGeneration generation: UInt64) -> Bool {
            state.withLock { $0.generation == generation && $0.stdinFD >= 0 }
        }

        func attach(pid: pid_t, stdinFD: Int32, generation: UInt64) -> Bool {
            let (attached, old) = state.withLock { s -> (Bool, ProcessHandle) in
                guard s.generation == generation else { return (false, ProcessHandle(pid: 0, stdinFD: -1)) }
                let previous = Self.take(&s)
                s.pid = pid
                s.stdinFD = stdinFD
                return (true, previous)
            }
            if attached { Self.terminateAsync(old) }
            return attached
        }

        func detach(ifGeneration expected: UInt64? = nil) -> ProcessHandle? {
            state.withLock { s in
                if let expected, s.generation != expected { return nil }
                let handle = Self.take(&s)
                return handle.hasWork ? handle : nil
            }
        }

        func detachAndTerminateAsync(ifGeneration expected: UInt64? = nil) {
            if let old = detach(ifGeneration: expected) { Self.terminateAsync(old) }
        }

        @discardableResult
        func writeLine(_ line: String, expectedGeneration: UInt64, timeoutSeconds: TimeInterval = 2.0) -> Bool {
            guard let data = (line + "\n").data(using: .utf8) else { return false }
            return writeData(data, expectedGeneration: expectedGeneration, timeoutSeconds: timeoutSeconds)
        }

        @discardableResult
        func writeJSONRPC(
            id: String? = nil, method: String, params: [String: Any] = [:],
            expectedGeneration: UInt64, timeoutSeconds: TimeInterval = 2.0
        ) -> Bool {
            guard let data = Self.jsonRPCData(id: id, method: method, params: params) else { return false }
            return writeData(data, expectedGeneration: expectedGeneration, timeoutSeconds: timeoutSeconds)
        }

        private func writeData(_ data: Data, expectedGeneration: UInt64, timeoutSeconds: TimeInterval) -> Bool {
            let dupFD = state.withLock { s -> Int32 in
                guard s.generation == expectedGeneration, s.stdinFD >= 0 else { return -1 }
                return dup(s.stdinFD)
            }
            guard dupFD >= 0 else { return false }
            defer { close(dupFD) }
            return Self.writeNonBlocking(
                fd: dupFD, data: data, timeoutSeconds: timeoutSeconds,
                shouldContinue: { self.isCurrent(expectedGeneration) })
        }

        fileprivate static func jsonRPCData(id: String? = nil, method: String, params: [String: Any] = [:]) -> Data? {
            var payload: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
            if let id { payload["id"] = id }
            return SubprocessLifecycle.jsonLine(payload)
        }

        @discardableResult
        fileprivate static func writeNonBlocking(
            fd: Int32, data: Data, timeoutSeconds: TimeInterval = 2.0, shouldContinue: () -> Bool = { true }
        ) -> Bool {
            guard fd >= 0 else { return false }
            var cloexec: Int32
            repeat { cloexec = fcntl(fd, F_SETFD, FD_CLOEXEC) } while cloexec == -1 && errno == EINTR
            guard cloexec != -1 else { return false }
            SubprocessLifecycle.disableSigpipe(fd: fd)
            guard SubprocessLifecycle.setNonBlocking(fd: fd) else { return false }

            let deadline = SubprocessLifecycle.deadline(after: timeoutSeconds)
            return data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                var written = 0
                while written < raw.count {
                    if !shouldContinue() || ContinuousClock.now >= deadline { return false }
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n > 0 {
                        written += n
                        continue
                    }
                    if n == 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK) { return false }
                    if errno == EINTR { continue }
                    let pollMs = SubprocessLifecycle.remainingMilliseconds(until: deadline, cap: 50)
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let ready = Darwin.poll(&pfd, 1, pollMs)
                    if (ready < 0 && errno != EINTR)
                        || (ready > 0 && (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0)
                    {
                        return false
                    }
                }
                return true
            }
        }

        private static func take(_ s: inout ProcessState) -> ProcessHandle {
            defer {
                s.pid = 0
                s.stdinFD = -1
            }
            return ProcessHandle(pid: s.pid, stdinFD: s.stdinFD)
        }

        fileprivate static func terminateAsync(_ target: ProcessHandle) {
            guard target.hasWork else { return }
            Task.detached(priority: .utility) { Self.closeAndTerminate(target) }
        }

        fileprivate static func closeAndTerminate(_ target: ProcessHandle) {
            if target.stdinFD >= 0 { close(target.stdinFD) }
            if target.pid > 0 { SubprocessLifecycle.terminateProcessGroup(pid: target.pid) }
        }
    }

    private struct CodexStreamResult: Sendable {
        var loginID: String?
        var awaitingCompletion = false
        var succeeded = false
        var failureMessage: String?
    }

    // MARK: - Static Variables

    nonisolated private static let logger = Logger(subsystem: "app.ohm.browser", category: "ProviderAuth")
    nonisolated public static let credentialsDidChangeNotification = Notification.Name(
        "OhmAgentRuntime.ProviderCredentialsDidChange"
    )
    nonisolated private static let sharedCredentialEpochs = Mutex<[String: Int]>([:])

    // MARK: - Static Helpers

    nonisolated public static func credentialEpoch(for providerID: String) -> Int {
        sharedCredentialEpochs.withLock { $0[providerID, default: 0] }
    }

    @discardableResult
    nonisolated public static func recordCredentialChange(for providerID: String) -> Int {
        let nextEpoch = sharedCredentialEpochs.withLock { epochs in
            let next = epochs[providerID, default: 0] + 1
            epochs[providerID] = next
            return next
        }
        NotificationCenter.default.post(
            name: credentialsDidChangeNotification, object: nil,
            userInfo: ["providerID": providerID, "epoch": nextEpoch])
        return nextEpoch
    }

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
    private var pendingSignOutTask: Task<Void, Never>?
    private var isSigningOut = false
    private var pendingMutationToken: UInt64 = 0
    private let processBox = ProcessBox()
    private var activeCodexLoginID: String?
    private var activeRequest: SignInRequest?
    private var activeCompletion: (@MainActor () async -> Void)?
    private var flowGeneration: UInt64 = 0
    private var didOpenAuthorizationURL = false

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions - Lifecycle

    public func resetIfIdle(for providerID: String?) {
        guard !isBusy, !isSigningOut, activeProviderID != providerID else { return }
        activeProviderID = providerID
        resetUI(phase: .idle)
    }

    public func startSignIn(_ request: SignInRequest, onComplete: @escaping @MainActor () async -> Void) {
        runAfterSignOut(providerID: request.providerID, phase: .starting, status: "Waiting for sign-out to finish…") {
            self.beginSignIn(request, onComplete: onComplete)
        }
    }

    private func beginSignIn(_ request: SignInRequest, onComplete: @escaping @MainActor () async -> Void) {
        let generation = teardownAndAdvanceGeneration()
        activeProviderID = request.providerID
        activeRequest = request
        activeCompletion = onComplete
        inputKind = .code
        resetUI(phase: .starting, status: "Starting sign-in…")

        switch request.providerKind {
        case .antigravity: startAntigravitySignIn(request, generation: generation, onComplete: onComplete)
        case .codex: startCodexSignIn(request, generation: generation, onComplete: onComplete)
        case .claude: startClaudeSignIn(request, generation: generation, onComplete: onComplete)
        case nil: fail("In-app sign-in is not available for this provider.")
        }
    }

    public func submitInput(_ raw: String) {
        guard acceptsInput else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isBusy, !isSigningOut, let request = activeRequest else { return }

        if request.providerKind == .codex, inputKind == .apiKey {
            let onComplete = activeCompletion ?? {}
            let generation = flowGeneration
            resetUI(phase: .verifying, status: "Verifying OpenAI API key…")
            flowTask?.cancel()
            processBox.detachAndTerminateAsync(ifGeneration: generation)
            flowTask = Task { [weak self] in
                await self?.runCodexFlow(
                    request: request, apiKey: trimmed, generation: generation, onComplete: onComplete)
            }
            return
        }

        let payload: String
        if request.providerKind == .antigravity {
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
        let box = processBox
        let generation = flowGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            guard !box.writeLine(payload, expectedGeneration: generation) else { return }
            await MainActor.run {
                guard let self, self.flowGeneration == generation else { return }
                box.detachAndTerminateAsync(ifGeneration: generation)
                self.fail("Sign-in session stopped responding.")
            }
        }
    }

    public func cancel() {
        // A committed sign-out is non-cancellable so UI state never diverges from disk/process state.
        guard isBusy, !isSigningOut else { return }
        let loginID = activeCodexLoginID
        pendingMutationToken &+= 1
        let (nextGeneration, detached) = beginCancelGeneration()
        flowGeneration = nextGeneration
        resetUI(phase: .cancelled, status: "Sign-in cancelled.")

        guard detached.hasWork else { return }
        Task.detached(priority: .utility) {
            if let loginID, detached.stdinFD >= 0,
                let data = ProcessBox.jsonRPCData(
                    id: "cancel-\(UUID().uuidString)", method: "account/login/cancel", params: ["loginId": loginID])
            {
                ProcessBox.writeNonBlocking(fd: detached.stdinFD, data: data, timeoutSeconds: 0.5)
            }
            ProcessBox.closeAndTerminate(detached)
        }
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
        runAfterSignOut(providerID: providerID, phase: .verifying, status: "Signing out…") {
            self.beginSignOut(
                providerID: providerID, baseKindID: baseKindID, executablePath: executablePath,
                method: method, homePath: homePath, onComplete: onComplete)
        }
    }

    private func beginSignOut(
        providerID: String, baseKindID: String, executablePath: String?, method: String,
        homePath: String? = nil, onComplete: @escaping @MainActor () async -> Void
    ) {
        let generation = teardownAndAdvanceGeneration()
        activeProviderID = providerID
        isSigningOut = true
        resetUI(phase: .verifying, status: "Signing out…")

        let task = Task<Void, Never> { [weak self] in
            let errorText = await Task.detached(priority: .userInitiated) {
                Self.performSignOut(
                    providerID: providerID, baseKindID: baseKindID,
                    executablePath: executablePath, method: method, homePath: homePath)
            }.value
            guard let self else { return }
            self.isSigningOut = false
            self.pendingSignOutTask = nil
            if let errorText {
                if self.flowGeneration == generation { self.fail(errorText) }
            } else {
                if self.flowGeneration == generation { self.resetUI(phase: .idle, status: "Signed out.") }
                self.recordCredentialsChanged(for: providerID)
            }
            await onComplete()
        }
        flowTask = task
        pendingSignOutTask = task
    }

    // MARK: - Actions - Provider Flows

    private func startAntigravitySignIn(
        _ request: SignInRequest, generation: UInt64, onComplete: @escaping @MainActor () async -> Void
    ) {
        let method = AntigravityProfileSupport.normalizedAuthMethod(request.method)
        let isGeminiKey = method == AntigravityAuthMethod.geminiAPIKey.rawValue
        let isPlatform = method == AntigravityAuthMethod.agentPlatform.rawValue
        if isGeminiKey || isPlatform {
            let hasKey = Self.isNonBlank(request.apiKey) || request.hasSavedAPIKey
            let hasGCP = Self.isNonBlank(request.gcpProject) && Self.isNonBlank(request.gcpLocation)
            guard isGeminiKey ? hasKey : (hasKey || hasGCP) else {
                return fail(
                    isGeminiKey
                        ? "Enter a Gemini API key first." : "Enter an API key, or both a GCP project and location.")
            }
            flowTask = Task { [weak self] in
                await Task.detached(priority: .userInitiated) {
                    _ = AntigravityProfileSupport.prepareProfile(
                        instanceID: request.providerID, authMethod: method,
                        gcpProject: request.gcpProject, gcpLocation: request.gcpLocation)
                }.value
                guard let self, self.flowGeneration == generation else { return }
                self.finish(
                    .configured,
                    isGeminiKey
                        ? "Gemini API key saved (not verified)."
                        : "Vertex AI / Agent Platform configured (not verified).",
                    providerID: request.providerID, onComplete: onComplete)
            }
            return
        }

        startOAuthFlow(
            executablePath: request.executablePath, label: "Antigravity", linkName: "Google",
            inputPrompt: "Paste code from Antigravity page", successStatus: "Signed in with Google.",
            providerID: request.providerID, generation: generation,
            extractURL: { Self.extractGoogleAuthURL(from: $0) }, onComplete: onComplete,
            prepare: {
                let profileDir = AntigravityProfileSupport.prepareProfile(
                    instanceID: request.providerID, authMethod: method,
                    gcpProject: request.gcpProject, gcpLocation: request.gcpLocation)
                var env = Self.baseEnvironment(stripping: AntigravityProfileSupport.strippedEnvironmentKeys)
                env.removeValue(forKey: "DISPLAY")
                env.removeValue(forKey: "WAYLAND_DISPLAY")
                env.merge(AntigravityProfileSupport.environment(profileDir: profileDir, authMethod: method)) { $1 }
                return (
                    ["acp", "--gemini-dir", profileDir.path, "--app-data-dir", "antigravity-acp", "--login"], env,
                    {
                        do {
                            try AntigravityProfileSupport.clearSignedOutMarkerOrThrow(profileDir: profileDir)
                        } catch {
                            Self.logger.error(
                                "Failed to clear Antigravity signed-out marker for \(request.providerID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                            )
                            throw error
                        }
                    }
                )
            })
    }

    private func startClaudeSignIn(
        _ request: SignInRequest, generation: UInt64, onComplete: @escaping @MainActor () async -> Void
    ) {
        let authMethod = request.claudeAuthMethod
        let homePath = request.homePath
        startOAuthFlow(
            executablePath: request.executablePath, label: "Claude", linkName: "Claude",
            inputPrompt: "Paste code from claude.ai", successStatus: "Signed in to Claude.",
            providerID: request.providerID, generation: generation,
            extractURL: { Self.extractClaudeAuthURL(from: $0) }, onComplete: onComplete,
            prepare: {
                var env = Self.baseEnvironment(stripping: [], homeKey: "CLAUDE_CONFIG_DIR", homePath: homePath)
                // Prevent the CLI from opening a second browser tab while Ohm opens and tracks the URL.
                env["BROWSER"] = "true"
                return (["auth", "login"] + (authMethod.map { ["--\($0.rawValue)"] } ?? []), env, nil)
            })
    }

    private func startOAuthFlow(
        executablePath: String, label: String, linkName: String, inputPrompt: String, successStatus: String,
        providerID: String, generation: UInt64, extractURL: @escaping @Sendable (String) -> URL?,
        onComplete: @escaping @MainActor () async -> Void,
        prepare: @escaping @Sendable () -> ([String], [String: String], (@Sendable () throws -> Void)?)
    ) {
        let box = processBox
        statusMessage = "Starting \(label) sign-in…"
        flowTask = Task { [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) {
                let (arguments, environment, onSuccess) = prepare()
                let child = Self.spawnAndAttach(
                    executablePath: executablePath, arguments: arguments, environment: environment,
                    separateStderr: false, box: box, generation: generation)
                return (child, onSuccess)
            }.value
            let (child, onSuccess) = prepared
            guard let self, self.flowGeneration == generation, !Task.isCancelled else {
                if let child { close(child.stdout) }
                box.detachAndTerminateAsync(ifGeneration: generation)
                return
            }
            guard let child else { return self.fail("Could not start \(label) sign-in.") }
            self.statusMessage = "Waiting for \(linkName) sign-in link…"

            let exitStatus = await Self.streamLines(
                from: child.stdout, pid: child.pid, box: box, generation: generation
            ) { [weak self] line in
                guard let url = extractURL(line) else { return false }
                await MainActor.run {
                    guard let self, self.recordAuthorizationURL(url, generation: generation) else { return }
                    self.acceptsInput = true
                    self.inputKind = .code
                    self.inputPrompt = inputPrompt
                    self.statusMessage = "Open the \(linkName) link and paste the code below."
                    self.openAuthorizationURL()
                }
                return false
            }

            await MainActor.run {
                guard self.flowGeneration == generation else { return }
                self.processBox.detachAndTerminateAsync(ifGeneration: generation)
                guard exitStatus == 0 else { return self.fail("\(linkName) sign-in did not complete. Try again.") }
                do {
                    try onSuccess?()
                    self.finish(.succeeded, successStatus, providerID: providerID, onComplete: onComplete)
                } catch {
                    self.fail("Signed in, but could not update \(label) sign-in state. Try again.")
                }
            }
        }
    }

    private func startCodexSignIn(
        _ request: SignInRequest, generation: UInt64, onComplete: @escaping @MainActor () async -> Void
    ) {
        let apiKey: String?
        if request.codexAuthMethod == .apiKey {
            let trimmed = request.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else {
                phase = .waiting
                acceptsInput = true
                inputKind = .apiKey
                inputPrompt = "OpenAI API key"
                statusMessage = "Enter an OpenAI API key to connect Codex."
                return
            }
            apiKey = trimmed
            phase = .verifying
            statusMessage = "Verifying OpenAI API key…"
        } else {
            apiKey = nil
            statusMessage = "Starting ChatGPT sign-in…"
        }
        flowTask = Task { [weak self] in
            await self?.runCodexFlow(request: request, apiKey: apiKey, generation: generation, onComplete: onComplete)
        }
    }

    private func runCodexFlow(
        request: SignInRequest, apiKey: String?, generation: UInt64,
        onComplete: @escaping @MainActor () async -> Void
    ) async {
        let box = processBox
        let homePath = request.homePath
        let executablePath = request.executablePath
        let isAPIKey = apiKey != nil
        let fallback = isAPIKey ? "Codex did not accept the API key." : "Codex sign-in did not complete."
        let child = await Task.detached(priority: .userInitiated) { () -> SubprocessLifecycle.SpawnedChild? in
            guard box.isCurrent(generation), !Task.isCancelled else { return nil }
            let env = Self.baseEnvironment(stripping: [], homeKey: "CODEX_HOME", homePath: homePath)
            return Self.spawnAndAttach(
                executablePath: executablePath, arguments: ["app-server"], environment: env,
                separateStderr: true, box: box, generation: generation)
        }.value
        guard let child else {
            if flowGeneration == generation { fail("Could not start Codex.") }
            return
        }
        func cleanupChild() {
            close(child.stdout)
            box.detachAndTerminateAsync(ifGeneration: generation)
        }
        guard flowGeneration == generation, !Task.isCancelled else { return cleanupChild() }

        let initWrote = await Task.detached(priority: .userInitiated) {
            box.writeJSONRPC(
                id: "init-1", method: "initialize",
                params: ["clientInfo": ["name": "ohm", "title": "Ohm", "version": "1.0.0"]],
                expectedGeneration: generation)
        }.value
        guard initWrote else {
            cleanupChild()
            if flowGeneration == generation { fail("Could not communicate with Codex.") }
            return
        }

        let state = Mutex(CodexStreamResult())
        _ = await Self.streamLines(
            from: child.stdout, pid: child.pid, timeoutSeconds: isAPIKey ? 20.0 : nil,
            box: box, generation: generation
        ) { [weak self] line in
            func failStream(_ message: String) -> Bool {
                state.withLock { $0.failureMessage = message }
                return true
            }
            func failWrite() -> Bool { failStream("Codex sign-in process stopped accepting input.") }
            func requestAccountRead() -> Bool {
                box.writeJSONRPC(
                    id: "read-3", method: "account/read", params: ["refreshToken": false],
                    expectedGeneration: generation)
            }
            guard box.isCurrent(generation), let envelope = OhmJSON.parseObject(line) else { return false }
            let idString = (envelope["id"] as? String) ?? (envelope["id"] as? Int).map(String.init)
            let method = envelope["method"] as? String
            let result = envelope["result"] as? [String: Any]

            switch (idString, method) {
            case ("init-1", _):
                var loginParams: [String: Any] = ["type": isAPIKey ? "apiKey" : "chatgpt"]
                if let apiKey { loginParams["apiKey"] = apiKey }
                guard box.writeJSONRPC(method: "initialized", expectedGeneration: generation),
                    box.writeJSONRPC(
                        id: "login-2", method: "account/login/start", params: loginParams,
                        expectedGeneration: generation)
                else { return failWrite() }
            case ("login-2", _):
                if let rpcError = envelope["error"] as? [String: Any] {
                    return failStream(isAPIKey ? fallback : ((rpcError["message"] as? String) ?? fallback))
                }
                if isAPIKey { return requestAccountRead() ? false : failWrite() }
                if let result, let id = result["loginId"] as? String, !id.isEmpty,
                    let urlString = result["authUrl"] as? String
                {
                    guard let url = Self.extractCodexAuthURL(from: urlString) else {
                        return failStream("Codex returned an invalid sign-in link.")
                    }
                    state.withLock { ($0.loginID, $0.awaitingCompletion) = (id, true) }
                    await MainActor.run {
                        guard let self, self.recordAuthorizationURL(url, generation: generation) else { return }
                        self.activeCodexLoginID = id
                        self.statusMessage = "Finish signing in with ChatGPT in your browser."
                        self.openAuthorizationURL()
                    }
                }
            case (_, "account/login/completed") where !isAPIKey:
                guard let params = envelope["params"] as? [String: Any] else { return false }
                let (expectedID, awaiting) = state.withLock { ($0.loginID, $0.awaitingCompletion) }
                guard awaiting, let expectedID, params["loginId"] as? String == expectedID else { return false }
                state.withLock { $0.awaitingCompletion = false }
                guard params["success"] as? Bool == true else {
                    return failStream((params["error"] as? String) ?? "ChatGPT sign-in did not complete.")
                }
                await MainActor.run {
                    guard let self, self.flowGeneration == generation else { return }
                    self.activeCodexLoginID = nil
                    self.authorizationURL = nil
                    self.phase = .verifying
                    self.statusMessage = "Confirming Codex account…"
                }
                return requestAccountRead() ? false : failWrite()
            case ("read-3", _):
                guard result?["account"] is [String: Any] else {
                    return failStream(
                        isAPIKey
                            ? "Codex did not confirm the API key sign-in."
                            : "Codex did not report a signed-in account.")
                }
                state.withLock { $0.succeeded = true }
                return true
            default: break
            }
            return false
        }

        guard flowGeneration == generation else { return }
        processBox.detachAndTerminateAsync(ifGeneration: generation)
        activeCodexLoginID = nil
        let final = state.withLock { $0 }
        if final.succeeded {
            finish(
                .succeeded, isAPIKey ? "Signed in with API key." : "Signed in with ChatGPT.",
                providerID: request.providerID, onComplete: onComplete)
        } else {
            fail(final.failureMessage ?? fallback)
        }
    }

    // MARK: - Helpers - State & Subprocess Runner

    func resetUI(phase: Phase, status: String? = nil, error: String? = nil) {
        self.phase = phase
        authorizationURL = nil
        acceptsInput = false
        inputPrompt = nil
        statusMessage = status
        errorMessage = error
        if phase != .verifying { didOpenAuthorizationURL = false }
    }

    private func runAfterSignOut(
        providerID: String, phase: Phase, status: String, _ action: @escaping @MainActor () -> Void
    ) {
        pendingMutationToken &+= 1
        let mutationToken = pendingMutationToken
        guard let signOutTask = pendingSignOutTask else { return action() }
        activeProviderID = providerID
        resetUI(phase: phase, status: status)
        Task { @MainActor [weak self] in
            await signOutTask.value
            guard let self, self.pendingMutationToken == mutationToken else { return }
            action()
        }
    }

    private func finish(
        _ phase: Phase, _ message: String, providerID: String, onComplete: @escaping @MainActor () async -> Void
    ) {
        resetUI(phase: phase, status: message)
        recordCredentialsChanged(for: providerID)
        Task { await onComplete() }
    }

    private func fail(_ message: String) { resetUI(phase: .failed, error: message) }

    private func recordCredentialsChanged(for providerID: String) {
        credentialEpochByProvider[providerID] = Self.recordCredentialChange(for: providerID)
    }

    private func beginCancelGeneration() -> (UInt64, ProcessHandle) {
        flowTask?.cancel()
        flowTask = nil
        activeCodexLoginID = nil
        didOpenAuthorizationURL = false
        return processBox.beginGeneration()
    }

    private func teardownAndAdvanceGeneration() -> UInt64 {
        let (next, previous) = beginCancelGeneration()
        flowGeneration = next
        ProcessBox.terminateAsync(previous)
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
            var lineBuffer = LineBuffer(maxLineBytes: 4 * 1024 * 1024)
            var readBuf = [UInt8](repeating: 0, count: 8192)
            let deadline = timeoutSeconds.map { Date().addingTimeInterval($0) }
            let crSet = CharacterSet(charactersIn: "\r")
            let isCancelled: () -> Bool = { !box.isCurrent(generation) || Task.isCancelled }
            var stoppedEarly = false

            func handle(_ data: Data) async -> Bool {
                let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: crSet)
                guard !line.isEmpty else { return false }
                return await onLine(line)
            }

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
                if !lineBuffer.append(readBuf[..<count]) {
                    stoppedEarly = true
                    break
                }
                while !isCancelled(), let lineData = lineBuffer.nextLine() {
                    if await handle(lineData) {
                        stoppedEarly = true
                        break
                    }
                }
                if stoppedEarly { break }
            }

            if !stoppedEarly, !isCancelled(), let remainder = lineBuffer.takeRemainder(), !remainder.isEmpty {
                _ = await handle(remainder)
            }
            if stoppedEarly || isCancelled() { box.detachAndTerminateAsync(ifGeneration: generation) }
            var status: Int32 = 0
            var waited: pid_t = 0
            let postEOFGrace = Date().addingTimeInterval(2.0)
            let reapDeadline = deadline.map { min($0, postEOFGrace) } ?? postEOFGrace
            while true {
                waited = waitpid(pid, &status, WNOHANG)
                if waited == pid || (waited < 0 && errno != EINTR) { break }
                if isCancelled() || Date() >= reapDeadline {
                    if let detached = box.detach(ifGeneration: generation), detached.stdinFD >= 0 {
                        close(detached.stdinFD)
                    }
                    SubprocessLifecycle.terminateProcessGroup(pid: pid)
                    repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
                    break
                }
                usleep(10_000)
            }
            SubprocessLifecycle.reap(pid: pid)
            return waited == pid && (status & 0x7F) == 0 ? ((status >> 8) & 0xFF) : -1
        }.value
    }

    nonisolated private static func performSignOut(
        providerID: String, baseKindID: String, executablePath: String?, method: String, homePath: String?
    ) -> String? {
        switch ProviderKind(rawValue: baseKindID) {
        case .antigravity:
            // Preserve `settings.json` (GCP project/location) and terminal `agy` login.
            do {
                try AntigravityProfileSupport.markSignedOut(
                    profileDir: AntigravityProfileSupport.profileDirectory(for: providerID))
                return nil
            } catch {
                Self.logger.error(
                    "Failed to sign out of Antigravity profile \(providerID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                return "Could not sign out of Antigravity."
            }
        case .codex, .claude:
            let isCodex = ProviderKind(rawValue: baseKindID) == .codex
            let name = isCodex ? "Codex" : "Claude"
            guard let expanded = HarnessDiscovery.expandTildePath(executablePath),
                FileManager.default.isExecutableFile(atPath: expanded)
            else { return "\(name) CLI is not available." }
            let env = baseEnvironment(
                stripping: [], homeKey: isCodex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR", homePath: homePath)
            guard
                let result = try? HarnessDiscovery.probe(
                    executable: expanded, arguments: isCodex ? ["logout"] : ["auth", "logout"],
                    environment: env, timeoutSeconds: 10.0),
                result.exitCode == 0
            else { return "Could not sign out of \(name)." }
            return nil
        case nil: return nil
        }
    }

    nonisolated private static func baseEnvironment(
        stripping keys: Set<String>, homeKey: String? = nil, homePath: String? = nil
    ) -> [String: String] {
        let extra: [String: String] =
            if let homeKey, let expanded = HarnessDiscovery.expandTildePath(homePath) { [homeKey: expanded] } else {
                [:]
            }
        return SubprocessLifecycle.loginEnvironment(extra: extra, stripping: keys, caseInsensitiveStrip: true)
    }

    // MARK: - Helpers - Parsing

    nonisolated private static func isNonBlank(_ raw: String?) -> Bool {
        !(raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    nonisolated private static func stripANSIEscapes(_ text: String) -> String {
        text.replacing(
            /\u{001B}(?:\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\)|\[[0-9;?]*[ -\/]*[@-~])/, with: "")
    }

    nonisolated private static func trimTrailingPunctuation(_ raw: Substring) -> String {
        var candidate = String(raw)
        while let last = candidate.last, ".,;:!?)>]\'\"".contains(last) { candidate.removeLast() }
        return candidate
    }

    nonisolated private static func validatedHTTPSHost(_ url: URL) -> String? {
        guard url.scheme == "https", url.user == nil, url.password == nil else { return nil }
        return url.host?.lowercased()
    }

    nonisolated private static func hostMatches(_ host: String, domains: [String]) -> Bool {
        domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    nonisolated public static func extractGoogleAuthURL(from line: String) -> URL? {
        guard let match = stripANSIEscapes(line).firstMatch(of: /https:\/\/accounts\.google\.com\/\S+/),
            let url = URL(string: trimTrailingPunctuation(match.output)),
            validatedHTTPSHost(url) == "accounts.google.com"
        else { return nil }
        return url
    }

    nonisolated public static func extractClaudeAuthURL(from line: String) -> URL? {
        for match in stripANSIEscapes(line).matches(of: /https:\/\/\S+/) {
            guard let url = URL(string: trimTrailingPunctuation(match.output)),
                let host = validatedHTTPSHost(url),
                hostMatches(host, domains: ["claude.ai", "claude.com", "anthropic.com"]),
                url.path.lowercased().contains(/^\/(?:oauth|authorize|login)(?:\/|$)/)
            else { continue }
            return url
        }
        return nil
    }

    nonisolated public static func extractCodexAuthURL(from raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
            let host = validatedHTTPSHost(url)
        else { return nil }
        if host == "auth.openai.com" { return url }
        guard hostMatches(host, domains: ["openai.com", "chatgpt.com"]),
            url.path.lowercased().contains(/^\/(?:oauth|authorize|login|auth)(?:\/|$)/)
        else { return nil }
        return url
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

    @discardableResult
    func recordAuthorizationURL(_ url: URL, generation: UInt64? = nil) -> Bool {
        if let generation, flowGeneration != generation { return false }
        guard !didOpenAuthorizationURL else { return false }
        didOpenAuthorizationURL = true
        authorizationURL = url
        phase = .waiting
        return true
    }
}
