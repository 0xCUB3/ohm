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

    private struct JSONRPCRequest<Params: Encodable & Sendable>: Encodable, Sendable {
        let jsonrpc = "2.0"
        let id: String?
        let method: String
        let params: Params

        init(id: String? = nil, method: String, params: Params) {
            self.id = id
            self.method = method
            self.params = params
        }
    }

    private struct CodexEmptyParams: Encodable, Sendable {}

    private struct CodexClientInfo: Encodable, Sendable {
        let name: String
        let title: String
        let version: String
    }

    private struct CodexInitializeParams: Encodable, Sendable {
        let clientInfo: CodexClientInfo
    }

    private struct CodexLoginStartParams: Encodable, Sendable {
        let type: String
        let apiKey: String?
    }

    private struct CodexAccountReadParams: Encodable, Sendable {
        let refreshToken: Bool
    }

    private struct CodexLoginCancelParams: Encodable, Sendable {
        let loginId: String
    }

    private struct CodexRPCError: Decodable, Sendable {
        let message: String?
    }

    private struct CodexLoginStartResult: Decodable, Sendable {
        let loginId: String?
        let authUrl: String?
    }

    private struct CodexLoginCompletedParams: Decodable, Sendable {
        let loginId: String?
        let success: Bool?
        let error: String?
    }

    private struct CodexAccountSummary: Decodable, Sendable {}

    private struct CodexAccountReadResult: Decodable, Sendable {
        let account: CodexAccountSummary?
    }

    private struct CodexServerEnvelope: Decodable, Sendable {
        let idString: String?
        let method: String?
        let error: CodexRPCError?
        let loginResult: CodexLoginStartResult?
        let completedParams: CodexLoginCompletedParams?
        let accountResult: CodexAccountReadResult?

        private enum CodingKeys: String, CodingKey {
            case id, method, error, result, params
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let s = try? c.decode(String.self, forKey: .id) {
                idString = s
            } else if let n = try? c.decode(Int.self, forKey: .id) {
                idString = String(n)
            } else {
                idString = nil
            }
            method = try c.decodeIfPresent(String.self, forKey: .method)
            error = try? c.decodeIfPresent(CodexRPCError.self, forKey: .error)
            loginResult = try? c.decodeIfPresent(CodexLoginStartResult.self, forKey: .result)
            accountResult = try? c.decodeIfPresent(CodexAccountReadResult.self, forKey: .result)
            completedParams = try? c.decodeIfPresent(CodexLoginCompletedParams.self, forKey: .params)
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
        func writeEncodableLine<T: Encodable>(
            _ value: T,
            expectedGeneration: UInt64,
            timeoutSeconds: TimeInterval = 2.0
        ) -> Bool {
            guard let data = try? JSONEncoder().encode(value),
                let line = String(data: data, encoding: .utf8)
            else { return false }
            return writeLine(line, expectedGeneration: expectedGeneration, timeoutSeconds: timeoutSeconds)
        }

        fileprivate static func configureNonBlockingWrite(fd: Int32) -> Bool {
            guard fd >= 0 else { return false }
            func call(_ cmd: Int32, _ arg: Int32? = nil) -> Int32 {
                var result: Int32
                repeat {
                    result = arg.map { fcntl(fd, cmd, $0) } ?? fcntl(fd, cmd)
                } while result == -1 && errno == EINTR
                return result
            }
            guard call(F_SETFD, FD_CLOEXEC) != -1 else { return false }
            guard call(F_SETNOSIGPIPE, 1) != -1 else { return false }
            let flags = call(F_GETFL)
            guard flags != -1 else { return false }
            if (flags & O_NONBLOCK) == 0 {
                guard call(F_SETFL, flags | O_NONBLOCK) != -1 else { return false }
            }
            return true
        }

        @discardableResult
        fileprivate static func writeAllNonBlocking(
            fd: Int32,
            data: Data,
            timeoutSeconds: TimeInterval = 2.0,
            shouldContinue: () -> Bool = { true }
        ) -> Bool {
            let clock = ContinuousClock()
            let clamped = max(0, timeoutSeconds)
            let wholeSeconds = Int64(clamped)
            let fractionalNanos = Int64((clamped - Double(wholeSeconds)) * 1_000_000_000)
            let deadline = clock.now.advanced(by: .seconds(wholeSeconds) + .nanoseconds(fractionalNanos))
            return data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                var written = 0
                while written < raw.count {
                    if !shouldContinue() { return false }
                    let now = clock.now
                    if now >= deadline { return false }
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n > 0 {
                        written += n
                        continue
                    }
                    if n == 0 { return false }
                    if errno == EINTR { continue }
                    if errno != EAGAIN && errno != EWOULDBLOCK { return false }
                    let remaining = now.duration(to: deadline)
                    let ms =
                        Int64(remaining.components.seconds) * 1000
                        + remaining.components.attoseconds / 1_000_000_000_000_000
                    let pollMs = Int32(min(50, max(1, ms)))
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
                    let cancelReq = JSONRPCRequest(
                        id: "cancel-\(UUID().uuidString)",
                        method: "account/login/cancel",
                        params: CodexLoginCancelParams(loginId: loginID)
                    )
                    if var data = try? JSONEncoder().encode(cancelReq) {
                        data.append(0x0A)
                        if ProcessBox.configureNonBlockingWrite(fd: detached.stdinFD) {
                            ProcessBox.writeAllNonBlocking(fd: detached.stdinFD, data: data, timeoutSeconds: 0.5)
                        }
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
        let initRequest = JSONRPCRequest(
            id: "init-1",
            method: "initialize",
            params: CodexInitializeParams(
                clientInfo: CodexClientInfo(name: "ohm", title: "Ohm", version: "1.0.0")
            )
        )
        let initWrote = await Task.detached(priority: .userInitiated) {
            box.writeEncodableLine(initRequest, expectedGeneration: generation)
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
            guard box.isCurrent(generation), let data = line.data(using: .utf8),
                let envelope = try? JSONDecoder().decode(CodexServerEnvelope.self, from: data)
            else { return false }

            if envelope.idString == "init-1" {
                let params =
                    apiKey.map { CodexLoginStartParams(type: "apiKey", apiKey: $0) }
                    ?? CodexLoginStartParams(type: "chatgpt", apiKey: nil)
                guard
                    box.writeEncodableLine(
                        JSONRPCRequest(method: "initialized", params: CodexEmptyParams()),
                        expectedGeneration: generation
                    ),
                    box.writeEncodableLine(
                        JSONRPCRequest(id: "login-2", method: "account/login/start", params: params),
                        expectedGeneration: generation
                    )
                else {
                    state.withLock { $0.failureMessage = "Codex sign-in process stopped accepting input." }
                    return true
                }
            } else if envelope.idString == "login-2" {
                if let rpcError = envelope.error {
                    let fallback = isAPIKey ? "Codex did not accept the API key." : "Codex sign-in did not complete."
                    state.withLock { $0.failureMessage = isAPIKey ? fallback : (rpcError.message ?? fallback) }
                    return true
                }
                if isAPIKey {
                    guard
                        box.writeEncodableLine(
                            JSONRPCRequest(
                                id: "read-3",
                                method: "account/read",
                                params: CodexAccountReadParams(refreshToken: false)
                            ),
                            expectedGeneration: generation
                        )
                    else {
                        state.withLock { $0.failureMessage = "Codex sign-in process stopped accepting input." }
                        return true
                    }
                } else if let result = envelope.loginResult,
                    let id = result.loginId, !id.isEmpty,
                    let urlString = result.authUrl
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
            } else if !isAPIKey, envelope.method == "account/login/completed",
                let params = envelope.completedParams
            {
                let (expectedID, awaiting) = state.withLock { ($0.loginID, $0.awaitingCompletion) }
                guard awaiting, let expectedID, params.loginId == expectedID else { return false }
                state.withLock { $0.awaitingCompletion = false }
                if params.success == true {
                    await MainActor.run {
                        guard let self, self.flowGeneration == generation else { return }
                        self.activeCodexLoginID = nil
                        self.authorizationURL = nil
                        self.phase = .verifying
                        self.statusMessage = "Confirming Codex account…"
                    }
                    guard
                        box.writeEncodableLine(
                            JSONRPCRequest(
                                id: "read-3",
                                method: "account/read",
                                params: CodexAccountReadParams(refreshToken: false)
                            ),
                            expectedGeneration: generation
                        )
                    else {
                        state.withLock { $0.failureMessage = "Codex sign-in process stopped accepting input." }
                        return true
                    }
                } else {
                    let msg = params.error ?? "ChatGPT sign-in did not complete."
                    state.withLock { $0.failureMessage = msg }
                    return true
                }
            } else if envelope.idString == "read-3" {
                let hasAccount = envelope.accountResult?.account != nil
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
                try AntigravityProfileSupport.markSignedOutOrThrow(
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
        case nil:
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
            url.scheme == "https", url.user == nil, url.password == nil,
            url.host?.lowercased() == "accounts.google.com"
        else { return nil }
        return url
    }

    nonisolated public static func extractClaudeAuthURL(from line: String) -> URL? {
        let clean = stripANSIEscapes(line)
        var start = clean.startIndex
        while let range = clean.range(of: #"https://\S+"#, options: .regularExpression, range: start..<clean.endIndex) {
            start = range.upperBound
            guard let url = URL(string: trimTrailingPunctuation(clean[range])),
                url.scheme == "https", url.user == nil, url.password == nil,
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
        if url.path.lowercased().range(of: #"^/(?:oauth|authorize|login|auth)(?:/|$)"#, options: .regularExpression)
            != nil
        {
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

    func shouldAutoOpenAuthorizationURL() -> Bool {
        !didOpenAuthorizationURL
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
