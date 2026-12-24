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

        public var title: String {
            switch self {
            case .chatgpt: "ChatGPT"
            case .apiKey: "API key"
            }
        }

        public var symbolName: String {
            switch self {
            case .chatgpt: "person.crop.circle"
            case .apiKey: "key"
            }
        }
    }

    public enum ClaudeAuthMethod: String, CaseIterable, Sendable, Equatable {
        case claudeai, console, sso

        public var title: String {
            switch self {
            case .claudeai: "Claude.ai"
            case .console: "Console"
            case .sso: "SSO"
            }
        }

        public var symbolName: String {
            switch self {
            case .claudeai: "person.crop.circle"
            case .console: "key"
            case .sso: "building.2"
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
        public var codexAuthMethod: CodexAuthMethod {
            CodexAuthMethod(rawValue: method) ?? .chatgpt
        }
        public var claudeAuthMethod: ClaudeAuthMethod? { ClaudeAuthMethod(rawValue: method) }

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
            let old = state.withLock { Self.take(&$0) }
            Self.closeAndTerminate(old)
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
            if let old = detach(ifGeneration: expected) {
                Self.terminateAsync(old)
            }
        }

        @discardableResult
        func writeLine(_ line: String, expectedGeneration: UInt64, timeoutSeconds: TimeInterval = 2.0) -> Bool {
            guard let data = (line + "\n").data(using: .utf8) else { return false }
            let dupFD = state.withLock { s -> Int32 in
                guard s.generation == expectedGeneration, s.stdinFD >= 0 else { return -1 }
                return dup(s.stdinFD)
            }
            guard dupFD >= 0 else { return false }
            defer { close(dupFD) }
            guard Self.configureNonBlockingWrite(fd: dupFD) else { return false }
            return Self.writeAllNonBlocking(
                fd: dupFD,
                data: data,
                timeoutSeconds: timeoutSeconds,
                shouldContinue: { self.isCurrent(expectedGeneration) }
            )
        }

        @discardableResult
        func writeJSONRPC(
            id: String? = nil,
            method: String,
            params: [String: Any] = [:],
            expectedGeneration: UInt64,
            timeoutSeconds: TimeInterval = 2.0
        ) -> Bool {
            var payload: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
            if let id { payload["id"] = id }
            guard let data = SubprocessLifecycle.jsonLine(payload) else { return false }
            let dupFD = state.withLock { s -> Int32 in
                guard s.generation == expectedGeneration, s.stdinFD >= 0 else { return -1 }
                return dup(s.stdinFD)
            }
            guard dupFD >= 0 else { return false }
            defer { close(dupFD) }
            guard Self.configureNonBlockingWrite(fd: dupFD) else { return false }
            return Self.writeAllNonBlocking(
                fd: dupFD, data: data, timeoutSeconds: timeoutSeconds,
                shouldContinue: { self.isCurrent(expectedGeneration) })
        }

        fileprivate static func configureNonBlockingWrite(fd: Int32) -> Bool {
            guard fd >= 0 else { return false }
            var result: Int32
            repeat { result = fcntl(fd, F_SETFD, FD_CLOEXEC) } while result == -1 && errno == EINTR
            guard result != -1 else { return false }
            SubprocessLifecycle.disableSigpipe(fd: fd)
            return SubprocessLifecycle.setNonBlocking(fd: fd)
        }

        @discardableResult
        fileprivate static func writeAllNonBlocking(
            fd: Int32,
            data: Data,
            timeoutSeconds: TimeInterval = 2.0,
            shouldContinue: () -> Bool = { true }
        ) -> Bool {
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
                    if n == 0 { return false }
                    if errno == EINTR { continue }
                    if errno != EAGAIN && errno != EWOULDBLOCK { return false }
                    let pollMs = SubprocessLifecycle.remainingMilliseconds(until: deadline, cap: 50)
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let ready = Darwin.poll(&pfd, 1, pollMs)
                    if ready < 0 && errno != EINTR { return false }
                    if ready > 0 && (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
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
            Task.detached(priority: .utility) {
                Self.closeAndTerminate(target)
            }
        }

        private static func closeAndTerminate(_ target: ProcessHandle) {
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
            name: credentialsDidChangeNotification,
            object: nil,
            userInfo: ["providerID": providerID, "epoch": nextEpoch]
        )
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
        pendingMutationToken &+= 1
        let mutationToken = pendingMutationToken
        if let signOutTask = pendingSignOutTask {
            activeProviderID = request.providerID
            resetUI(phase: .starting, status: "Waiting for sign-out to finish…")
            Task { @MainActor [weak self] in
                await signOutTask.value
                guard let self, self.pendingMutationToken == mutationToken else { return }
                self.beginSignIn(request, onComplete: onComplete)
            }
            return
        }
        beginSignIn(request, onComplete: onComplete)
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
                    request: request, apiKey: trimmed, generation: generation, onComplete: onComplete
                )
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
            let wrote = box.writeLine(payload, expectedGeneration: generation)
            guard !wrote else { return }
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
        flowTask?.cancel()
        flowTask = nil
        activeCodexLoginID = nil
        didOpenAuthorizationURL = false
        let (nextGeneration, detached) = processBox.beginGeneration()
        flowGeneration = nextGeneration
        resetUI(phase: .cancelled, status: "Sign-in cancelled.")

        if detached.hasWork {
            Task.detached(priority: .utility) {
                if let loginID, detached.stdinFD >= 0 {
                    let cancelReq: [String: Any] = [
                        "jsonrpc": "2.0",
                        "id": "cancel-\(UUID().uuidString)",
                        "method": "account/login/cancel",
                        "params": ["loginId": loginID],
                    ]
                    if let data = SubprocessLifecycle.jsonLine(cancelReq),
                        ProcessBox.configureNonBlockingWrite(fd: detached.stdinFD)
                    {
                        ProcessBox.writeAllNonBlocking(fd: detached.stdinFD, data: data, timeoutSeconds: 0.5)
                    }
                }
                if detached.stdinFD >= 0 { close(detached.stdinFD) }
                if detached.pid > 0 { SubprocessLifecycle.terminateProcessGroup(pid: detached.pid) }
            }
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
        pendingMutationToken &+= 1
        let mutationToken = pendingMutationToken
        if let existingSignOut = pendingSignOutTask {
            activeProviderID = providerID
            resetUI(phase: .verifying, status: "Signing out…")
            Task { @MainActor [weak self] in
                await existingSignOut.value
                guard let self, self.pendingMutationToken == mutationToken else { return }
                self.beginSignOut(
                    providerID: providerID, baseKindID: baseKindID, executablePath: executablePath,
                    method: method, homePath: homePath, onComplete: onComplete
                )
            }
            return
        }
        beginSignOut(
            providerID: providerID, baseKindID: baseKindID, executablePath: executablePath,
            method: method, homePath: homePath, onComplete: onComplete
        )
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
                    executablePath: executablePath, method: method, homePath: homePath
                )
            }.value
            guard let self else { return }
            self.isSigningOut = false
            self.pendingSignOutTask = nil
            if let errorText {
                if self.flowGeneration == generation {
                    self.fail(errorText)
                }
            } else {
                if self.flowGeneration == generation {
                    self.resetUI(phase: .idle, status: "Signed out.")
                }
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
            flowTask = Task { [weak self] in
                await Task.detached(priority: .userInitiated) {
                    _ = AntigravityProfileSupport.prepareProfile(
                        instanceID: request.providerID, authMethod: method,
                        gcpProject: request.gcpProject, gcpLocation: request.gcpLocation
                    )
                }.value
                guard let self, self.flowGeneration == generation else { return }
                self.markConfigured(
                    isGeminiKey
                        ? "Gemini API key saved (not verified)."
                        : "Vertex AI / Agent Platform configured (not verified).",
                    providerID: request.providerID, onComplete: onComplete
                )
            }
            return
        }

        flowTask = Task { [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) { () -> (URL, [String: String]) in
                let profileDir = AntigravityProfileSupport.prepareProfile(
                    instanceID: request.providerID, authMethod: method,
                    gcpProject: request.gcpProject, gcpLocation: request.gcpLocation
                )
                var env = Self.baseEnvironment(stripping: AntigravityProfileSupport.strippedEnvironmentKeys)
                env.removeValue(forKey: "DISPLAY")
                env.removeValue(forKey: "WAYLAND_DISPLAY")
                env.merge(AntigravityProfileSupport.environment(profileDir: profileDir, authMethod: method)) { $1 }
                return (profileDir, env)
            }.value
            guard let self, self.flowGeneration == generation, !Task.isCancelled else { return }
            let (profileDir, env) = prepared
            self.startOAuthFlow(
                executablePath: request.executablePath,
                arguments: ["acp", "--gemini-dir", profileDir.path, "--app-data-dir", "antigravity-acp", "--login"],
                environment: env, label: "Antigravity", linkName: "Google",
                inputPrompt: "Paste code from Antigravity page", successStatus: "Signed in with Google.",
                providerID: request.providerID, generation: generation,
                extractURL: { Self.extractGoogleAuthURL(from: $0) },
                onSuccess: {
                    do {
                        try AntigravityProfileSupport.clearSignedOutMarkerOrThrow(profileDir: profileDir)
                    } catch {
                        Self.logger.error(
                            "Failed to clear Antigravity signed-out marker for \(request.providerID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                        )
                        throw error
                    }
                },
                onComplete: onComplete
            )
        }
    }

    private func startClaudeSignIn(
        _ request: SignInRequest, generation: UInt64, onComplete: @escaping @MainActor () async -> Void
    ) {
        let authMethod = request.claudeAuthMethod
        let homePath = request.homePath
        flowTask = Task { [weak self] in
            let env = await Task.detached(priority: .userInitiated) { () -> [String: String] in
                var env = Self.baseEnvironment(stripping: [], homeKey: "CLAUDE_CONFIG_DIR", homePath: homePath)
                // Prevent the CLI from opening a second browser tab while Ohm opens and tracks the URL.
                env["BROWSER"] = "true"
                return env
            }.value
            guard let self, self.flowGeneration == generation, !Task.isCancelled else { return }
            let args = ["auth", "login"] + (authMethod.map { ["--\($0.rawValue)"] } ?? [])
            self.startOAuthFlow(
                executablePath: request.executablePath, arguments: args, environment: env,
                label: "Claude", linkName: "Claude", inputPrompt: "Paste code from claude.ai",
                successStatus: "Signed in to Claude.", providerID: request.providerID, generation: generation,
                extractURL: { Self.extractClaudeAuthURL(from: $0) }, onSuccess: nil, onComplete: onComplete
            )
        }
    }

    private func startOAuthFlow(
        executablePath: String, arguments: [String], environment: [String: String],
        label: String, linkName: String, inputPrompt: String, successStatus: String,
        providerID: String, generation: UInt64,
        extractURL: @escaping @Sendable (String) -> URL?,
        onSuccess: (@Sendable () throws -> Void)?,
        onComplete: @escaping @MainActor () async -> Void
    ) {
        let box = processBox
        statusMessage = "Starting \(label) sign-in…"
        flowTask = Task { [weak self] in
            let child = await Task.detached(priority: .userInitiated) {
                Self.spawnAndAttach(
                    executablePath: executablePath, arguments: arguments, environment: environment,
                    separateStderr: false, box: box, generation: generation
                )
            }.value
            guard let self, self.flowGeneration == generation, !Task.isCancelled else {
                if let child { close(child.stdout) }
                box.detachAndTerminateAsync(ifGeneration: generation)
                return
            }
            guard let child else {
                self.fail("Could not start \(label) sign-in.")
                return
            }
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
                if exitStatus == 0 {
                    do {
                        try onSuccess?()
                        self.succeed(successStatus, providerID: providerID, onComplete: onComplete)
                    } catch {
                        self.fail("Signed in, but could not update \(label) sign-in state. Try again.")
                    }
                } else {
                    self.fail("\(linkName) sign-in did not complete. Try again.")
                }
            }
        }
    }

    private func startCodexSignIn(
        _ request: SignInRequest, generation: UInt64, onComplete: @escaping @MainActor () async -> Void
    ) {
        if request.codexAuthMethod == .apiKey {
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
        let box = processBox
        let homePath = request.homePath
        let executablePath = request.executablePath
        let child = await Task.detached(priority: .userInitiated) { () -> SubprocessLifecycle.SpawnedChild? in
            guard box.isCurrent(generation), !Task.isCancelled else { return nil }
            let env = Self.baseEnvironment(stripping: [], homeKey: "CODEX_HOME", homePath: homePath)
            return Self.spawnAndAttach(
                executablePath: executablePath, arguments: ["app-server"], environment: env,
                separateStderr: true, box: box, generation: generation
            )
        }.value
        guard let child else {
            if flowGeneration == generation { fail("Could not start Codex.") }
            return
        }
        guard flowGeneration == generation, !Task.isCancelled else {
            close(child.stdout)
            box.detachAndTerminateAsync(ifGeneration: generation)
            return
        }

        let isAPIKey = apiKey != nil
        let initWrote = await Task.detached(priority: .userInitiated) {
            box.writeJSONRPC(
                id: "init-1", method: "initialize",
                params: ["clientInfo": ["name": "ohm", "title": "Ohm", "version": "1.0.0"]],
                expectedGeneration: generation)
        }.value
        guard initWrote else {
            close(child.stdout)
            box.detachAndTerminateAsync(ifGeneration: generation)
            if flowGeneration == generation { fail("Could not communicate with Codex.") }
            return
        }

        let state = Mutex(CodexStreamResult())
        _ = await Self.streamLines(
            from: child.stdout, pid: child.pid, timeoutSeconds: isAPIKey ? 20.0 : nil,
            box: box, generation: generation
        ) { [weak self] line in
            guard box.isCurrent(generation), let envelope = OhmJSON.parseObject(line) else { return false }
            let idString = (envelope["id"] as? String) ?? (envelope["id"] as? Int).map(String.init)
            let method = envelope["method"] as? String
            let rpcError = envelope["error"] as? [String: Any]
            let result = envelope["result"] as? [String: Any]
            let params = envelope["params"] as? [String: Any]

            if idString == "init-1" {
                var loginParams: [String: Any] = ["type": apiKey == nil ? "chatgpt" : "apiKey"]
                if let apiKey { loginParams["apiKey"] = apiKey }
                guard
                    box.writeJSONRPC(method: "initialized", expectedGeneration: generation),
                    box.writeJSONRPC(
                        id: "login-2", method: "account/login/start", params: loginParams,
                        expectedGeneration: generation)
                else {
                    state.withLock { $0.failureMessage = "Codex sign-in process stopped accepting input." }
                    return true
                }
            } else if idString == "login-2" {
                if let rpcError {
                    let fallback = isAPIKey ? "Codex did not accept the API key." : "Codex sign-in did not complete."
                    state.withLock {
                        $0.failureMessage = isAPIKey ? fallback : ((rpcError["message"] as? String) ?? fallback)
                    }
                    return true
                }
                if isAPIKey {
                    guard
                        box.writeJSONRPC(
                            id: "read-3", method: "account/read", params: ["refreshToken": false],
                            expectedGeneration: generation)
                    else {
                        state.withLock { $0.failureMessage = "Codex sign-in process stopped accepting input." }
                        return true
                    }
                } else if let result,
                    let id = result["loginId"] as? String, !id.isEmpty,
                    let urlString = result["authUrl"] as? String
                {
                    guard let url = Self.extractCodexAuthURL(from: urlString) else {
                        state.withLock { $0.failureMessage = "Codex returned an invalid sign-in link." }
                        return true
                    }
                    state.withLock {
                        $0.loginID = id
                        $0.awaitingCompletion = true
                    }
                    await MainActor.run {
                        guard let self, self.recordAuthorizationURL(url, generation: generation) else { return }
                        self.activeCodexLoginID = id
                        self.statusMessage = "Finish signing in with ChatGPT in your browser."
                        self.openAuthorizationURL()
                    }
                }
            } else if !isAPIKey, method == "account/login/completed", let params {
                let (expectedID, awaiting) = state.withLock { ($0.loginID, $0.awaitingCompletion) }
                guard awaiting, let expectedID, params["loginId"] as? String == expectedID else { return false }
                state.withLock { $0.awaitingCompletion = false }
                if params["success"] as? Bool == true {
                    await MainActor.run {
                        guard let self, self.flowGeneration == generation else { return }
                        self.activeCodexLoginID = nil
                        self.authorizationURL = nil
                        self.phase = .verifying
                        self.statusMessage = "Confirming Codex account…"
                    }
                    guard
                        box.writeJSONRPC(
                            id: "read-3", method: "account/read", params: ["refreshToken": false],
                            expectedGeneration: generation)
                    else {
                        state.withLock { $0.failureMessage = "Codex sign-in process stopped accepting input." }
                        return true
                    }
                } else {
                    let msg = (params["error"] as? String) ?? "ChatGPT sign-in did not complete."
                    state.withLock { $0.failureMessage = msg }
                    return true
                }
            } else if idString == "read-3" {
                let hasAccount = result?["account"] is [String: Any]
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
        processBox.detachAndTerminateAsync(ifGeneration: generation)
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

    func resetUI(phase: Phase, status: String? = nil, error: String? = nil) {
        self.phase = phase
        authorizationURL = nil
        acceptsInput = false
        inputPrompt = nil
        statusMessage = status
        errorMessage = error
        if phase != .verifying {
            didOpenAuthorizationURL = false
        }
    }

    private func markConfigured(
        _ message: String, providerID: String, onComplete: @escaping @MainActor () async -> Void
    ) {
        resetUI(phase: .configured, status: message)
        recordCredentialsChanged(for: providerID)
        Task { await onComplete() }
    }

    private func succeed(_ message: String, providerID: String, onComplete: @escaping @MainActor () async -> Void) {
        resetUI(phase: .succeeded, status: message)
        recordCredentialsChanged(for: providerID)
        Task { await onComplete() }
    }

    private func fail(_ message: String) { resetUI(phase: .failed, error: message) }

    private func recordCredentialsChanged(for providerID: String) {
        let epoch = Self.recordCredentialChange(for: providerID)
        credentialEpochByProvider[providerID] = epoch
    }

    private func teardownAndAdvanceGeneration() -> UInt64 {
        flowTask?.cancel()
        flowTask = nil
        activeCodexLoginID = nil
        didOpenAuthorizationURL = false
        let (next, previous) = processBox.beginGeneration()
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
                if !lineBuffer.append(readBuf[..<count]) {
                    stoppedEarly = true
                    break
                }
                while !isCancelled(), let lineData = lineBuffer.nextLine() {
                    let line = String(decoding: lineData, as: UTF8.self)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    if !line.isEmpty, await onLine(line) {
                        stoppedEarly = true
                        break
                    }
                }
                if stoppedEarly { break }
            }

            if !stoppedEarly, !isCancelled(), let remainder = lineBuffer.takeRemainder(), !remainder.isEmpty {
                let line = String(decoding: remainder, as: UTF8.self).trimmingCharacters(
                    in: CharacterSet(charactersIn: "\r"))
                if !line.isEmpty { _ = await onLine(line) }
            }
            if stoppedEarly || isCancelled() {
                box.detachAndTerminateAsync(ifGeneration: generation)
            }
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
            // Only remove Ohm's profile token and record `.signed-out` so existing `settings.json`
            // (including GCP project/location) is preserved and terminal `agy` stays signed in.
            do {
                try AntigravityProfileSupport.markSignedOut(
                    profileDir: AntigravityProfileSupport.profileDirectory(for: providerID)
                )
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
            let failure = "Could not sign out of \(name)."
            guard let expanded = HarnessDiscovery.expandTildePath(executablePath),
                FileManager.default.isExecutableFile(atPath: expanded)
            else {
                return "\(name) CLI is not available."
            }
            let env = baseEnvironment(
                stripping: [], homeKey: isCodex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR", homePath: homePath)
            guard
                let result = try? HarnessDiscovery.probe(
                    executable: expanded, arguments: isCodex ? ["logout"] : ["auth", "logout"],
                    environment: env, timeoutSeconds: 10.0),
                result.exitCode == 0
            else { return failure }
            return nil
        case nil:
            return nil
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

    nonisolated private static func stripANSIEscapes(_ text: String) -> String {
        text.replacing(
            /\u{001B}(?:\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\)|\[[0-9;?]*[ -\/]*[@-~])/, with: "")
    }

    nonisolated private static func trimTrailingPunctuation(_ raw: Substring) -> String {
        var candidate = String(raw)
        while let last = candidate.last, ".,;:!?)>]\'\"".contains(last) { candidate.removeLast() }
        return candidate
    }

    nonisolated public static func extractGoogleAuthURL(from line: String) -> URL? {
        let clean = stripANSIEscapes(line)
        guard let match = clean.firstMatch(of: /https:\/\/accounts\.google\.com\/\S+/),
            let url = URL(string: trimTrailingPunctuation(match.output)),
            url.scheme == "https", url.user == nil, url.password == nil,
            url.host?.lowercased() == "accounts.google.com"
        else { return nil }
        return url
    }

    nonisolated public static func extractClaudeAuthURL(from line: String) -> URL? {
        let clean = stripANSIEscapes(line)
        for match in clean.matches(of: /https:\/\/\S+/) {
            guard let url = URL(string: trimTrailingPunctuation(match.output)),
                url.scheme == "https", url.user == nil, url.password == nil,
                let host = url.host?.lowercased(),
                host == "claude.ai" || host.hasSuffix(".claude.ai")
                    || host == "claude.com" || host.hasSuffix(".claude.com")
                    || host == "anthropic.com" || host.hasSuffix(".anthropic.com")
            else { continue }
            if url.path.lowercased().contains(/^\/(?:oauth|authorize|login)(?:\/|$)/) {
                return url
            }
        }
        return nil
    }

    nonisolated public static func extractCodexAuthURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
            url.scheme == "https", url.user == nil, url.password == nil,
            let host = url.host?.lowercased()
        else { return nil }
        if host == "auth.openai.com" {
            return url
        }
        let isAllowedDomain =
            host == "openai.com" || host.hasSuffix(".openai.com")
            || host == "chatgpt.com" || host.hasSuffix(".chatgpt.com")
        guard isAllowedDomain else { return nil }
        if url.path.lowercased().contains(/^\/(?:oauth|authorize|login|auth)(?:\/|$)/) {
            return url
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
