import Darwin
import Foundation
@preconcurrency import JavaScriptCore
import OhmCore
import Synchronization

public struct JSREPLResult: Sendable, Equatable, Codable {
    public let valueJSON: String
    public let logs: [String]
    /// The tabs its calls were about, by title and address.
    public var tabs: [String] = []

    /// What the agent that ran it is told: where it ran, what it printed, and its value on the last line.
    public var reply: String {
        ((tabs.isEmpty ? [] : ["# tab: " + tabs.joined(separator: ", ")]) + logs + [valueJSON]).joined(separator: "\n")
    }
}

public enum OhmJSREPLError: Error, Sendable, Equatable, CustomStringConvertible {
    /// `logs` are the `console.log` lines printed before the failure (the latest ones when there were many).
    case jsException(String, logs: [String] = [])
    /// `pending` names the tool calls still in flight, including any approval they wait on.
    case executionTimedOut(seconds: TimeInterval, pending: [String] = [], logs: [String] = [])
    case bridgeFailed(String)

    /// Plain text for JS `Error.message` and the CLI. A bare `{"error": …}` tool payload reads as its message;
    /// structured payloads (human takeover) stay intact JSON.
    public var description: String {
        switch self {
        case .jsException(let message, let logs):
            return message + Self.logSection(logs)
        case .executionTimedOut(let seconds, let pending, let logs):
            let stuck = pending.isEmpty ? "" : "\nStill waiting on: " + pending.joined(separator: "; ")
            return "Timed out after \(String(format: "%g", seconds))s" + stuck + Self.logSection(logs)
        case .bridgeFailed(let raw):
            return OhmSocketClient.toolErrorMessage(raw)
        }
    }

    private static func logSection(_ logs: [String]) -> String {
        logs.isEmpty ? "" : "\nconsole output before the error:\n" + logs.joined(separator: "\n")
    }
}

private final class JSContextBox: @unchecked Sendable {
    let vm: JSVirtualMachine
    let context: JSContext

    init() {
        let vm = JSVirtualMachine()!
        self.vm = vm
        self.context = JSContext(virtualMachine: vm)!
    }
}

private typealias SetTimeLimitFn =
    @convention(c) (
        JSContextGroupRef?, Double,
        (@convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> CBool)?,
        UnsafeMutableRawPointer?
    ) -> Void
private typealias ClearTimeLimitFn = @convention(c) (JSContextGroupRef?) -> Void

private func jscSymbol<T>(_ name: String, as _: T.Type) -> T? {
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: T.self) }
}

private let jscSetExecutionTimeLimit = jscSymbol("JSContextGroupSetExecutionTimeLimit", as: SetTimeLimitFn.self)
private let jscClearExecutionTimeLimit = jscSymbol("JSContextGroupClearExecutionTimeLimit", as: ClearTimeLimitFn.self)

private final class TerminateFlag: Sendable {
    private let state: Mutex<(shouldTerminate: Bool, deadline: Date, pollLimit: Double)>

    init(deadline: Date = .distantFuture, pollLimit: Double = 0.05) {
        self.state = Mutex((false, deadline, max(0.01, pollLimit)))
    }

    var pollLimit: Double { state.withLock { $0.pollLimit } }
    func requestTermination() { state.withLock { $0.shouldTerminate = true } }
    func extend(to deadline: Date) { state.withLock { $0.deadline = max($0.deadline, deadline) } }
    func shouldStop() -> Bool { state.withLock { $0.shouldTerminate || Date() >= $0.deadline } }
}

private let jscTerminateCallback: @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> CBool = {
    ctxRef, userData in
    guard let userData else { return true }
    let flag = Unmanaged<TerminateFlag>.fromOpaque(userData).takeUnretainedValue()
    if flag.shouldStop() { return true }
    if let ctxRef, let groupRef = JSContextGetGroup(ctxRef) {
        // JSC fires a watchdog callback only once when returning false unless explicitly re-armed.
        jscSetExecutionTimeLimit?(groupRef, flag.pollLimit, jscTerminateCallback, userData)
    }
    return false
}

private final class EvaluationGate: Sendable {
    private enum AcquireOutcome: Sendable {
        case acquired
        case cancelled
        case timedOut
    }

    private struct State: Sendable {
        var isLocked = false
        var nextID: UInt64 = 0
        var waiters: [(id: UInt64, continuation: CheckedContinuation<AcquireOutcome, Never>)] = []
    }

    private let state = Mutex(State())

    func acquire(timeout: TimeInterval) async throws {
        try Task.checkCancellation()
        let waiterID = state.withLock { s -> UInt64 in
            s.nextID += 1
            return s.nextID
        }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self?.finishWaiter(id: waiterID, outcome: .timedOut)
        }
        defer { timer.cancel() }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AcquireOutcome, Never>) in
                let immediate = state.withLock { s -> AcquireOutcome? in
                    if Task.isCancelled { return .cancelled }
                    if !s.isLocked {
                        s.isLocked = true
                        return .acquired
                    }
                    s.waiters.append((waiterID, continuation))
                    return nil
                }
                if let immediate { continuation.resume(returning: immediate) }
            }
        } onCancel: {
            finishWaiter(id: waiterID, outcome: .cancelled)
        }
        switch outcome {
        case .acquired:
            if Task.isCancelled {
                release()
                throw CancellationError()
            }
        case .cancelled:
            throw CancellationError()
        case .timedOut:
            throw OhmJSREPLError.executionTimedOut(
                seconds: timeout, pending: ["waiting for previous browser_repl"])
        }
    }

    private func finishWaiter(id: UInt64, outcome: AcquireOutcome) {
        state.withLock { s in
            s.waiters.firstIndex { $0.id == id }.map { s.waiters.remove(at: $0).continuation }
        }?.resume(returning: outcome)
    }

    func release() {
        state.withLock { s -> CheckedContinuation<AcquireOutcome, Never>? in
            guard !s.waiters.isEmpty else {
                s.isLocked = false
                return nil
            }
            return s.waiters.removeFirst().continuation
        }?.resume(returning: .acquired)
    }
}

/// Immutable per-evaluation policy token that is synchronously revoked when `evaluate(...)` returns, times out,
/// or is cancelled. It also holds the evaluation's logs, in-flight tool calls, child bridge tasks, and owned tabs.
public final class REPLEvaluationToken: Sendable {
    // MARK: - Types

    /// What becomes of the tabs a script opens once it ends.
    enum TabExit {
        /// Only `withTab` closes its own.
        case asScripted
        case close
        /// Even `withTab` leaves its tab for the next run.
        case keep
    }

    private struct ControlState: Sendable {
        var revoked = false
        var nextTaskID: UInt64 = 0
        var childTasks: [UInt64: Task<Void, Never>] = [:]
    }

    private struct Activity {
        var logs: [String] = []
        var logCharacters = 0
        var omittedLogLines = 0
        var tabs: [String] = []
        var pending: [(id: Int, label: String)] = []
        var nextID = 0
        var waitingForPerson = 0
        var lastAnswerAt: Date?
    }

    // MARK: - Static Variables

    fileprivate static let maxLogLineCharacters = 4_000
    private static let maxLogLines = 500
    private static let maxLogTotalCharacters = 64_000

    // MARK: - Variables

    public let policyContext: AgentPolicyContext
    fileprivate let terminateFlag: TerminateFlag
    private let control = Mutex(ControlState())
    private let activity = Mutex(Activity())
    private let ownership = Mutex<(tabs: Set<UUID>, exit: TabExit, isSettled: Bool)>(([], .asScripted, false))

    // MARK: - Initializers

    fileprivate init(policyContext: AgentPolicyContext, terminateFlag: TerminateFlag) {
        self.policyContext = policyContext
        self.terminateFlag = terminateFlag
    }

    // MARK: - Actions

    public var isRevoked: Bool { control.withLock { $0.revoked } }
    var tabExit: TabExit { ownership.withLock { $0.exit } }
    var logs: [String] { activity.withLock { $0.logs } }
    var tabs: [String] { activity.withLock { $0.tabs } }

    public func revoke() {
        let tasks = control.withLock { state -> [Task<Void, Never>] in
            state.revoked = true
            defer { state.childTasks.removeAll() }
            return Array(state.childTasks.values)
        }
        for task in tasks { task.cancel() }
    }

    @discardableResult
    func launchChildTask(_ operation: @escaping @Sendable () async -> Void) -> Bool {
        control.withLock { state in
            guard !state.revoked else { return false }
            state.nextTaskID += 1
            let id = state.nextTaskID
            state.childTasks[id] = Task { [weak self] in
                await operation()
                self?.control.withLock { _ = $0.childTasks.removeValue(forKey: id) }
            }
            return true
        }
    }

    /// Decides for the tabs opened from here on. Keeping them, which the person asked for, outlasts the script's say.
    func setTabExit(_ exit: TabExit) { ownership.withLock { if $0.exit != .keep { $0.exit = exit } } }

    /// False once the evaluation has ended, when nothing is left to close the tab later.
    func own(_ tabID: UUID) -> Bool {
        ownership.withLock { state in
            guard !state.isSettled else { return false }
            state.tabs.insert(tabID)
            return true
        }
    }

    /// Whether the evaluation still owned the tab, so it is closed exactly once.
    func disown(_ tabID: UUID) -> Bool { ownership.withLock { $0.tabs.remove(tabID) != nil } }

    /// Ends ownership and hands back the tabs still open. A tab whose opening finishes later is refused by `own`.
    func settleOwnership() -> Set<UUID> {
        ownership.withLock { state in
            defer { (state.tabs, state.isSettled) = ([], true) }
            return state.tabs
        }
    }

    func log(_ line: String) {
        let bounded =
            line.count > Self.maxLogLineCharacters
            ? String(line.prefix(Self.maxLogLineCharacters)) + "… [truncated]" : line
        activity.withLock { state in
            state.logs.append(bounded)
            state.logCharacters += bounded.count + 1
            while state.logs.count > Self.maxLogLines
                || (state.logCharacters > Self.maxLogTotalCharacters && state.logs.count > 1)
            {
                state.logCharacters -= state.logs.removeFirst().count + 1
                state.omittedLogLines += 1
            }
        }
    }

    func note(tab: String) {
        activity.withLock { if !$0.tabs.contains(tab), $0.tabs.count < 8 { $0.tabs.append(tab) } }
    }

    /// Runs one tool call under a policy whose approval handler marks the call as waiting for consent.
    func track(_ tool: String, _ body: (AgentPolicyContext) async -> AgentToolResult) async -> AgentToolResult {
        let id = activity.withLock { state -> Int in
            state.nextID += 1
            state.pending.append((state.nextID, tool))
            return state.nextID
        }
        defer { activity.withLock { $0.pending.removeAll { $0.id == id } } }
        let relabel: @Sendable (String) -> Void = { [self] label in
            activity.withLock { state in
                if let index = state.pending.firstIndex(where: { $0.id == id }) { state.pending[index].label = label }
            }
        }
        let policy = policyContext
        var approvalHandler: (@Sendable (AgentApprovalRequest) async -> Bool)?
        if let handler = policy.approvalHandler {
            approvalHandler = { [self] request in
                relabel("\(tool) (waiting for approval: \(request.actionSummary))")
                activity.withLock { $0.waitingForPerson += 1 }
                defer {
                    activity.withLock {
                        $0.waitingForPerson -= 1
                        $0.lastAnswerAt = Date()
                    }
                    relabel(tool)
                }
                return await handler(request)
            }
        }
        return await body(
            AgentPolicyContext(
                isPrivateSpace: policy.isPrivateSpace, trustDialMode: policy.trustDialMode,
                autoStartDriving: policy.autoStartDriving, isHumanDirectAction: policy.isHumanDirectAction,
                computerUseEnabled: policy.computerUseEnabled, allowInternalAskTools: policy.allowInternalAskTools,
                memoryAccess: policy.memoryAccess, approvalHandler: approvalHandler,
                permissions: { await policy.currentPermissions() },
                onVaultUsed: policy.onVaultUsed, excludedToolNames: policy.excludedToolNames))
    }

    /// When the evaluation runs out of its `seconds`: the person's time to answer isn't counted against it.
    func deadline(after seconds: TimeInterval) -> Date? {
        activity.withLock {
            $0.waitingForPerson > 0 ? Date().addingTimeInterval(seconds) : $0.lastAnswerAt?.addingTimeInterval(seconds)
        }
    }

    func timedOut(after seconds: TimeInterval) -> OhmJSREPLError {
        let (pending, recent, omitted) = activity.withLock { ($0.pending.map(\.label), $0.logs, $0.omittedLogLines) }
        return .executionTimedOut(seconds: seconds, pending: pending, logs: Self.tail(recent, omittedBefore: omitted))
    }

    func failed(_ message: String) -> OhmJSREPLError {
        let (recent, omitted) = activity.withLock { ($0.logs, $0.omittedLogLines) }
        let hint = message.contains("is not a function") ? "\n" + OhmJSREPL.names : ""
        return .jsException(message + hint, logs: Self.tail(recent, omittedBefore: omitted))
    }

    /// The latest log lines that fit in about 2,000 characters (each capped at 500), led by an omission count.
    private static func tail(_ logs: [String], omittedBefore: Int = 0) -> [String] {
        var kept: [String] = []
        var budget = 2_000
        for line in logs.reversed() {
            let capped = line.count > 500 ? line.prefix(500) + "…" : line
            guard capped.count <= budget else { break }
            budget -= capped.count + 1
            kept.append(capped)
        }
        let omitted = omittedBefore + (logs.count - kept.count)
        return (omitted > 0 ? ["… \(omitted) earlier lines omitted"] : []) + kept.reversed()
    }
}

/// Persistent sandboxed JavaScriptCore REPL.
/// Runs on a dedicated per-instance serial queue with NO Node, NO `import`/`require`, NO arbitrary filesystem/network
/// escape, persistent top-level scope bindings across calls, Playwright-style `page`/`locator` APIs, strictly-jailed
/// `./artifacts/` `fs`, FIFO evaluation serialization, bounded output/log buffers, cancellation propagation, and a
/// per-cell execution timeout (120s default).
public final class OhmJSREPL: @unchecked Sendable {
    // MARK: - Types

    private final class EvaluationController: Sendable {
        private enum State {
            case running(CheckedContinuation<JSREPLResult, Error>?)
            /// Over before anyone waited for it.
            case ended(Result<JSREPLResult, Error>)
            case answered
        }

        let token: REPLEvaluationToken
        let dispatcher: AgentToolDispatcher
        let hostTimer: DispatchSourceTimer
        let closeTimeoutSeconds: TimeInterval
        private let state = Mutex(State.running(nil))

        init(
            token: REPLEvaluationToken, dispatcher: AgentToolDispatcher, hostTimer: DispatchSourceTimer,
            closeTimeoutSeconds: TimeInterval
        ) {
            self.token = token
            self.dispatcher = dispatcher
            self.hostTimer = hostTimer
            self.closeTimeoutSeconds = closeTimeoutSeconds
        }

        func attach(_ continuation: CheckedContinuation<JSREPLResult, Error>) {
            let result = state.withLock { state -> Result<JSREPLResult, Error>? in
                guard case .ended(let result) = state else {
                    state = .running(continuation)
                    return nil
                }
                state = .answered
                return result
            }
            if let result { resume(continuation, with: result) }
        }

        func complete(_ result: Result<JSREPLResult, Error>) {
            hostTimer.cancel()
            token.terminateFlag.requestTermination()
            token.revoke()
            let continuation = state.withLock { state -> CheckedContinuation<JSREPLResult, Error>? in
                guard case .running(let continuation) = state else { return nil }
                state = continuation == nil ? .ended(result) : .answered
                return continuation
            }
            if let continuation { resume(continuation, with: result) }
        }

        private func resume(
            _ continuation: CheckedContinuation<JSREPLResult, Error>,
            with result: Result<JSREPLResult, Error>
        ) {
            let leftover = token.settleOwnership()
            guard !leftover.isEmpty else {
                continuation.resume(with: result)
                return
            }
            // Timeouts and cancellations report immediately and then clean up; otherwise wait briefly so tabs are
            // gone on return without letting a stalled closeTab hold the REPL gate open forever.
            let resumeImmediately =
                switch result {
                case .failure(OhmJSREPLError.executionTimedOut), .failure(is CancellationError): true
                default: false
                }
            if resumeImmediately {
                continuation.resume(with: result)
                Task { [dispatcher] in await dispatcher.closeOwnedTabs(leftover) }
                return
            }
            let answered = Mutex(false)
            let finish: @Sendable () -> Void = {
                guard
                    answered.withLock({
                        defer { $0 = true }
                        return !$0
                    })
                else { return }
                continuation.resume(with: result)
            }
            let closeLimit = closeTimeoutSeconds
            let guardTask = Task {
                try? await Task.sleep(for: .seconds(closeLimit))
                finish()
            }
            Task { [dispatcher] in
                await dispatcher.closeOwnedTabs(leftover)
                guardTask.cancel()
                finish()
            }
        }
    }

    // MARK: - Static Variables

    public static let defaultTimeoutSeconds: TimeInterval = 120
    public static let minTimeoutSeconds: TimeInterval = 5
    public static let maxTimeoutSeconds: TimeInterval = 300
    static let maxOutputCharacters = 20_000
    static let maxJailedFileBytes = 16 * 1_024 * 1_024
    private static let terminationMessage = "JavaScript execution terminated."
    private static let semicolon = UInt16(UInt8(ascii: ";"))
    private static let newline = UInt16(UInt8(ascii: "\n"))
    private static let declarationPrefixes = ["function", "async function", "class", "{"]
    private static let regexPrefixKeywords: Set<String> = [
        "return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "throw", "case", "do", "else",
        "yield", "await",
    ]
    private static let controlFlowKeywords: Set<String> = ["if", "while", "for", "with", "switch", "catch"]
    private static let awaitDeclarationKeywords: Set<String> = ["const", "let", "var", "function", "class"]
    private static let awaitMethodPrefixes: Set<String> = ["async", "get", "set", "static"]
    private static let awaitContinuationKeywords: Set<String> = ["in", "instanceof", "of"]
    private static let topLevelDeclaration = try! NSRegularExpression(
        pattern: #"[ \t]*(?:const|let|var)[ \t]+(?=[A-Za-z_$][A-Za-z0-9_$]*[ \t]*=(?!=))"#)

    /// Full `browser_repl` helper documentation returned in error output and `tool_search("repl")`.
    public static let helperDocs = """
        Helpers:
        - `computer(action, opts)`: the `computer` tool, for loops and repeats in Mac apps
        - `batch(actions, tabID?)`: run `browser_act` steps in order
        - `copy(target?, opts?)`: open a disposable hidden copy with sign-ins
        - `evaluate(exprOrQuery, opts?)`: preset `query` or JS (`world: "page"` for globals)
        - `console(opts?)` / `network(opts?)`: read tab logs and requests
        - `inspect(opts?)`: element component, source, styles, bounds, contrast, HTML
        - `transcript(opts?)` / `media(opts?)`: captions and video/audio moment + frame
        - `menu(opts?)` / `tabs.focus(tabID?)`: Ohm commands, downloads, history, saved, or focus tab
        - `spaces(opts?)` / `adblock(opts?)`: list or edit Spaces and Ad Blocker rules
        - `vault.newPassword(account?, tabID?)`: generate, save, and fill a strong password
        """

    /// What a script that called something there isn't is told.
    fileprivate static let names = """
        tabs: get(id), list(), open(url, background), active(), focus(tabID?). A page: locator(css or ref), snapshot(opts?), read(opts?), \
        evaluate(js), click/fill/press/hover/focus(css or ref), goto, reload, goBack, goForward, url(), title(), screenshot(), \
        console(), network(), close(). A locator: click, dblclick, fill, type, press, selectOption, hover, focus, scroll, \
        dragTo, setInputFiles, innerText, textContent. Pages and locators come back at once; await what they do.
        \(helperDocs)
        """

    // MARK: - Variables

    private let queue = DispatchQueue(label: "ohm.jsrepl.serial.\(UUID().uuidString.prefix(8))", qos: .userInitiated)
    private let evaluationGate = EvaluationGate()
    private let box = JSContextBox()
    private let dispatcher: AgentToolDispatcher
    private let timeoutSeconds: TimeInterval
    private let artifactJail: ArtifactJail
    private var activeEvaluationToken: REPLEvaluationToken?
    private let kept = Mutex<Set<UUID>>([])
    private var executionLimitDepth = 0

    /// Every tab a script here opened or used after `keepTabsOnExit`, for the next run to find warm.
    public var keptTabs: Set<UUID> { kept.withLock { $0 } }

    // MARK: - Initializers

    public init(
        dispatcher: AgentToolDispatcher,
        timeoutSeconds: TimeInterval = OhmJSREPL.defaultTimeoutSeconds,
        artifactsDirectory: URL? = nil
    ) {
        self.dispatcher = dispatcher
        self.timeoutSeconds = max(0.05, timeoutSeconds)
        self.artifactJail = ArtifactJail(rootDirectory: artifactsDirectory)
        queue.sync { self.installSandboxAndGlobals() }
    }

    // MARK: - Actions

    public func evaluate(
        _ code: String,
        context policyContext: AgentPolicyContext = AgentPolicyContext(),
        timeoutSeconds overrideTimeout: TimeInterval? = nil
    ) async throws -> JSREPLResult {
        let timeout: TimeInterval =
            if let overrideTimeout, overrideTimeout.isFinite {
                min(max(overrideTimeout, Self.minTimeoutSeconds), Self.maxTimeoutSeconds)
            } else {
                self.timeoutSeconds
            }
        try await evaluationGate.acquire(timeout: timeout)
        defer { evaluationGate.release() }
        try Task.checkCancellation()
        let pollLimit = min(timeout, 0.05)
        let box = self.box
        let terminateFlag = TerminateFlag(deadline: Date().addingTimeInterval(timeout), pollLimit: pollLimit)
        let token = REPLEvaluationToken(policyContext: policyContext, terminateFlag: terminateFlag)
        let hostTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        let controller = EvaluationController(
            token: token, dispatcher: dispatcher, hostTimer: hostTimer, closeTimeoutSeconds: min(timeout, 5))

        hostTimer.schedule(deadline: .now() + timeout)
        hostTimer.setEventHandler {
            if let later = token.deadline(after: timeout), later > Date() {
                terminateFlag.extend(to: later)
                hostTimer.schedule(deadline: .now() + min(1, max(0.01, later.timeIntervalSinceNow)))
                return
            }
            controller.complete(.failure(token.timedOut(after: timeout)))
        }
        hostTimer.resume()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                controller.attach(continuation)
                queue.async {
                    guard !token.isRevoked else {
                        controller.complete(.failure(CancellationError()))
                        return
                    }
                    self.activeEvaluationToken = token
                    let jsCtx = box.context
                    jsCtx.exception = nil
                    let preparedScript = Self.prepareScript(code, in: jsCtx)

                    func takeException() -> String? {
                        guard let exception = jsCtx.exception else { return nil }
                        jsCtx.exception = nil
                        return self.describeException(
                            exception, in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit)
                    }
                    func release() {
                        if self.activeEvaluationToken === token { self.activeEvaluationToken = nil }
                    }
                    func collectIfNeeded(truncated: Bool = false) {
                        if truncated || token.isRevoked || terminateFlag.shouldStop() {
                            JSGarbageCollect(jsCtx.jsGlobalContextRef)
                        }
                    }
                    func fail(_ message: String) {
                        collectIfNeeded()
                        // JSC's own termination, not a script error that merely mentions "terminated".
                        let error =
                            message == Self.terminationMessage ? token.timedOut(after: timeout) : token.failed(message)
                        controller.complete(.failure(error))
                    }
                    func finishCancelled() {
                        jsCtx.exception = nil
                        release()
                        collectIfNeeded()
                        controller.complete(.failure(CancellationError()))
                    }
                    func endedByException() -> Bool {
                        guard let message = takeException() else { return false }
                        release()
                        if token.isRevoked { finishCancelled() } else { fail(message) }
                        return true
                    }
                    func limited<T>(_ work: () -> T) -> T {
                        self.runWithExecutionLimit(in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit, work)
                    }

                    let rawResult = limited { jsCtx.evaluateScript(preparedScript) }
                    if token.isRevoked {
                        finishCancelled()
                        return
                    }
                    if endedByException() { return }

                    let isThenable = limited {
                        rawResult.map {
                            !$0.isUndefined && !$0.isNull && $0.isObject
                                && !($0.objectForKeyedSubscript("then")?.isUndefined ?? true)
                        } ?? false
                    }
                    if endedByException() { return }

                    if let rawResult, isThenable {
                        func settle<T>(_ work: () -> T, _ end: (T) -> Void) {
                            guard !token.isRevoked, self.activeEvaluationToken === token else {
                                jsCtx.exception = nil
                                collectIfNeeded()
                                return
                            }
                            let value = limited(work)
                            let exceptionMessage = takeException()
                            release()
                            guard !token.isRevoked else {
                                collectIfNeeded()
                                return
                            }
                            if let exceptionMessage { fail(exceptionMessage) } else { end(value) }
                        }
                        let onResolve: @convention(block) (JSValue) -> Void = { resolvedValue in
                            settle({ Self.serializeJSValue(resolvedValue, in: jsCtx) }) { serialized in
                                collectIfNeeded(truncated: serialized.truncated)
                                let result = Self.redactedResult(valueJSON: serialized.json, of: token)
                                controller.complete(.success(result))
                            }
                        }
                        let onReject: @convention(block) (JSValue) -> Void = { errValue in
                            settle({ Self.formatException(errValue, in: jsCtx) }) {
                                controller.complete(.failure(token.failed($0)))
                            }
                        }
                        _ = limited {
                            rawResult.invokeMethod(
                                "then",
                                withArguments: [
                                    unsafeBitCast(onResolve, to: AnyObject.self),
                                    unsafeBitCast(onReject, to: AnyObject.self),
                                ])
                        }
                        _ = endedByException()
                    } else {
                        let serialized = limited { Self.serializeJSValue(rawResult, in: jsCtx) }
                        if endedByException() { return }
                        release()
                        collectIfNeeded(truncated: serialized.truncated)
                        guard !token.isRevoked else {
                            controller.complete(.failure(CancellationError()))
                            return
                        }
                        controller.complete(.success(Self.redactedResult(valueJSON: serialized.json, of: token)))
                    }
                }
            }
        } onCancel: {
            controller.complete(.failure(CancellationError()))
        }
    }

    // MARK: - Sandbox Setup

    private func installSandboxAndGlobals() {
        let ctx = box.context
        ctx.evaluateScript(
            """
            globalThis.require = undefined;
            globalThis.process = undefined;
            globalThis.fetch = undefined;
            globalThis.XMLHttpRequest = undefined;
            globalThis.WebSocket = undefined;
            globalThis.Bun = undefined;
            globalThis.Deno = undefined;
            """)

        let logHandler: @convention(block) () -> Void = { [weak self] in
            guard let self else { return }
            let args = JSContext.currentArguments() as? [JSValue] ?? []
            let line = args.map { Self.formatLogValue($0, in: self.box.context) }.joined(separator: " ")
            self.activeEvaluationToken?.log(line)
        }
        let consoleObj = JSValue(newObjectIn: ctx)!
        for method in ["log", "info", "warn", "error"] { Self.setFunction(method, on: consoleObj, logHandler) }
        ctx.setObject(consoleObj, forKeyedSubscript: "console" as NSString)

        let global = ctx.globalObject!
        func bind1(
            _ name: String, on target: JSValue = global,
            _ body: @escaping (OhmJSREPL, JSValue) -> JSValue
        ) {
            let block: @convention(block) (JSValue) -> JSValue = { [weak self] a in
                self.map { body($0, a) } ?? JSValue(undefinedIn: ctx)
            }
            Self.setFunction(name, on: target, block)
        }
        func bind2(
            _ name: String, on target: JSValue = global,
            _ body: @escaping (OhmJSREPL, JSValue, JSValue) -> JSValue
        ) {
            let block: @convention(block) (JSValue, JSValue) -> JSValue = { [weak self] a, b in
                self.map { body($0, a, b) } ?? JSValue(undefinedIn: ctx)
            }
            Self.setFunction(name, on: target, block)
        }

        bind2("__ohmDispatch") { repl, toolVal, argsVal in
            let toolName = toolVal.toString() ?? ""
            var dict = Self.jsDictionary(argsVal)
            // Locator and page helpers resolve names and boxes from the structured refs the model-facing snapshot omits.
            if toolName == "browser_snapshot", dict["includeRefs"] == nil { dict["includeRefs"] = true }
            let argsJSON = OhmJSON.string(dict)
            let usedTab = (dict["tabID"] as? String).flatMap(UUID.init(uuidString:))
            return repl.makeTokenPromise { token in
                let result = await token.track(toolName) { policy in
                    await repl.dispatcher.dispatchFromREPL(
                        AgentToolCall(name: toolName, argumentsJSON: argsJSON), context: policy)
                }
                if let source = result.source { token.note(tab: source) }
                if result.isError { throw OhmJSREPLError.bridgeFailed(result.contentJSON) }
                let opened = toolName == "browser_open" ? Self.openedTabIDs(in: result.contentJSON) : []
                switch token.tabExit {
                case .asScripted: break
                case .close:
                    await repl.dispatcher.closeOwnedTabs(opened.filter { !token.own($0) })
                case .keep:
                    repl.kept.withLock { $0.formUnion(opened.union(usedTab.map { [$0] } ?? [])) }
                }
                return result.contentJSON
            }
        }

        // `withTab` opens and closes through the host, so a script that times out or throws never leaks its tab.
        bind1("__ohmOpenOwnedTab") { repl, urlVal in
            let argsJSON = OhmJSON.string([
                "url": urlVal.toString() ?? "", "background": true, "returnSnapshot": false,
            ])
            return repl.makeTokenPromise { token in
                let result = await token.track("browser_open") { policy in
                    let opened = await repl.dispatcher.dispatch(
                        AgentToolCall(name: "browser_open", argumentsJSON: argsJSON), context: policy)
                    guard !opened.isError, let id = Self.openedTabIDs(in: opened.contentJSON).first else {
                        return opened
                    }
                    if token.tabExit == .keep {
                        _ = repl.kept.withLock { $0.insert(id) }
                        await repl.dispatcher.waitForTabReady(id)
                        return opened
                    }
                    if token.own(id) {
                        await repl.dispatcher.waitForTabReady(id)
                    } else {
                        await repl.dispatcher.closeOwnedTabs([id])
                    }
                    return opened
                }
                guard !result.isError, let id = Self.openedTabIDs(in: result.contentJSON).first else {
                    throw OhmJSREPLError.bridgeFailed(result.contentJSON)
                }
                return OhmJSON.string(["id": id.uuidString])
            }
        }
        bind1("__ohmCloseOwnedTab") { repl, idVal in
            let id = UUID(uuidString: idVal.toString() ?? "")
            let token = repl.activeEvaluationToken
            return repl.makePromise(token: token) {
                if let id, token?.disown(id) == true { await repl.dispatcher.closeOwnedTabs([id]) }
                return "null"
            }
        }
        Self.setFunction(
            "closeTabsOnExit", on: global,
            { [weak self] in self?.activeEvaluationToken?.setTabExit(.close) } as @convention(block) () -> Void)
        Self.setFunction(
            "keepTabsOnExit", on: global,
            { [weak self] in self?.activeEvaluationToken?.setTabExit(.keep) } as @convention(block) () -> Void)
        bind1("__ohmAttachTab") { repl, idVal in
            let idString = idVal.toString() ?? ""
            return repl.makeAttachTabPromise { _ in
                guard let uuid = UUID(uuidString: idString) else {
                    throw OhmJSREPLError.bridgeFailed("Invalid tab UUID: \(idString)")
                }
                return uuid
            }
        }
        Self.setFunction(
            "__ohmAttachActiveTab", on: global,
            { [weak self] () -> JSValue in
                guard let self else { return JSValue(undefinedIn: ctx) }
                return self.makeAttachTabPromise { repl in
                    guard let bridge = repl.dispatcher.bridge, let active = await bridge.activeTabID() else {
                        throw OhmJSREPLError.bridgeFailed("No active browser tab")
                    }
                    return active
                }
            } as @convention(block) () -> JSValue)
        bind1("sleep") { repl, msVal in
            let ms = max(0, min(msVal.toInt32(), 30_000))
            return repl.makePromise(token: repl.activeEvaluationToken) {
                try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                return OhmJSON.string(["sleptMs": Int(ms)])
            }
        }

        ctx.setObject(artifactJail.canonicalRootPath, forKeyedSubscript: "pwd" as NSString)
        let runJailed: (OhmJSREPL, JSValue, Bool, String, (OhmJSREPL, URL) throws -> Any) -> JSValue = {
            repl, pathVal, createRoot, fallbackPath, body in
            let raw = pathVal.isString ? (pathVal.toString() ?? "") : ""
            do {
                let url = try repl.artifactJail.resolveURL(
                    for: raw.isEmpty ? fallbackPath : raw, createRootIfNeeded: createRoot)
                return JSValue(object: try body(repl, url), in: ctx)
            } catch {
                ctx.exception = JSValue(newErrorFromMessage: "fs error: \(error)", in: ctx)
                return JSValue(undefinedIn: ctx)
            }
        }
        let fsObj = JSValue(newObjectIn: ctx)!
        bind2("mkdir", on: fsObj) { repl, pathVal, optsVal in
            let recursive = (Self.jsDictionary(optsVal)["recursive"] as? Bool) ?? true
            return runJailed(repl, pathVal, true, "") { repl, url in
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: recursive)
                return repl.artifactJail.relativePath(for: url)
            }
        }
        bind2("writeFile", on: fsObj) { repl, pathVal, contentVal in
            runJailed(repl, pathVal, true, "") { repl, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data =
                    (Self.jsDictionary(contentVal)["base64"] as? String).flatMap { Data(base64Encoded: $0) }
                    ?? Data((contentVal.toString() ?? "").utf8)
                try data.write(to: url, options: .atomic)
                return ["path": repl.artifactJail.relativePath(for: url), "byteCount": data.count]
            }
        }
        bind2("readFile", on: fsObj) { repl, pathVal, encodingVal in
            let encoding = encodingVal.isString ? (encodingVal.toString()?.lowercased() ?? "utf8") : "utf8"
            return runJailed(repl, pathVal, false, "") { _, url in
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
                guard size <= Self.maxJailedFileBytes else {
                    let mb = Self.maxJailedFileBytes / (1_024 * 1_024)
                    throw OhmJSREPLError.bridgeFailed("File exceeds \(mb) MB REPL limit (\(size) bytes)")
                }
                let data = try Data(contentsOf: url)
                if encoding == "base64" { return data.base64EncodedString() }
                guard let text = String(data: data, encoding: .utf8) else {
                    throw OhmJSREPLError.bridgeFailed("File is not valid UTF-8")
                }
                return text
            }
        }
        bind1("stat", on: fsObj) { repl, pathVal in
            runJailed(repl, pathVal, false, "") { repl, url in
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                let fileType = attrs[.type] as? FileAttributeType
                return [
                    "size": (attrs[.size] as? NSNumber)?.intValue ?? 0,
                    "isFile": fileType == .typeRegular, "isDirectory": fileType == .typeDirectory,
                    "mtimeMs": ((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000.0,
                    "path": repl.artifactJail.relativePath(for: url),
                ]
            }
        }
        bind1("readdir", on: fsObj) { repl, pathVal in
            runJailed(repl, pathVal, false, ".") { _, url in
                try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
            }
        }
        ctx.setObject(fsObj, forKeyedSubscript: "fs" as NSString)
        installPlaywrightWrapperJS(in: ctx)
    }

    private func makeAttachTabPromise(
        _ resolve: @escaping @Sendable (OhmJSREPL) async throws -> UUID
    ) -> JSValue {
        let token = activeEvaluationToken
        return makePromise(token: token) { [weak self] in
            guard let self else { throw OhmJSREPLError.bridgeFailed("Evaluation expired") }
            let uuid = try await resolve(self)
            if let bridge = self.dispatcher.bridge { _ = try await self.dispatcher.readableTab(uuid, bridge: bridge) }
            guard let token,
                await self.dispatcher.setAttachedTabID(
                    uuid, ifAuthorized: { !token.isRevoked && !Task.isCancelled })
            else { throw OhmJSREPLError.bridgeFailed("Evaluation expired") }
            return OhmJSON.string(["attached": uuid.uuidString, "id": uuid.uuidString])
        }
    }

    private func installPlaywrightWrapperJS(in ctx: JSContext) {
        ctx.evaluateScript(
            """
            (() => {
              const str = (v) => String(v ?? '');
              const isObj = (v) => Boolean(v && typeof v === 'object');
              const isBool = (v) => typeof v === 'boolean';
              const toStrs = (v) => Array.isArray(v) ? v.map(String) : [];
              const opt = (o, k, out = k) => o?.[k] ? { [out]: String(o[k]) } : {};
              const scope = (tabID, extra) => ({ ...(tabID ? { tabID } : {}), ...(extra || {}) });
              const tabIDFrom = (v) => typeof v === 'string' ? v : isObj(v) ? (v.id || v.tabID || v.targetId) : undefined;
              const buildSnapshotArgs = (tabID, opts) => {
                const o = isObj(opts) ? opts : {};
                const args = { interactiveOnly: isBool(o.interactiveOnly) ? o.interactiveOnly : (isBool(o.interactive) ? o.interactive : true) };
                if (o.tabID || tabID) args.tabID = o.tabID || tabID;
                if (isBool(o.showHidden)) args.showHidden = o.showHidden;
                if (typeof o.selector === 'string') args.selector = o.selector;
                const ref = typeof o.ref === 'string' ? o.ref : (typeof o.rootRef === 'string' ? o.rootRef : undefined);
                if (ref !== undefined) args.ref = ref;
                if (o.offset !== undefined && o.offset !== null && Number.isFinite(Number(o.offset))) {
                  args.offset = Math.max(0, Math.trunc(Number(o.offset)));
                }
                if (isBool(o.includeRefs)) args.includeRefs = o.includeRefs;
                return args;
              };
              const buildReadArgs = (opts) => {
                const o = isObj(opts) ? opts : {};
                const args = {};
                if (o.offset !== undefined && o.offset !== null && Number.isFinite(Number(o.offset))) {
                  args.offset = Math.max(0, Math.trunc(Number(o.offset)));
                }
                if (o.maxChars !== undefined && o.maxChars !== null && Number.isFinite(Number(o.maxChars))) {
                  args.maxChars = Math.max(1, Math.trunc(Number(o.maxChars)));
                }
                if (o.maxLinks !== undefined && o.maxLinks !== null && Number.isFinite(Number(o.maxLinks))) {
                  args.maxLinks = Math.max(0, Math.trunc(Number(o.maxLinks)));
                }
                if (typeof o.grep === 'string' && o.grep.length > 0) args.grep = o.grep;
                if (isBool(o.hidden)) args.hidden = o.hidden;
                else if (isBool(o.showHidden)) args.hidden = o.showHidden;
                if (isBool(o.fromTop)) args.fromTop = o.fromTop;
                return args;
              };
              const buildFetchArgs = (urls, opts) => {
                const o = isObj(opts) ? opts : {};
                const args = { urls: Array.isArray(urls) ? urls.map(String) : [str(urls)] };
                if (o.maxChars !== undefined && o.maxChars !== null && Number.isFinite(Number(o.maxChars))) {
                  args.maxChars = Math.max(1, Math.trunc(Number(o.maxChars)));
                }
                if (o.maxLinks !== undefined && o.maxLinks !== null && Number.isFinite(Number(o.maxLinks))) {
                  args.maxLinks = Math.max(0, Math.trunc(Number(o.maxLinks)));
                }
                if (o.offset !== undefined && o.offset !== null && Number.isFinite(Number(o.offset))) {
                  args.offset = Math.max(0, Math.trunc(Number(o.offset)));
                }
                if (typeof o.grep === 'string' && o.grep.length > 0) args.grep = o.grep;
                return args;
              };
              const act = async (tabID, ref, action, extra) =>
                __ohmDispatch('browser_act', scope(tabID, { ref: await refAt(tabID, str(ref)), action, ...extra }));
              const text = (value) => ({ text: str(value) });
              const uploadArgs = (content, o) => ({
                text: str(content), ...opt(o, 'fileName'), ...opt(o, 'mimeType'), ...opt(o, 'path'), ...opt(o, 'base64', 'contentBase64')
              });
              const fileArgs = (file) => Array.isArray(file) && file.every((f) => typeof f === 'string')
                ? { paths: file }
                : Array.isArray(file) ? fileArgs(file[0]) : typeof file === 'string' ? { paths: [file] }
                : uploadArgs('', { fileName: file?.name, mimeType: file?.mimeType, base64: file?.buffer });
              const requireKey = (key) => {
                if (key === undefined || key === null || key === '') {
                  throw new Error("press(ref, key) needs the element ref that receives the key, e.g. press('e3', 'Enter')");
                }
                return text(key);
              };
              const STATE_WORDS = new Set(['required', 'invalid', 'checked', 'unchecked', 'mixed', 'disabled', 'busy',
                'readonly', 'selected', 'pressed', 'unpressed', 'current', 'expanded', 'collapsed', 'multiple', 'richtext', 'upload']);
              const entryText = (entry) => {
                if (/^\\s*(#|\\.\\.\\. \\[truncated)/.test(entry)) return '';
                const rest = entry.trim().replace(/^\\[[^\\]]*\\]\\s*/, '').replace(/^\\S+\\s*/, '');
                const named = /^"((?:\\\\.|[^"\\\\])*)"/.exec(rest) || /(?:^|\\s)value="((?:\\\\.|[^"\\\\])*)"/.exec(rest);
                if (named) return named[1].replace(/\\\\"/g, '"');
                return rest.replace(/\\S+=("(?:\\\\.|[^"\\\\])*"|\\S*)/g, ' ')
                  .split(/\\s+/).filter((w) => w && !STATE_WORDS.has(w)).join(' ');
              };
              const treeText = (tree) => {
                const entries = [''], lines = new Set(), code = /\\n *(?:\\d+|\\?)\\| ([^\\n]*)/y;
                let quoted = false;
                for (let i = 0; i < tree.length; i++) {
                  const c = tree[i];
                  code.lastIndex = i;
                  const line = quoted ? null : code.exec(tree);
                  if (line) {
                    if (!lines.has(entries.length - 1)) entries.pop();
                    lines.add(entries.push(line[1]) - 1);
                    i = code.lastIndex - 1;
                    continue;
                  }
                  if (c === '\\n' && !quoted) { entries.push(''); continue; }
                  if (c === '\\\\' && quoted) { entries[entries.length - 1] += c + (tree[++i] ?? ''); continue; }
                  if (c === '"') quoted = !quoted;
                  entries[entries.length - 1] += c;
                }
                return entries.map((e, i) => lines.has(i) ? e : entryText(e)).filter((e, i) => e || lines.has(i)).join('\\n');
              };
              const at = (ref) => /^(g\\d+-)?(f\\d+-?)?[ep]\\d+$/.test(ref) ? { ref } : { selector: ref };
              const refText = async (tabID, ref) =>
                treeText(str((await __ohmDispatch('browser_snapshot', scope(tabID, { ...at(ref), interactiveOnly: false })))?.tree));
              const refAt = async (tabID, ref) => {
                if (at(ref).ref) return ref;
                if (!ref.trim()) throw new Error("Name what to act on: a ref from page.snapshot(), such as 'e3', or a CSS selector.");
                const snap = await __ohmDispatch('browser_snapshot', scope(tabID, { selector: ref, interactiveOnly: false, includeRefs: true }));
                if (!snap?.refs?.length) throw new Error(`"${ref}" matches nothing shown. page.snapshot() lists what is there with refs.`);
                return snap.refs[0].raw;
              };
              const makeLocator = (tabID, ref) => ({
                ref,
                click: (opts) => act(tabID, ref, opts?.button === 'right' ? 'rightclick' : 'click'),
                dblclick: () => act(tabID, ref, 'doubleclick'),
                dragTo: async (target) => act(tabID, await refAt(tabID, ref), 'drag', { toRef: String(target?.ref ?? target) }),
                fill: (value) => act(tabID, ref, 'fill', text(value)), type: (value) => act(tabID, ref, 'type', text(value)),
                press: (key) => act(tabID, ref, 'press', requireKey(key)),
                selectOption: (value) => act(tabID, ref, 'select', text(value)),
                hover: () => act(tabID, ref, 'hover'), focus: () => act(tabID, ref, 'focus'),
                scroll: (direction) => act(tabID, ref, 'scroll', text(direction ?? 'down')),
                upload: (content, opts) => act(tabID, ref, 'upload', uploadArgs(content, opts)),
                setInputFiles: (file) => act(tabID, ref, 'upload', fileArgs(file)),
                textContent: () => refText(tabID, ref), innerText: () => refText(tabID, ref)
              });
              const __ohmHostSleep = globalThis.sleep;
              let __ohmTimerSeq = 0;
              const __ohmActiveTimers = new Set();
              globalThis.setTimeout = (fn, ms = 0, ...args) => {
                const id = ++__ohmTimerSeq;
                __ohmActiveTimers.add(id);
                const target = Date.now() + Math.max(0, Number(ms) || 0);
                (async () => {
                  try {
                    while (__ohmActiveTimers.has(id)) {
                      const remaining = target - Date.now();
                      if (remaining <= 0) break;
                      await __ohmHostSleep(Math.min(remaining, 30000));
                    }
                    if (__ohmActiveTimers.delete(id) && typeof fn === 'function') fn(...args);
                  } catch {
                    __ohmActiveTimers.delete(id);
                  }
                })();
                return id;
              };
              globalThis.clearTimeout = (id) => { __ohmActiveTimers.delete(id); };
              const screenshotArgs = (opts) => {
                if (typeof opts === 'boolean') return { annotated: opts };
                const args = { annotated: Boolean(opts?.annotated) };
                for (const key of ['fullPage', 'ref', 'selector', 'part', 'format', 'width', 'colorScheme', 'show']) {
                  if (opts?.[key] != null) args[key] = opts[key];
                }
                return args;
              };
              const makePage = (tabID, metadata) => {
                const id = tabID ?? metadata?.id ?? null;
                const call = (tool, extra) => __ohmDispatch(tool, scope(tabID, extra));
                const nav = (action, extra) => call('browser_navigate', { action, ...extra });
                const evaluateFn = async (expression, arg, options) => {
                  const opts = options ?? (arg?.world === 'page' ? arg : undefined);
                  const passed = arg === undefined || arg === opts ? '' : JSON.stringify(arg);
                  const source = typeof expression === 'function' ? `(${expression.toString()})(${passed})` : str(expression);
                  const out = (await call('browser_evaluate', { expression: source, ...(opts?.world === 'page' ? { world: 'page' } : {}) }))?.result;
                  if (typeof out !== 'string') return out;
                  try { return JSON.parse(out); } catch { return out; }
                };
                return {
                  __isOhmPage: true, ...(isObj(metadata) ? metadata : {}), id, tabID: id, targetId: id,
                  url: async () => (await call('browser_evaluate', { query: 'url' }))?.result ?? '',
                  title: async () => (await call('browser_evaluate', { query: 'title' }))?.result ?? '',
                  evaluate: evaluateFn, eval: evaluateFn,
                  text: async () => {
                    const read = await call('browser_read');
                    const body = (Array.isArray(read?.paragraphs) ? read.paragraphs : []).join('\\n\\n');
                    return body || ((await call('browser_evaluate', { query: 'visible_text' }))?.result ?? '');
                  },
                  waitForTimeout: (ms) => sleep(ms),
                  console: (opts) => call('browser_console', opts), network: (opts) => call('browser_network', opts),
                  snapshot: (opts) => __ohmDispatch('browser_snapshot', buildSnapshotArgs(tabID, opts)),
                  read: (opts) => call('browser_read', buildReadArgs(opts)),
                  screenshot: (opts) => call('browser_screenshot', screenshotArgs(opts)),
                  annotatedScreenshot: () => call('browser_screenshot', { annotated: true }),
                  goto: (url) => nav('goto', { url: str(url) }), goBack: () => nav('back'), goForward: () => nav('forward'),
                  reload: (opts) => nav('reload', opt(opts, 'engine')), close: () => call('browser_close'),
                  locator: (ref) => makeLocator(tabID, str(ref)),
                  click: (ref) => act(tabID, ref, 'click'), fill: (ref, value) => act(tabID, ref, 'fill', text(value)),
                  press: (ref, key) => act(tabID, ref, 'press', requireKey(key)), hover: (ref) => act(tabID, ref, 'hover'),
                  focus: (ref) => act(tabID, ref, 'focus')
                };
              };
              const accountArgs = (account, tabID) => ({ ...opt({ account }, 'account'), ...opt({ tabID }, 'tabID') });
              const ownedPage = (tabID) => makePage(tabID);
              const needsFunction = (name, fn) => {
                if (typeof fn !== 'function') throw new TypeError(`${name} needs a function, e.g. ${name}(…, (p) => p.title())`);
              };
              Object.assign(globalThis, {
                listBrowserTabs: async () => { const list = await __ohmDispatch('browser_tabs', {}); return Array.isArray(list) ? list.map((t) => ({ ...t, targetId: t.id, url: t.urlString })) : []; },
                attachBrowserTab: async (targetId) => makePage((await __ohmAttachTab(str(targetId)))?.id || str(targetId)),
                attachActiveBrowserTab: async () => makePage((await __ohmAttachActiveTab())?.id),
                getTabByTargetId: async (targetId) => {
                  const idStr = str(targetId);
                  const found = (await globalThis.listBrowserTabs()).find((t) => t.id === idStr || t.targetId === idStr);
                  return found ? makePage(found.id, found) : null;
                },
                openTab: async (url, background) => {
                  const tab = await __ohmDispatch('browser_open', { url: str(url), background: background !== false });
                  return makePage(tab?.id, tab);
                },
                openBackgroundTab: (url) => globalThis.openTab(url, true),
                login: (args, tabID) => __ohmDispatch('browser_login', { ...(args || {}), ...(tabID ? { tabID } : {}) }),
                vault: { newPassword: (account, tabID) => __ohmDispatch('vault_new_password', accountArgs(account, tabID)) },
                withTab: async (url, fn) => {
                  needsFunction('withTab', fn);
                  const open = tabIDFrom(url);
                  if (/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(open ?? '')) return fn(ownedPage(open));
                  const { id } = await __ohmOpenOwnedTab(str(url));
                  try { return await fn(ownedPage(id)); } finally { await __ohmCloseOwnedTab(id); }
                },
                withTabs: async (urls, fn) => {
                  needsFunction('withTabs', fn);
                  const list = toStrs(urls), results = new Array(list.length);
                  let next = 0;
                  const worker = async () => {
                    while (next < list.length) {
                      const i = next++;
                      try { results[i] = await globalThis.withTab(list[i], (p) => fn(p, list[i], i)); }
                      catch (e) {
                        const error = str(e?.message ?? e);
                        if (error === 'Evaluation expired') throw e;
                        results[i] = { url: list[i], error };
                      }
                    }
                  };
                  await Promise.all(Array.from({ length: Math.min(4, list.length) }, worker));
                  return results;
                },
                openAll: (urls, opts) => {
                  const o = isObj(opts) ? opts : {};
                  const args = { urls: toStrs(urls) };
                  if (o.returnRead !== undefined) args.returnRead = Boolean(o.returnRead);
                  if (o.returnSnapshot !== undefined) args.returnSnapshot = Boolean(o.returnSnapshot);
                  return __ohmDispatch('browser_open', args);
                },
                fetchAll: (urls, opts) => __ohmDispatch('browser_fetch', buildFetchArgs(urls, opts)),
                readAll: (tabIDs, opts) => __ohmDispatch('browser_read', {
                  ...buildReadArgs(opts),
                  tabIDs: Array.isArray(tabIDs) ? tabIDs.map(tabIDFrom).filter(Boolean) : []
                }),
                closeTab: (tabOrID) => __ohmDispatch('browser_close', { tabID: tabIDFrom(tabOrID) || '' }),
                snapshot: (pageOrOpts, maybeOpts) => {
                  const isPage = isObj(pageOrOpts) &&
                    (pageOrOpts.__isOhmPage || typeof pageOrOpts.tabID === 'string' || typeof pageOrOpts.id === 'string');
                  const tid = (isPage || typeof pageOrOpts === 'string') ? tabIDFrom(pageOrOpts) : undefined;
                  return __ohmDispatch('browser_snapshot', buildSnapshotArgs(tid, tid ? maybeOpts : pageOrOpts));
                },
                annotatedScreenshot: (pageOrID) => __ohmDispatch('browser_screenshot', scope(tabIDFrom(pageOrID), { annotated: true })),
                click: (ref) => act(undefined, ref, 'click'), type: (ref, value) => act(undefined, ref, 'type', text(value)),
                fill: (ref, value) => act(undefined, ref, 'fill', text(value)), press: (ref, key) => act(undefined, ref, 'press', requireKey(key)),
                select: (ref, value) => act(undefined, ref, 'select', text(value)), hover: (ref) => act(undefined, ref, 'hover'),
                focus: (ref) => act(undefined, ref, 'focus'), scroll: (ref, dir) => act(undefined, ref, 'scroll', text(dir ?? 'down')),
                upload: (ref, name, content) => act(undefined, ref, 'upload', uploadArgs(content ?? 'Sample content', { fileName: name ?? 'document.txt' })),
                setInputFiles: (ref, file) => act(undefined, ref, 'upload', fileArgs(file)),
                batch: (actions, tabID) => __ohmDispatch('browser_batch', { ...(tabID ? { tabID: tabIDFrom(tabID) } : {}), actions: Array.isArray(actions) ? actions : [] }),
                copy: (target, opts) => {
                  const args = isObj(target) && !target.id && !target.tabID ? { ...target } : { ...(isObj(opts) ? opts : {}) };
                  if (typeof target === 'string') args[/^[0-9a-f]{8}-/i.test(target) ? 'tabID' : 'url'] = target;
                  else if (isObj(target) && (target.tabID || target.id)) args.tabID = tabIDFrom(target);
                  return __ohmDispatch('browser_copy', args);
                },
                evaluate: (exprOrQuery, opts) => {
                  const isQuery = isObj(opts) && opts.query;
                  const args = typeof exprOrQuery === 'object' ? exprOrQuery : { [isQuery ? 'query' : 'expression']: str(exprOrQuery), ...(isObj(opts) ? opts : {}) };
                  return __ohmDispatch('browser_evaluate', args);
                },
                console: Object.assign((opts) => __ohmDispatch('browser_console', isObj(opts) ? opts : {}), console),
                network: (opts) => __ohmDispatch('browser_network', isObj(opts) ? opts : {}),
                inspect: (opts) => __ohmDispatch('browser_inspect', isObj(opts) ? opts : {}),
                transcript: (opts) => __ohmDispatch('browser_transcript', isObj(opts) ? opts : {}),
                media: (opts) => __ohmDispatch('browser_media', isObj(opts) ? opts : {}),
                menu: (opts) => __ohmDispatch('browser_menu', typeof opts === 'string' ? { do: opts } : (isObj(opts) ? opts : {})),
                spaces: (opts) => __ohmDispatch('browser_spaces', isObj(opts) ? opts : {}),
                adblock: (opts) => __ohmDispatch('browser_adblock', typeof opts === 'string' ? { action: opts } : (isObj(opts) ? opts : {})),
                navigate: (url) => __ohmDispatch('browser_navigate', { action: 'goto', url: str(url) }),
                read: (opts) => __ohmDispatch('browser_read', buildReadArgs(opts)), screenshot: (opts) => __ohmDispatch('browser_screenshot', screenshotArgs(opts)),
                computer: (action, opts) => __ohmDispatch('computer', { nodes: true, ...(opts || {}), action: str(action) }),
                memorySearch: (query, limit) => __ohmDispatch('memory', { action: 'search', query: str(query), limit: limit === undefined ? 10 : Number(limit) })
              });
              // Live `page`/`tabs` getters; a top-level `const page = …` / `const tabs = …` replaces the getter.
              const liveGlobal = (name, get) => Object.defineProperty(globalThis, name, {
                configurable: true, enumerable: true, get,
                set: (value) => Object.defineProperty(globalThis, name, { value, writable: true, configurable: true, enumerable: true })
              });
              liveGlobal('page', () => makePage(null));
              liveGlobal('tabs', () => {
                const list = globalThis.listBrowserTabs;
                const get = (id) => {
                  const tid = tabIDFrom(id);
                  if (!tid) throw new Error('tabs.get needs a tab ID. await tabs.list() has each tab with its id.');
                  return makePage(tid);
                };
                const focusTab = (tabOrID) => __ohmDispatch('browser_focus', tabOrID ? { tabID: tabIDFrom(tabOrID) } : {});
                return Object.defineProperty({ list, get, open: globalThis.openTab, active: globalThis.attachActiveBrowserTab, focus: focusTab },
                  'then', { value: (...then) => list().then(...then) });
              });
            })();
            """)
    }

    // MARK: - Helpers

    private func describeException(
        _ exception: JSValue, in jsCtx: JSContext, terminateFlag: TerminateFlag, pollLimit: Double
    ) -> String {
        let raw = runWithExecutionLimit(in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit) {
            Self.formatException(exception, in: jsCtx)
        }
        guard jsCtx.exception != nil else { return raw }
        jsCtx.exception = nil
        return terminateFlag.shouldStop() ? Self.terminationMessage : "Unknown JS exception"
    }

    private static func formatException(_ exception: JSValue, in _: JSContext) -> String {
        let name = exception.isObject ? exception.objectForKeyedSubscript("name")?.toString() : nil
        let msg = exception.isObject ? exception.objectForKeyedSubscript("message")?.toString() : nil
        let line = exception.isObject ? exception.objectForKeyedSubscript("line")?.toInt32() : nil
        let raw = (msg?.isEmpty == false ? msg! : nil) ?? exception.toString() ?? "Unknown JS exception"
        let prefix =
            msg?.isEmpty == false ? (name.flatMap { $0.isEmpty ? nil : "\($0): " } ?? "") : ""
        let base = prefix + compactErrorMessage(raw)
        let withLine =
            (raw.count > 240 || name == "TypeError") && (line ?? 0) > 0 && !base.contains("(line ")
            ? "\(base) (line \(line!))" : base
        return SecretRedactor.redact(withLine)
    }

    /// Prevents JSC from echoing a multi-hundred-byte user script body inside TypeError messages.
    private static func compactErrorMessage(_ message: String) -> String {
        let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > 240 else { return normalized }
        if normalized.contains("is not a function") {
            let suffix = normalized.components(separatedBy: " is not a function").last ?? ""
            return "Expression is not a function" + (suffix.isEmpty ? "" : suffix.prefix(80))
        }
        if let newline = normalized.firstIndex(of: "\n") {
            let firstLine = normalized[..<newline].trimmingCharacters(in: .whitespacesAndNewlines)
            if !firstLine.isEmpty && firstLine.count <= 240 { return firstLine }
        }
        return String(normalized.prefix(240)) + "…"
    }

    private func runWithExecutionLimit<T>(
        in jsCtx: JSContext, terminateFlag: TerminateFlag, pollLimit: Double, _ work: () -> T
    ) -> T {
        let isOutermost = executionLimitDepth == 0
        executionLimitDepth += 1
        defer { executionLimitDepth -= 1 }
        guard isOutermost else { return work() }
        let groupRef = JSContextGetGroup(jsCtx.jsGlobalContextRef)
        return withExtendedLifetime(terminateFlag) {
            jscSetExecutionTimeLimit?(
                groupRef, pollLimit, jscTerminateCallback, Unmanaged.passUnretained(terminateFlag).toOpaque())
            defer { jscClearExecutionTimeLimit?(groupRef) }
            return work()
        }
    }

    private static func setFunction(_ name: String, on target: JSValue, _ block: Any) {
        target.setObject(block as AnyObject, forKeyedSubscript: name as NSString)
    }

    private static func jsDictionary(_ value: JSValue) -> [String: Any] {
        (value.isObject && !value.isNull && !value.isUndefined) ? (value.toDictionary() as? [String: Any] ?? [:]) : [:]
    }

    private func makeTokenPromise(
        _ operation: @escaping @Sendable (REPLEvaluationToken) async throws -> String
    ) -> JSValue {
        let token = activeEvaluationToken
        return makePromise(token: token) {
            guard let token, !token.isRevoked else { throw OhmJSREPLError.bridgeFailed("Evaluation expired") }
            return try await operation(token)
        }
    }

    private func makePromise(
        token: REPLEvaluationToken?,
        operation: @escaping @Sendable () async throws -> String
    ) -> JSValue {
        let ctx = box.context
        return JSValue(newPromiseIn: ctx) { [weak self] resolve, reject in
            let resolveBox = UncheckedJSValueBox(resolve)
            let rejectBox = UncheckedJSValueBox(reject)
            func expire() {
                let err = JSValue(newErrorFromMessage: "Evaluation expired", in: ctx)
                rejectBox.value?.call(withArguments: [err as Any])
            }
            guard let token, !token.isRevoked else {
                expire()
                return
            }
            let launched = token.launchChildTask { [weak self] in
                do {
                    guard !Task.isCancelled, !token.isRevoked else {
                        throw OhmJSREPLError.bridgeFailed("Evaluation expired")
                    }
                    let jsonString = try await operation()
                    guard !Task.isCancelled, !token.isRevoked else {
                        throw OhmJSREPLError.bridgeFailed("Evaluation expired")
                    }
                    self?.answer(resolveBox, for: token) { Self.parseJSONIntoJSValue(jsonString, in: ctx) }
                } catch {
                    let msg = (token.isRevoked || Task.isCancelled) ? "Evaluation expired" : "\(error)"
                    self?.answer(rejectBox, for: token) { JSValue(newErrorFromMessage: msg, in: ctx) }
                }
            }
            if !launched { expire() }
        }
    }

    /// Calls `function`, which settles a promise, with the value `make` gives, while its evaluation still runs.
    private func answer(
        _ function: UncheckedJSValueBox, for token: REPLEvaluationToken, _ make: @escaping @Sendable () -> JSValue?
    ) {
        queue.async { [weak self] in
            guard let self, !token.isRevoked, !token.terminateFlag.shouldStop(), self.activeEvaluationToken === token
            else { return }
            let ctx = self.box.context
            self.runWithExecutionLimit(
                in: ctx, terminateFlag: token.terminateFlag, pollLimit: token.terminateFlag.pollLimit
            ) {
                _ = function.value?.call(withArguments: [make() as Any])
            }
            guard ctx.exception != nil else { return }
            ctx.exception = nil
            guard token.isRevoked || token.terminateFlag.shouldStop(), self.activeEvaluationToken === token else {
                return
            }
            self.activeEvaluationToken = nil
            JSGarbageCollect(ctx.jsGlobalContextRef)
        }
    }

    /// Top-level `const/let/var name =` become `globalThis` assignments so bindings persist and re-running a
    /// snippet doesn't redeclare them. A plain script then runs as-is (its completion value is the result);
    /// one with top-level `await` (including `await (async () => ...)()` which JSC otherwise parses as a call to
    /// a variable named `await`) or `return` runs in an async function that returns its trailing expression.
    static func prepareScript(_ raw: String, in ctx: JSContext) -> String {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "undefined" }
        let body = hoistTopLevelDeclarations(raw)
        let bodyIsValid = hasValidSyntax(body, in: ctx)
        if bodyIsValid && !hasTopLevelAwait(raw) { return body }

        var core = body.trimmingCharacters(in: .whitespacesAndNewlines)
        while core.hasSuffix(";") { core = core.dropLast().trimmingCharacters(in: .whitespacesAndNewlines) }
        let units = Array(core.utf16)
        let breaks = topLevelBreaks(units)
        // Try the longest trailing expression first: the whole body, then after the last `;`, then the last line.
        let splits =
            [-1]
            + Set([breaks.last { units[$0] == semicolon }, breaks.last { units[$0] == newline }].compactMap { $0 })
            .sorted()
        let returning = splits.compactMap { split -> String? in
            let head = String(decoding: units[..<(split + 1)], as: UTF16.self)
            let tail = String(decoding: units[(split + 1)...], as: UTF16.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tail.isEmpty, !declarationPrefixes.contains(where: { tail.hasPrefix($0) }) else { return nil }
            return "\(head)\nreturn (\(tail)\n);"
        }
        let wrapped = (returning + [body]).map { "(async () => {\n\($0)\n})()" }
        if let valid = wrapped.first(where: { hasValidSyntax($0, in: ctx) }) { return valid }
        return bodyIsValid ? body : wrapped[wrapped.count - 1]
    }

    private enum JSScope {
        case body(depth: Int)
        case arrowExpression(depth: Int, hasToken: Bool)
    }

    /// Detects top-level `await` forms that are still syntactically valid in non-async script mode because JS parses
    /// `await` as an identifier there (such as `await (async () => {})()`, `await (expr)`, `` await `tpl` ``,
    /// `await [expr]`, or `await +expr`).
    static func hasTopLevelAwait(_ code: String) -> Bool {
        let s = Array(code.utf16)
        let dot = UInt16(UInt8(ascii: "."))
        let lparen = UInt16(UInt8(ascii: "("))
        let rparen = UInt16(UInt8(ascii: ")"))
        let lbrace = UInt16(UInt8(ascii: "{"))
        let rbrace = UInt16(UInt8(ascii: "}"))
        let lbracket = UInt16(UInt8(ascii: "["))
        let rbracket = UInt16(UInt8(ascii: "]"))
        let comma = UInt16(UInt8(ascii: ","))
        let equal = UInt16(UInt8(ascii: "="))
        let gt = UInt16(UInt8(ascii: ">"))
        let plus = UInt16(UInt8(ascii: "+"))
        let minus = UInt16(UInt8(ascii: "-"))
        let star = UInt16(UInt8(ascii: "*"))
        let slash = UInt16(UInt8(ascii: "/"))
        let singleQuote = UInt16(UInt8(ascii: "'"))
        let doubleQuote = UInt16(UInt8(ascii: "\""))
        let backtick = UInt16(UInt8(ascii: "`"))

        var i = 0
        var depth = 0
        var templateBraceDepths: [Int] = []
        var parenPrevWords: [String?] = []
        var scopes: [JSScope] = []
        var inFunctionHeaderDepth: Int?
        var pendingClassBodyDepth: Int?
        var pendingMethodBraceDepth: Int?
        var prevWord: String?
        var prevChar: UInt16 = 0
        var prevEndsExpression = false
        var previousIndex: Int?

        func markArrowToken() {
            if case .arrowExpression(let arrowDepth, false) = scopes.last, depth == arrowDepth {
                scopes[scopes.count - 1] = .arrowExpression(depth: arrowDepth, hasToken: true)
            }
        }

        while i < s.count {
            let trivia = skipTrivia(in: s, from: i)
            i = trivia.index
            guard i < s.count else { break }

            if trivia.sawNewline,
                case .arrowExpression(let arrowDepth, true) = scopes.last,
                depth == arrowDepth, prevEndsExpression,
                !continuesExpression(startingAt: i, in: s)
            {
                scopes.removeLast()
            }

            let ch = s[i]
            let next = i + 1 < s.count ? s[i + 1] : 0

            if ch == singleQuote || ch == doubleQuote {
                markArrowToken()
                pendingMethodBraceDepth = nil
                i = skipQuotedString(in: s, from: i)
                prevWord = nil
                prevChar = ch
                prevEndsExpression = true
                previousIndex = min(i - 1, s.count - 1)
                continue
            }

            if ch == backtick {
                markArrowToken()
                pendingMethodBraceDepth = nil
                let chunk = skipTemplateChunk(in: s, from: i + 1)
                i = chunk.index
                if chunk.openedExpression {
                    depth += 1
                    templateBraceDepths.append(depth)
                    prevWord = nil
                    prevChar = lbrace
                    prevEndsExpression = false
                } else {
                    prevWord = nil
                    prevChar = backtick
                    prevEndsExpression = true
                }
                previousIndex = min(max(i - 1, 0), s.count - 1)
                continue
            }

            if ch == slash && slashStartsRegex(s, previous: previousIndex) {
                markArrowToken()
                pendingMethodBraceDepth = nil
                i = skipRegexLiteral(in: s, from: i)
                prevWord = nil
                prevChar = slash
                prevEndsExpression = true
                previousIndex = min(i - 1, s.count - 1)
                continue
            }

            if isIdentifierStart(ch) {
                let start = i
                i += 1
                while i < s.count, isIdentifierPart(s[i]) { i += 1 }
                let word = String(decoding: s[start..<i], as: UTF16.self)

                if scopes.isEmpty && inFunctionHeaderDepth == nil && prevChar != dot {
                    if word == "await" {
                        if let prev = prevWord, awaitDeclarationKeywords.contains(prev) { return false }
                        let isMethodShorthand =
                            prevChar == lbrace || prevChar == comma || prevChar == star
                            || prevWord.map { awaitMethodPrefixes.contains($0) } == true
                        if isTopLevelAwaitOperand(in: s, after: i, checkMethodShorthand: isMethodShorthand) {
                            return true
                        }
                    } else if word == "function" {
                        inFunctionHeaderDepth = depth
                    } else if word == "class" {
                        pendingClassBodyDepth = depth
                    }
                }

                markArrowToken()
                pendingMethodBraceDepth = nil
                prevWord = word
                prevChar = s[i - 1]
                prevEndsExpression = !awaitDeclarationKeywords.contains(word) && word != "return" && word != "await"
                previousIndex = i - 1
                continue
            }

            if ch == equal && next == gt {
                pendingMethodBraceDepth = nil
                scopes.append(.arrowExpression(depth: depth, hasToken: false))
                prevWord = nil
                prevChar = gt
                prevEndsExpression = false
                previousIndex = i + 1
                i += 2
                continue
            }

            if ch == lparen {
                markArrowToken()
                pendingMethodBraceDepth = nil
                parenPrevWords.append(prevWord)
                depth += 1
                prevWord = nil
                prevChar = lparen
                prevEndsExpression = false
                previousIndex = i
                i += 1
                continue
            }

            if ch == rparen {
                depth = max(0, depth - 1)
                let openerWord = parenPrevWords.popLast() ?? nil
                while case .arrowExpression(let arrowDepth, _) = scopes.last, depth < arrowDepth {
                    scopes.removeLast()
                }
                if let openerWord, !controlFlowKeywords.contains(openerWord) {
                    pendingMethodBraceDepth = depth
                } else {
                    pendingMethodBraceDepth = nil
                }
                prevWord = nil
                prevChar = rparen
                prevEndsExpression = true
                previousIndex = i
                i += 1
                continue
            }

            if ch == lbrace {
                var pushedBody = false
                if case .arrowExpression(let arrowDepth, false) = scopes.last, depth == arrowDepth {
                    scopes[scopes.count - 1] = .body(depth: depth + 1)
                    pushedBody = true
                } else if inFunctionHeaderDepth == depth {
                    inFunctionHeaderDepth = nil
                    scopes.append(.body(depth: depth + 1))
                    pushedBody = true
                } else if pendingClassBodyDepth == depth {
                    pendingClassBodyDepth = nil
                    scopes.append(.body(depth: depth + 1))
                    pushedBody = true
                } else if pendingMethodBraceDepth == depth && !trivia.sawNewline {
                    scopes.append(.body(depth: depth + 1))
                    pushedBody = true
                }
                if !pushedBody { markArrowToken() }
                pendingMethodBraceDepth = nil
                depth += 1
                prevWord = nil
                prevChar = lbrace
                prevEndsExpression = false
                previousIndex = i
                i += 1
                continue
            }

            if ch == rbrace {
                if templateBraceDepths.last == depth {
                    templateBraceDepths.removeLast()
                    let chunk = skipTemplateChunk(in: s, from: i + 1)
                    i = chunk.index
                    if chunk.openedExpression {
                        templateBraceDepths.append(depth)
                        prevWord = nil
                        prevChar = lbrace
                        prevEndsExpression = false
                    } else {
                        depth = max(0, depth - 1)
                        prevWord = nil
                        prevChar = backtick
                        prevEndsExpression = true
                    }
                    previousIndex = min(max(i - 1, 0), s.count - 1)
                    continue
                }
                let closedDepth = depth
                depth = max(0, depth - 1)
                popping: while let last = scopes.last {
                    switch last {
                    case .body(let bodyDepth) where bodyDepth == closedDepth:
                        scopes.removeLast()
                    case .arrowExpression(let arrowDepth, _) where depth < arrowDepth:
                        scopes.removeLast()
                    default:
                        break popping
                    }
                }
                pendingMethodBraceDepth = nil
                prevWord = nil
                prevChar = rbrace
                prevEndsExpression = true
                previousIndex = i
                i += 1
                continue
            }

            if ch == lbracket {
                markArrowToken()
                pendingMethodBraceDepth = nil
                depth += 1
                prevWord = nil
                prevChar = lbracket
                prevEndsExpression = false
                previousIndex = i
                i += 1
                continue
            }

            if ch == rbracket {
                depth = max(0, depth - 1)
                while case .arrowExpression(let arrowDepth, _) = scopes.last, depth < arrowDepth {
                    scopes.removeLast()
                }
                pendingMethodBraceDepth = nil
                prevWord = nil
                prevChar = rbracket
                prevEndsExpression = true
                previousIndex = i
                i += 1
                continue
            }

            if ch == semicolon || ch == comma {
                if case .arrowExpression(let arrowDepth, _) = scopes.last, depth == arrowDepth {
                    scopes.removeLast()
                }
                pendingMethodBraceDepth = nil
                prevWord = nil
                prevChar = ch
                prevEndsExpression = false
                previousIndex = i
                i += 1
                continue
            }

            markArrowToken()
            pendingMethodBraceDepth = nil
            prevWord = nil
            prevChar = ch
            prevEndsExpression = ch >= UInt16(UInt8(ascii: "0")) && ch <= UInt16(UInt8(ascii: "9"))
            if ch == plus || ch == minus {
                if next == ch {
                    prevEndsExpression = true
                    previousIndex = i + 1
                    i += 2
                    continue
                }
            }
            previousIndex = i
            i += 1
        }
        return false
    }

    private static func isTopLevelAwaitOperand(in s: [UInt16], after index: Int, checkMethodShorthand: Bool) -> Bool {
        let j = skipTrivia(in: s, from: index).index
        guard j < s.count else { return false }
        let next = s[j]
        let after = j + 1 < s.count ? s[j + 1] : 0
        switch next {
        case UInt16(UInt8(ascii: "(")):
            if checkMethodShorthand, let close = matchClosingParen(in: s, from: j) {
                let afterParen = skipTrivia(in: s, from: close + 1).index
                if afterParen < s.count, s[afterParen] == UInt16(UInt8(ascii: "{")) { return false }
            }
            return true
        case UInt16(UInt8(ascii: "[")), UInt16(UInt8(ascii: "`")):
            return true
        case UInt16(UInt8(ascii: "+")), UInt16(UInt8(ascii: "-")):
            return after != next && after != UInt16(UInt8(ascii: "="))
        default:
            return false
        }
    }

    private static func skipTrivia(in s: [UInt16], from start: Int) -> (index: Int, sawNewline: Bool) {
        let slash = UInt16(UInt8(ascii: "/"))
        let star = UInt16(UInt8(ascii: "*"))
        let space = UInt16(UInt8(ascii: " "))
        let tab = UInt16(UInt8(ascii: "\t"))
        let cr = UInt16(UInt8(ascii: "\r"))
        var i = start
        var sawNewline = false
        while i < s.count {
            let ch = s[i]
            let next = i + 1 < s.count ? s[i + 1] : 0
            if ch == space || ch == tab {
                i += 1
            } else if ch == newline || ch == cr {
                sawNewline = true
                i += 1
            } else if ch == slash && next == slash {
                i += 2
                while i < s.count, s[i] != newline && s[i] != cr { i += 1 }
            } else if ch == slash && next == star {
                i += 2
                while i + 1 < s.count, !(s[i] == star && s[i + 1] == slash) {
                    if s[i] == newline || s[i] == cr { sawNewline = true }
                    i += 1
                }
                i = min(i + 2, s.count)
            } else {
                break
            }
        }
        return (i, sawNewline)
    }

    private static func skipQuotedString(in s: [UInt16], from quoteIndex: Int) -> Int {
        let quote = s[quoteIndex]
        let bs = UInt16(UInt8(ascii: "\\"))
        var i = quoteIndex + 1
        while i < s.count {
            if s[i] == bs {
                i += 2
            } else if s[i] == quote {
                return i + 1
            } else {
                i += 1
            }
        }
        return s.count
    }

    private static func skipTemplateChunk(in s: [UInt16], from start: Int) -> (index: Int, openedExpression: Bool) {
        let bs = UInt16(UInt8(ascii: "\\"))
        let backtick = UInt16(UInt8(ascii: "`"))
        let dollar = UInt16(UInt8(ascii: "$"))
        let lbrace = UInt16(UInt8(ascii: "{"))
        var i = start
        while i < s.count {
            if s[i] == bs {
                i += 2
            } else if s[i] == backtick {
                return (i + 1, false)
            } else if s[i] == dollar && i + 1 < s.count && s[i + 1] == lbrace {
                return (i + 2, true)
            } else {
                i += 1
            }
        }
        return (s.count, false)
    }

    private static func skipRegexLiteral(in s: [UInt16], from slashIndex: Int) -> Int {
        let bs = UInt16(UInt8(ascii: "\\"))
        let slash = UInt16(UInt8(ascii: "/"))
        let lbr = UInt16(UInt8(ascii: "["))
        let rbr = UInt16(UInt8(ascii: "]"))
        var inClass = false
        var i = slashIndex + 1
        while i < s.count, s[i] != newline, inClass || s[i] != slash {
            switch s[i] {
            case bs: i += 1
            case lbr: inClass = true
            case rbr: inClass = false
            default: break
            }
            i += 1
        }
        return min(i + 1, s.count)
    }

    private static func matchClosingParen(in s: [UInt16], from openIndex: Int) -> Int? {
        let lparen = UInt16(UInt8(ascii: "("))
        let rparen = UInt16(UInt8(ascii: ")"))
        let lbrace = UInt16(UInt8(ascii: "{"))
        let rbrace = UInt16(UInt8(ascii: "}"))
        let singleQuote = UInt16(UInt8(ascii: "'"))
        let doubleQuote = UInt16(UInt8(ascii: "\""))
        let backtick = UInt16(UInt8(ascii: "`"))
        let slash = UInt16(UInt8(ascii: "/"))
        var i = openIndex + 1
        var parenDepth = 1
        var braceDepth = 0
        var templateBraceDepths: [Int] = []
        var previousIndex: Int? = openIndex
        while i < s.count {
            i = skipTrivia(in: s, from: i).index
            guard i < s.count else { break }
            let ch = s[i]
            if ch == singleQuote || ch == doubleQuote {
                i = skipQuotedString(in: s, from: i)
                previousIndex = min(i - 1, s.count - 1)
                continue
            }
            if ch == backtick {
                let chunk = skipTemplateChunk(in: s, from: i + 1)
                i = chunk.index
                if chunk.openedExpression {
                    braceDepth += 1
                    templateBraceDepths.append(braceDepth)
                }
                previousIndex = min(max(i - 1, 0), s.count - 1)
                continue
            }
            if ch == slash && slashStartsRegex(s, previous: previousIndex) {
                i = skipRegexLiteral(in: s, from: i)
                previousIndex = min(i - 1, s.count - 1)
                continue
            }
            if ch == lparen {
                parenDepth += 1
            } else if ch == rparen {
                parenDepth -= 1
                if parenDepth == 0 { return i }
            } else if ch == lbrace {
                braceDepth += 1
            } else if ch == rbrace {
                if templateBraceDepths.last == braceDepth {
                    templateBraceDepths.removeLast()
                    let chunk = skipTemplateChunk(in: s, from: i + 1)
                    i = chunk.index
                    if chunk.openedExpression {
                        templateBraceDepths.append(braceDepth)
                    } else {
                        braceDepth = max(0, braceDepth - 1)
                    }
                    previousIndex = min(max(i - 1, 0), s.count - 1)
                    continue
                }
                braceDepth = max(0, braceDepth - 1)
            }
            previousIndex = i
            i += 1
        }
        return nil
    }

    private static func continuesExpression(startingAt index: Int, in s: [UInt16]) -> Bool {
        let ch = s[index]
        let next = index + 1 < s.count ? s[index + 1] : 0
        if ch == UInt16(UInt8(ascii: "+")) || ch == UInt16(UInt8(ascii: "-")), next == ch { return false }
        if isIdentifierStart(ch) {
            var end = index + 1
            while end < s.count, isIdentifierPart(s[end]) { end += 1 }
            return awaitContinuationKeywords.contains(String(decoding: s[index..<end], as: UTF16.self))
        }
        guard let scalar = Unicode.Scalar(ch) else { return false }
        return "?:.([,;)]}+-*/%<>=!&|^`".contains(Character(scalar))
    }

    private static func isIdentifierStart(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        let ch = Character(scalar)
        return ch.isLetter || ch == "_" || ch == "$"
    }

    private static func isIdentifierPart(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        let ch = Character(scalar)
        return ch.isLetter || ch.isNumber || ch == "_" || ch == "$"
    }

    private static func hoistTopLevelDeclarations(_ code: String) -> String {
        let units = Array(code.utf16)
        let text = NSMutableString(string: code)
        for start in ([-1] + topLevelBreaks(units)).reversed().map({ $0 + 1 }) where start < units.count {
            let range = NSRange(location: start, length: units.count - start)
            if let match = topLevelDeclaration.firstMatch(in: code, options: [.anchored], range: range) {
                text.replaceCharacters(in: match.range, with: "globalThis.")
            }
        }
        return text as String
    }

    /// UTF-16 offsets of every `;` and newline outside brackets, strings, regex literals, and comments.
    static func topLevelBreaks(_ s: [UInt16]) -> [Int] {
        let bs = UInt16(UInt8(ascii: "\\"))
        let slash = UInt16(UInt8(ascii: "/"))
        let star = UInt16(UInt8(ascii: "*"))
        let lbr = UInt16(UInt8(ascii: "["))
        let rbr = UInt16(UInt8(ascii: "]"))
        var breaks: [Int] = []
        var depth = 0
        var i = 0
        var previous: Int?
        while i < s.count {
            let ch = s[i]
            let next = i + 1 < s.count ? s[i + 1] : 0
            var isComment = false
            switch Unicode.Scalar(ch) {
            case "'", "\"", "`":
                i += 1
                while i < s.count, s[i] != ch { i += s[i] == bs ? 2 : 1 }
            case "/" where next == slash:
                isComment = true
                while i + 1 < s.count, s[i + 1] != newline { i += 1 }
            case "/" where next == star:
                isComment = true
                i += 2
                while i + 1 < s.count, !(s[i] == star && s[i + 1] == slash) { i += 1 }
                i += 1
            case "/" where slashStartsRegex(s, previous: previous):
                var inClass = false
                i += 1
                while i < s.count, s[i] != newline, inClass || s[i] != slash {
                    switch s[i] {
                    case bs: i += 1
                    case lbr: inClass = true
                    case rbr: inClass = false
                    default: break
                    }
                    i += 1
                }
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth = max(0, depth - 1)
            case ";", "\n": if depth == 0 { breaks.append(i) }
            default: break
            }
            if !isComment {
                switch Unicode.Scalar(ch) {
                case " ", "\t", "\r", "\n": break
                default: previous = min(i, s.count - 1)
                }
            }
            i += 1
        }
        return breaks
    }

    private static func slashStartsRegex(_ s: [UInt16], previous: Int?) -> Bool {
        guard let previous else { return true }
        let scalar = Unicode.Scalar(s[previous]).map(Character.init) ?? " "
        if "(,=:[!&|?{};+-*%<>~^".contains(scalar) { return true }
        guard scalar.isLetter || scalar == "_" || scalar == "$" else { return false }
        var wordStart = previous
        while wordStart > 0, let c = Unicode.Scalar(s[wordStart - 1]).map(Character.init),
            c.isLetter || c.isNumber || c == "_" || c == "$"
        {
            wordStart -= 1
        }
        return regexPrefixKeywords.contains(String(decoding: s[wordStart...previous], as: UTF16.self))
    }

    private static func hasValidSyntax(_ source: String, in ctx: JSContext) -> Bool {
        let script = JSStringCreateWithCFString(source as CFString)
        defer { JSStringRelease(script) }
        return JSCheckScriptSyntax(ctx.jsGlobalContextRef, script, nil, 1, nil)
    }

    /// Tab IDs in a `browser_open` result, which is one tab or an array with one entry for each URL.
    private static func openedTabIDs(in contentJSON: String) -> Set<UUID> {
        let parsed = try? JSONSerialization.jsonObject(with: Data(contentJSON.utf8))
        let tabs = (parsed as? [[String: Any]]) ?? (parsed as? [String: Any]).map { [$0] } ?? []
        return Set(tabs.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
    }

    private static func parseJSONIntoJSValue(_ jsonString: String, in ctx: JSContext) -> JSValue {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(jsonString.utf8), options: [.fragmentsAllowed])
        else { return JSValue(object: jsonString, in: ctx) }
        return JSValue(object: obj, in: ctx)
    }

    private static func jsonStringify(_ value: JSValue, in ctx: JSContext) -> JSValue? {
        guard
            let result = ctx.objectForKeyedSubscript("JSON")?.objectForKeyedSubscript("stringify")?
                .call(withArguments: [value]),
            result.isString
        else { return nil }
        return result
    }

    /// Reads a JS string without copying arbitrarily large values across the JSC/Swift boundary.
    private static func truncatedString(_ value: JSValue, limit: Int) -> String {
        if value.isString,
            let length = value.objectForKeyedSubscript("length"), length.isNumber,
            length.toDouble() > Double(limit),
            let sliced = value.invokeMethod("slice", withArguments: [0, limit])?.toString()
        {
            return sliced + "… [truncated]"
        }
        let raw = value.toString() ?? ""
        return raw.count > limit ? String(raw.prefix(limit)) + "… [truncated]" : raw
    }

    private static func serializeJSValue(_ value: JSValue?, in ctx: JSContext) -> (json: String, truncated: Bool) {
        guard let value, !value.isUndefined, !value.isNull else { return ("null", false) }
        if value.isBoolean { return (value.toBool() ? "true" : "false", false) }
        if value.isNumber { return (value.toNumber().stringValue, false) }
        if value.isString {
            let text = truncatedString(value, limit: maxOutputCharacters)
            return (OhmJSON.string(text, fallback: "\"\""), text.hasSuffix("… [truncated]"))
        }
        if let stringified = jsonStringify(value, in: ctx) {
            if (stringified.objectForKeyedSubscript("length")?.toDouble() ?? 0) > Double(maxOutputCharacters) {
                let preview = truncatedString(stringified, limit: maxOutputCharacters)
                return (OhmJSON.string(preview, fallback: "\"\""), true)
            }
            if let s = stringified.toString() { return (s, false) }
        }
        let fallback = truncatedString(value, limit: maxOutputCharacters)
        return (fallback.isEmpty ? "null" : fallback, fallback.hasSuffix("… [truncated]"))
    }

    private static func formatLogValue(_ value: JSValue, in ctx: JSContext) -> String {
        let limit = REPLEvaluationToken.maxLogLineCharacters
        if value.isString { return truncatedString(value, limit: limit) }
        if value.isUndefined { return "undefined" }
        if value.isNull { return "null" }
        if value.isObject, let stringified = jsonStringify(value, in: ctx) {
            return truncatedString(stringified, limit: limit)
        }
        return truncatedString(value, limit: limit)
    }

    private static func redactedResult(valueJSON: String, of token: REPLEvaluationToken) -> JSREPLResult {
        let safeJSON =
            valueJSON.utf8.count <= maxOutputCharacters
            ? SecretRedactor.redactStrings(inJSON: Data(valueJSON.utf8)).map { String(decoding: $0, as: UTF8.self) }
                ?? SecretRedactor.redact(valueJSON)
            : SecretRedactor.redact(valueJSON)
        return JSREPLResult(
            valueJSON: safeJSON, logs: token.logs.map { SecretRedactor.redact($0) },
            tabs: token.tabs.map { SecretRedactor.redact($0) })
    }
}

private final class UncheckedJSValueBox: @unchecked Sendable {
    let value: JSValue?
    init(_ value: JSValue?) { self.value = value }
}
