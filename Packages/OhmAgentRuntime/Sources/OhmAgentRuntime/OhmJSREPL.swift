import Darwin
import Foundation
@preconcurrency import JavaScriptCore
import OhmCore
import Synchronization

public struct JSREPLResult: Sendable, Equatable, Codable {
    public let valueJSON: String
    public let logs: [String]

    public init(valueJSON: String, logs: [String]) {
        self.valueJSON = valueJSON
        self.logs = logs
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
        let context = JSContext(virtualMachine: vm)!
        self.vm = vm
        self.context = context
    }
}

private typealias SetTimeLimitFn =
    @convention(c) (
        JSContextGroupRef?,
        Double,
        (@convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> CBool)?,
        UnsafeMutableRawPointer?
    ) -> Void

private typealias ClearTimeLimitFn = @convention(c) (JSContextGroupRef?) -> Void

private let jscSetExecutionTimeLimit: SetTimeLimitFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else {
        return nil
    }
    return unsafeBitCast(sym, to: SetTimeLimitFn.self)
}()

private let jscClearExecutionTimeLimit: ClearTimeLimitFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupClearExecutionTimeLimit") else {
        return nil
    }
    return unsafeBitCast(sym, to: ClearTimeLimitFn.self)
}()

private final class TerminateFlag: Sendable {
    private let state: Mutex<(shouldTerminate: Bool, deadline: Date, pollLimit: Double)>

    init(deadline: Date = .distantFuture, pollLimit: Double = 0.05) {
        self.state = Mutex((false, deadline, max(0.01, pollLimit)))
    }

    var pollLimit: Double {
        state.withLock { $0.pollLimit }
    }

    func requestTermination() {
        state.withLock { $0.shouldTerminate = true }
    }

    func shouldStop() -> Bool {
        state.withLock { $0.shouldTerminate || Date() >= $0.deadline }
    }
}

private let jscTerminateCallback: @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> CBool = {
    ctxRef, userData in
    guard let userData else { return true }
    let flag = Unmanaged<TerminateFlag>.fromOpaque(userData).takeUnretainedValue()
    if flag.shouldStop() {
        return true
    }
    if let ctxRef, let groupRef = JSContextGetGroup(ctxRef) {
        // JSC fires a watchdog callback only once when returning false unless explicitly re-armed.
        jscSetExecutionTimeLimit?(groupRef, flag.pollLimit, jscTerminateCallback, userData)
    }
    return false
}

private final class EvaluationGate: Sendable {
    private struct State: Sendable {
        var isLocked = false
        var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    }

    private let state = Mutex(State())

    func acquire() async throws {
        try Task.checkCancellation()
        let waiterID = UUID()
        let acquired = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let immediateResult = state.withLock { s -> Bool? in
                    if Task.isCancelled {
                        return false
                    }
                    if !s.isLocked {
                        s.isLocked = true
                        return true
                    }
                    s.waiters.append((waiterID, continuation))
                    return nil
                }
                if let immediateResult {
                    continuation.resume(returning: immediateResult)
                }
            }
        } onCancel: {
            let cancelledWaiter = state.withLock { s -> CheckedContinuation<Bool, Never>? in
                guard let index = s.waiters.firstIndex(where: { $0.id == waiterID }) else { return nil }
                return s.waiters.remove(at: index).continuation
            }
            cancelledWaiter?.resume(returning: false)
        }
        guard acquired else {
            throw CancellationError()
        }
        if Task.isCancelled {
            release()
            throw CancellationError()
        }
    }

    func release() {
        let next = state.withLock { s -> CheckedContinuation<Bool, Never>? in
            if s.waiters.isEmpty {
                s.isLocked = false
                return nil
            }
            return s.waiters.removeFirst().continuation
        }
        next?.resume(returning: true)
    }
}

/// Immutable per-evaluation policy token that is synchronously revoked when `evaluate(...)` returns, times out,
/// or is cancelled. It also holds the evaluation's logs, in-flight tool calls, child bridge tasks, and owned tabs.
public final class REPLEvaluationToken: Sendable {
    private struct ControlState: Sendable {
        var revoked = false
        var childTasks: [UUID: Task<Void, Never>] = [:]
    }

    public let policyContext: AgentPolicyContext
    private let control = Mutex(ControlState())
    private let activity = Mutex<(logs: [String], pending: [(id: Int, label: String)], nextID: Int)>(([], [], 0))
    private let ownership = Mutex<(tabs: Set<UUID>, ownsEveryTab: Bool, isSettled: Bool)>(([], false, false))

    public init(policyContext: AgentPolicyContext) {
        self.policyContext = policyContext
    }

    public var isRevoked: Bool {
        control.withLock { $0.revoked }
    }

    public func revoke() {
        let tasks = control.withLock { state -> [Task<Void, Never>] in
            state.revoked = true
            let pending = Array(state.childTasks.values)
            state.childTasks.removeAll()
            return pending
        }
        for task in tasks {
            task.cancel()
        }
    }

    @discardableResult
    func launchChildTask(_ operation: @escaping @Sendable () async -> Void) -> Bool {
        let id = UUID()
        return control.withLock { state in
            guard !state.revoked else { return false }
            let task = Task { [weak self] in
                await operation()
                self?.control.withLock { _ = $0.childTasks.removeValue(forKey: id) }
            }
            state.childTasks[id] = task
            return true
        }
    }

    /// `browser_open` results from here on belong to the evaluation, which closes them when it ends.
    func ownEveryTab() {
        ownership.withLock { $0.ownsEveryTab = true }
    }

    var ownsEveryTab: Bool {
        ownership.withLock { $0.ownsEveryTab }
    }

    /// False once the evaluation has ended, when nothing is left to close the tab later.
    func own(_ tabID: UUID) -> Bool {
        ownership.withLock { state in
            guard !state.isSettled else { return false }
            state.tabs.insert(tabID)
            return true
        }
    }

    /// Whether the evaluation still owned the tab, so it is closed exactly once.
    func disown(_ tabID: UUID) -> Bool {
        ownership.withLock { $0.tabs.remove(tabID) != nil }
    }

    /// Ends ownership and hands back the tabs still open. A tab whose opening finishes later is refused by `own`.
    func settleOwnership() -> Set<UUID> {
        ownership.withLock { state in
            defer {
                state.tabs = []
                state.isSettled = true
            }
            return state.tabs
        }
    }

    func log(_ line: String) {
        activity.withLock { $0.logs.append(line) }
    }

    var logs: [String] {
        activity.withLock { $0.logs }
    }

    /// Runs one tool call under a policy whose approval handler marks the call as waiting for consent.
    func track(_ tool: String, _ body: (AgentPolicyContext) async -> AgentToolResult) async -> AgentToolResult {
        let id = activity.withLock { state in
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
            approvalHandler = { request in
                relabel("\(tool) (waiting for approval: \(request.actionSummary))")
                defer { relabel(tool) }
                return await handler(request)
            }
        }
        return await body(
            AgentPolicyContext(
                isPrivateSpace: policy.isPrivateSpace,
                trustDialMode: policy.trustDialMode,
                keepOnThisMac: policy.keepOnThisMac,
                autoStartDriving: policy.autoStartDriving,
                isHumanDirectAction: policy.isHumanDirectAction,
                computerUseEnabled: policy.computerUseEnabled,
                memoryAccess: policy.memoryAccess,
                approvalHandler: approvalHandler
            ))
    }

    func timedOut(after seconds: TimeInterval) -> OhmJSREPLError {
        let pending = activity.withLock { $0.pending.map(\.label) }
        return .executionTimedOut(seconds: seconds, pending: pending, logs: Self.tail(logs))
    }

    func failed(_ message: String) -> OhmJSREPLError {
        .jsException(message, logs: Self.tail(logs))
    }

    /// The latest log lines that fit in about 2,000 characters (each capped at 500), led by an omission count.
    private static func tail(_ logs: [String]) -> [String] {
        var kept: [String] = []
        var budget = 2_000
        for line in logs.reversed() {
            let capped = line.count > 500 ? line.prefix(500) + "…" : line
            guard capped.count <= budget else { break }
            budget -= capped.count + 1
            kept.append(capped)
        }
        let omitted = logs.count - kept.count
        return (omitted > 0 ? ["… \(omitted) earlier lines omitted"] : []) + kept.reversed()
    }
}

/// Persistent sandboxed JavaScriptCore REPL.
/// Runs on a dedicated serial queue with NO Node, NO `import`/`require`, NO arbitrary filesystem/network escape,
/// persistent top-level scope bindings across calls, Playwright-style `page`/`locator` APIs,
/// strictly-jailed `./artifacts/` `fs`, FIFO evaluation serialization, cancellation propagation, and a 120s timeout.
public final class OhmJSREPL: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ohm.jsrepl.serial")
    private let evaluationGate = EvaluationGate()
    private let box: JSContextBox
    private let dispatcher: AgentToolDispatcher
    private let timeoutSeconds: TimeInterval
    private let artifactJail: ArtifactJail
    private var activeEvaluationToken: REPLEvaluationToken?
    private var activeTerminateFlag: TerminateFlag?
    private var executionLimitDepth = 0

    public init(
        dispatcher: AgentToolDispatcher,
        timeoutSeconds: TimeInterval = 120.0,
        artifactsDirectory: URL? = nil
    ) {
        self.dispatcher = dispatcher
        self.timeoutSeconds = max(0.05, timeoutSeconds)
        self.artifactJail = ArtifactJail(rootDirectory: artifactsDirectory)
        self.box = JSContextBox()
        queue.sync {
            self.installSandboxAndGlobals()
        }
    }

    private final class EvaluationController: Sendable {
        private struct State: Sendable {
            var finished = false
            var pendingResult: Result<JSREPLResult, Error>?
            var continuation: CheckedContinuation<JSREPLResult, Error>?
        }

        let token: REPLEvaluationToken
        let terminateFlag: TerminateFlag
        let dispatcher: AgentToolDispatcher
        let hostTimer: DispatchSourceTimer
        private let state = Mutex(State())

        init(
            token: REPLEvaluationToken,
            terminateFlag: TerminateFlag,
            dispatcher: AgentToolDispatcher,
            hostTimer: DispatchSourceTimer
        ) {
            self.token = token
            self.terminateFlag = terminateFlag
            self.dispatcher = dispatcher
            self.hostTimer = hostTimer
        }

        func attach(_ continuation: CheckedContinuation<JSREPLResult, Error>) {
            let immediate = state.withLock { s -> Result<JSREPLResult, Error>? in
                if let pending = s.pendingResult {
                    s.pendingResult = nil
                    return pending
                }
                s.continuation = continuation
                return nil
            }
            if let immediate {
                resume(continuation, with: immediate)
            }
        }

        func complete(_ result: Result<JSREPLResult, Error>) {
            hostTimer.cancel()
            terminateFlag.requestTermination()
            token.revoke()
            let continuation = state.withLock { s -> CheckedContinuation<JSREPLResult, Error>? in
                guard !s.finished else { return nil }
                s.finished = true
                if let existing = s.continuation {
                    s.continuation = nil
                    return existing
                }
                s.pendingResult = result
                return nil
            }
            guard let continuation else { return }
            resume(continuation, with: result)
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
            // Timeouts and cancellations report immediately and then clean up; otherwise tabs are gone on return.
            var resumeImmediately = false
            if case .failure(OhmJSREPLError.executionTimedOut) = result { resumeImmediately = true }
            if case .failure(is CancellationError) = result { resumeImmediately = true }
            if resumeImmediately { continuation.resume(with: result) }
            Task { [dispatcher, resumeImmediately] in
                await dispatcher.closeOwnedTabs(leftover)
                if !resumeImmediately { continuation.resume(with: result) }
            }
        }
    }

    public func evaluate(
        _ code: String,
        context policyContext: AgentPolicyContext = AgentPolicyContext()
    ) async throws -> JSREPLResult {
        try await evaluationGate.acquire()
        defer { evaluationGate.release() }
        try Task.checkCancellation()

        let timeout = self.timeoutSeconds
        let box = self.box
        let token = REPLEvaluationToken(policyContext: policyContext)
        let dispatcher = self.dispatcher
        let terminateFlag = TerminateFlag(deadline: Date().addingTimeInterval(timeout), pollLimit: min(timeout, 0.05))
        let hostTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        let controller = EvaluationController(
            token: token, terminateFlag: terminateFlag, dispatcher: dispatcher, hostTimer: hostTimer)

        hostTimer.schedule(deadline: .now() + timeout)
        hostTimer.setEventHandler {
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
                    self.activeTerminateFlag = terminateFlag
                    let jsCtx = box.context
                    jsCtx.exception = nil

                    let preparedScript = Self.prepareScript(code, in: jsCtx)
                    let pollLimit = min(timeout, 0.05)
                    let rawResult: JSValue? = self.runWithExecutionLimit(
                        in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit
                    ) {
                        jsCtx.evaluateScript(preparedScript)
                    }

                    if token.isRevoked {
                        jsCtx.exception = nil
                        if self.activeEvaluationToken === token {
                            self.activeEvaluationToken = nil
                            self.activeTerminateFlag = nil
                        }
                        controller.complete(.failure(CancellationError()))
                        return
                    }

                    if let exception = jsCtx.exception {
                        jsCtx.exception = nil
                        let message = self.describeException(
                            exception, in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit)
                        if self.activeEvaluationToken === token {
                            self.activeEvaluationToken = nil
                            self.activeTerminateFlag = nil
                        }
                        if token.isRevoked {
                            controller.complete(.failure(CancellationError()))
                            return
                        }
                        // JSC's own termination, not a script error that merely mentions "terminated".
                        if message == Self.terminationMessage {
                            controller.complete(.failure(token.timedOut(after: timeout)))
                        } else {
                            controller.complete(.failure(token.failed(message)))
                        }
                        return
                    }

                    let isThenable: Bool = self.runWithExecutionLimit(
                        in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit
                    ) {
                        guard let rawResult,
                            !rawResult.isUndefined,
                            !rawResult.isNull,
                            rawResult.isObject,
                            let thenProp = rawResult.objectForKeyedSubscript("then"),
                            !thenProp.isUndefined
                        else {
                            return false
                        }
                        return true
                    }
                    if let exception = jsCtx.exception {
                        jsCtx.exception = nil
                        let message = self.describeException(
                            exception, in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit)
                        if self.activeEvaluationToken === token {
                            self.activeEvaluationToken = nil
                            self.activeTerminateFlag = nil
                        }
                        if token.isRevoked {
                            controller.complete(.failure(CancellationError()))
                            return
                        }
                        if message == Self.terminationMessage {
                            controller.complete(.failure(token.timedOut(after: timeout)))
                        } else {
                            controller.complete(.failure(token.failed(message)))
                        }
                        return
                    }

                    if let rawResult, isThenable {
                        let onResolve: @convention(block) (JSValue) -> Void = { resolvedValue in
                            guard !token.isRevoked, self.activeEvaluationToken === token else {
                                jsCtx.exception = nil
                                return
                            }
                            let rawJSON = self.runWithExecutionLimit(
                                in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit
                            ) {
                                Self.serializeJSValue(resolvedValue, in: jsCtx)
                            }
                            let exception = jsCtx.exception
                            jsCtx.exception = nil
                            let exceptionMessage = exception.map {
                                self.describeException(
                                    $0, in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit)
                            }
                            if self.activeEvaluationToken === token {
                                self.activeEvaluationToken = nil
                                self.activeTerminateFlag = nil
                            }
                            guard !token.isRevoked else { return }
                            if let message = exceptionMessage {
                                if message == Self.terminationMessage {
                                    controller.complete(.failure(token.timedOut(after: timeout)))
                                } else {
                                    controller.complete(.failure(token.failed(message)))
                                }
                                return
                            }
                            controller.complete(.success(Self.redactedResult(valueJSON: rawJSON, logs: token.logs)))
                        }
                        let onReject: @convention(block) (JSValue) -> Void = { errValue in
                            guard !token.isRevoked, self.activeEvaluationToken === token else {
                                jsCtx.exception = nil
                                return
                            }
                            let errMsg = self.runWithExecutionLimit(
                                in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit
                            ) {
                                SecretRedactor.redact(errValue.toString() ?? "Promise rejected")
                            }
                            let exception = jsCtx.exception
                            jsCtx.exception = nil
                            let exceptionMessage = exception.map {
                                self.describeException(
                                    $0, in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit)
                            }
                            if self.activeEvaluationToken === token {
                                self.activeEvaluationToken = nil
                                self.activeTerminateFlag = nil
                            }
                            guard !token.isRevoked else { return }
                            if let message = exceptionMessage {
                                if message == Self.terminationMessage {
                                    controller.complete(.failure(token.timedOut(after: timeout)))
                                } else {
                                    controller.complete(.failure(token.failed(message)))
                                }
                                return
                            }
                            controller.complete(.failure(token.failed(errMsg)))
                        }
                        _ = self.runWithExecutionLimit(
                            in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit
                        ) {
                            rawResult.invokeMethod(
                                "then",
                                withArguments: [
                                    unsafeBitCast(onResolve, to: AnyObject.self),
                                    unsafeBitCast(onReject, to: AnyObject.self),
                                ])
                        }
                        if let exception = jsCtx.exception {
                            jsCtx.exception = nil
                            let message = self.describeException(
                                exception, in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit)
                            if self.activeEvaluationToken === token {
                                self.activeEvaluationToken = nil
                                self.activeTerminateFlag = nil
                            }
                            if token.isRevoked {
                                controller.complete(.failure(CancellationError()))
                                return
                            }
                            if message == Self.terminationMessage {
                                controller.complete(.failure(token.timedOut(after: timeout)))
                            } else {
                                controller.complete(.failure(token.failed(message)))
                            }
                        }
                    } else {
                        let rawJSON = self.runWithExecutionLimit(
                            in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit
                        ) {
                            Self.serializeJSValue(rawResult, in: jsCtx)
                        }
                        let exception = jsCtx.exception
                        jsCtx.exception = nil
                        let exceptionMessage = exception.map {
                            self.describeException($0, in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit)
                        }
                        if self.activeEvaluationToken === token {
                            self.activeEvaluationToken = nil
                            self.activeTerminateFlag = nil
                        }
                        if token.isRevoked {
                            controller.complete(.failure(CancellationError()))
                            return
                        }
                        if let message = exceptionMessage {
                            if message == Self.terminationMessage {
                                controller.complete(.failure(token.timedOut(after: timeout)))
                            } else {
                                controller.complete(.failure(token.failed(message)))
                            }
                            return
                        }
                        controller.complete(.success(Self.redactedResult(valueJSON: rawJSON, logs: token.logs)))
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

        // console.log(...)
        let logHandler: @convention(block) () -> Void = { [weak self] in
            guard let self else { return }
            let args = JSContext.currentArguments() as? [JSValue] ?? []
            let line = args.map { Self.formatLogValue($0, in: self.box.context) }.joined(separator: " ")
            self.activeEvaluationToken?.log(line)
        }
        let consoleObj = JSValue(newObjectIn: ctx)!
        consoleObj.setObject(unsafeBitCast(logHandler, to: AnyObject.self), forKeyedSubscript: "log" as NSString)
        consoleObj.setObject(unsafeBitCast(logHandler, to: AnyObject.self), forKeyedSubscript: "info" as NSString)
        consoleObj.setObject(unsafeBitCast(logHandler, to: AnyObject.self), forKeyedSubscript: "warn" as NSString)
        consoleObj.setObject(unsafeBitCast(logHandler, to: AnyObject.self), forKeyedSubscript: "error" as NSString)
        ctx.setObject(consoleObj, forKeyedSubscript: "console" as NSString)

        // Core dispatcher primitive used by all Page / Locator / global async helpers.
        let dispatchBlock: @convention(block) (JSValue, JSValue) -> JSValue = { [weak self] toolVal, argsVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let toolName = toolVal.toString() ?? ""
            var dict =
                (argsVal.isObject && !argsVal.isNull && !argsVal.isUndefined)
                ? (argsVal.toDictionary() as? [String: Any] ?? [:]) : [:]
            // Locator and page helpers resolve names and boxes from the structured refs the model-facing snapshot omits.
            if toolName == "browser_snapshot", dict["includeRefs"] == nil {
                dict["includeRefs"] = true
            }
            let argsJSON = Self.encodeArgs(dict)
            let token = self.activeEvaluationToken
            return self.makePromise(token: token) {
                guard let token, !token.isRevoked else {
                    throw OhmJSREPLError.bridgeFailed("Evaluation expired")
                }
                let result = await token.track(toolName) { policy in
                    await self.dispatcher.dispatch(
                        AgentToolCall(name: toolName, argumentsJSON: argsJSON), context: policy)
                }
                if result.isError {
                    throw OhmJSREPLError.bridgeFailed(result.contentJSON)
                }
                if toolName == "browser_open", token.ownsEveryTab {
                    let unowned = Self.openedTabIDs(in: result.contentJSON).filter { !token.own($0) }
                    await self.dispatcher.closeOwnedTabs(unowned)
                }
                return result.contentJSON
            }
        }
        ctx.setObject(unsafeBitCast(dispatchBlock, to: AnyObject.self), forKeyedSubscript: "__ohmDispatch" as NSString)

        // `withTab` opens and closes through the host, so a script that times out or throws never leaks its tab.
        let openOwnedTabBlock: @convention(block) (JSValue) -> JSValue = { [weak self] urlVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let url = urlVal.toString() ?? ""
            let argsJSON = Self.encodeArgs(["url": url, "background": true, "returnSnapshot": false])
            let token = self.activeEvaluationToken
            return self.makePromise(token: token) {
                guard let token, !token.isRevoked else {
                    throw OhmJSREPLError.bridgeFailed("Evaluation expired")
                }
                let result = await token.track("browser_open") { policy in
                    let opened = await self.dispatcher.dispatch(
                        AgentToolCall(name: "browser_open", argumentsJSON: argsJSON), context: policy)
                    guard !opened.isError, let id = Self.openedTabIDs(in: opened.contentJSON).first else {
                        return opened
                    }
                    if token.own(id) {
                        await self.dispatcher.waitForTabReady(id)
                    } else {
                        await self.dispatcher.closeOwnedTabs([id])
                    }
                    return opened
                }
                guard !result.isError, let id = Self.openedTabIDs(in: result.contentJSON).first else {
                    throw OhmJSREPLError.bridgeFailed(result.contentJSON)
                }
                return OhmJSON.string(["id": id.uuidString])
            }
        }
        ctx.setObject(
            unsafeBitCast(openOwnedTabBlock, to: AnyObject.self), forKeyedSubscript: "__ohmOpenOwnedTab" as NSString)

        let closeOwnedTabBlock: @convention(block) (JSValue) -> JSValue = { [weak self] idVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let id = UUID(uuidString: idVal.toString() ?? "")
            let token = self.activeEvaluationToken
            return self.makePromise(token: token) {
                if let id, token?.disown(id) == true { await self.dispatcher.closeOwnedTabs([id]) }
                return "null"
            }
        }
        ctx.setObject(
            unsafeBitCast(closeOwnedTabBlock, to: AnyObject.self), forKeyedSubscript: "__ohmCloseOwnedTab" as NSString)

        let closeTabsOnExitBlock: @convention(block) () -> Void = { [weak self] in
            self?.activeEvaluationToken?.ownEveryTab()
        }
        ctx.setObject(
            unsafeBitCast(closeTabsOnExitBlock, to: AnyObject.self), forKeyedSubscript: "closeTabsOnExit" as NSString)

        let attachTabBlock: @convention(block) (JSValue) -> JSValue = { [weak self] idVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let idString = idVal.toString() ?? ""
            let token = self.activeEvaluationToken
            return self.makePromise(token: token) {
                guard let uuid = UUID(uuidString: idString) else {
                    throw OhmJSREPLError.bridgeFailed("Invalid tab UUID: \(idString)")
                }
                if let bridge = self.dispatcher.bridge {
                    let nonPrivate = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
                    guard nonPrivate.contains(where: { $0.id == uuid }) else {
                        throw AgentDispatchError.privateSpaceReadBlocked
                    }
                }
                guard let token,
                    await self.dispatcher.setAttachedTabID(
                        uuid, ifAuthorized: { !token.isRevoked && !Task.isCancelled })
                else {
                    throw OhmJSREPLError.bridgeFailed("Evaluation expired")
                }
                return OhmJSON.string(["attached": uuid.uuidString, "id": uuid.uuidString])
            }
        }
        ctx.setObject(
            unsafeBitCast(attachTabBlock, to: AnyObject.self), forKeyedSubscript: "__ohmAttachTab" as NSString)

        let attachActiveBlock: @convention(block) () -> JSValue = { [weak self] in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let token = self.activeEvaluationToken
            return self.makePromise(token: token) {
                guard let bridge = self.dispatcher.bridge,
                    let active = await bridge.activeTabID()
                else {
                    throw OhmJSREPLError.bridgeFailed("No active browser tab")
                }
                let nonPrivate = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
                guard nonPrivate.contains(where: { $0.id == active }) else {
                    throw AgentDispatchError.privateSpaceReadBlocked
                }
                guard let token,
                    await self.dispatcher.setAttachedTabID(
                        active, ifAuthorized: { !token.isRevoked && !Task.isCancelled })
                else {
                    throw OhmJSREPLError.bridgeFailed("Evaluation expired")
                }
                return OhmJSON.string(["attached": active.uuidString, "id": active.uuidString])
            }
        }
        ctx.setObject(
            unsafeBitCast(attachActiveBlock, to: AnyObject.self), forKeyedSubscript: "__ohmAttachActiveTab" as NSString)

        let writePDFArtifactBlock: @convention(block) (JSValue, JSValue) -> JSValue = {
            [weak self] base64Val, pathVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let base64 = base64Val.toString() ?? ""
            let rawPath = pathVal.toString() ?? ""
            let token = self.activeEvaluationToken
            return self.makePromise(token: token) {
                guard let data = Data(base64Encoded: base64) else {
                    throw OhmJSREPLError.bridgeFailed("Invalid base64 PDF payload")
                }
                let destURL = try self.artifactJail.resolveURL(for: rawPath, createRootIfNeeded: true)
                try FileManager.default.createDirectory(
                    at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: destURL, options: .atomic)
                let rel = self.artifactJail.relativePath(for: destURL)
                return Self.encodeArgs(["byteCount": data.count, "path": rel])
            }
        }
        ctx.setObject(
            unsafeBitCast(writePDFArtifactBlock, to: AnyObject.self),
            forKeyedSubscript: "__ohmWritePDFArtifact" as NSString)

        let sleepBlock: @convention(block) (JSValue) -> JSValue = { [weak self] msVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let ms = max(0, min(msVal.toInt32(), 30_000))
            let token = self.activeEvaluationToken
            return self.makePromise(token: token) {
                try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                return OhmJSON.string(["sleptMs": Int(ms)])
            }
        }
        ctx.setObject(unsafeBitCast(sleepBlock, to: AnyObject.self), forKeyedSubscript: "sleep" as NSString)

        installJailedFS(in: ctx)
        installPlaywrightWrapperJS(in: ctx)
    }

    private func installJailedFS(in ctx: JSContext) {
        ctx.setObject(artifactJail.canonicalRootPath, forKeyedSubscript: "pwd" as NSString)

        let setJSError: (Error) -> Void = { error in
            ctx.exception = JSValue(newErrorFromMessage: "fs error: \(error)", in: ctx)
        }

        let mkdirBlock: @convention(block) (JSValue, JSValue) -> JSValue = { [weak self] pathVal, optsVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let rawPath = pathVal.isString ? (pathVal.toString() ?? "") : ""
            let recursive =
                (optsVal.isObject && !optsVal.isNull) ? ((optsVal.toDictionary()?["recursive"] as? Bool) ?? true) : true
            do {
                let url = try self.artifactJail.resolveURL(for: rawPath, createRootIfNeeded: true)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: recursive)
                return JSValue(object: self.artifactJail.relativePath(for: url), in: ctx)
            } catch {
                setJSError(error)
                return JSValue(undefinedIn: ctx)
            }
        }

        let writeFileBlock: @convention(block) (JSValue, JSValue) -> JSValue = { [weak self] pathVal, contentVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let rawPath = pathVal.isString ? (pathVal.toString() ?? "") : ""
            do {
                let url = try self.artifactJail.resolveURL(for: rawPath, createRootIfNeeded: true)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data: Data
                if contentVal.isObject,
                    let dict = contentVal.toDictionary() as? [String: Any],
                    let b64 = dict["base64"] as? String,
                    let decoded = Data(base64Encoded: b64)
                {
                    data = decoded
                } else {
                    data = Data((contentVal.toString() ?? "").utf8)
                }
                try data.write(to: url, options: .atomic)
                return JSValue(
                    object: ["path": self.artifactJail.relativePath(for: url), "byteCount": data.count], in: ctx)
            } catch {
                setJSError(error)
                return JSValue(undefinedIn: ctx)
            }
        }

        let readFileBlock: @convention(block) (JSValue, JSValue) -> JSValue = { [weak self] pathVal, encodingVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let rawPath = pathVal.isString ? (pathVal.toString() ?? "") : ""
            let encoding = encodingVal.isString ? (encodingVal.toString()?.lowercased() ?? "utf8") : "utf8"
            do {
                let url = try self.artifactJail.resolveURL(for: rawPath, createRootIfNeeded: false)
                let data = try Data(contentsOf: url)
                if encoding == "base64" {
                    return JSValue(object: data.base64EncodedString(), in: ctx)
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    throw OhmJSREPLError.bridgeFailed("File is not valid UTF-8")
                }
                return JSValue(object: text, in: ctx)
            } catch {
                setJSError(error)
                return JSValue(undefinedIn: ctx)
            }
        }

        let statBlock: @convention(block) (JSValue) -> JSValue = { [weak self] pathVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let rawPath = pathVal.isString ? (pathVal.toString() ?? "") : ""
            do {
                let url = try self.artifactJail.resolveURL(for: rawPath, createRootIfNeeded: false)
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                let fileType = attrs[.type] as? FileAttributeType
                let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
                let mtimeMs = ((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000.0
                return JSValue(
                    object: [
                        "size": size,
                        "isFile": fileType == .typeRegular,
                        "isDirectory": fileType == .typeDirectory,
                        "mtimeMs": mtimeMs,
                        "path": self.artifactJail.relativePath(for: url),
                    ], in: ctx)
            } catch {
                setJSError(error)
                return JSValue(undefinedIn: ctx)
            }
        }

        let readdirBlock: @convention(block) (JSValue) -> JSValue = { [weak self] pathVal in
            guard let self else { return JSValue(undefinedIn: ctx) }
            let rawPath = (pathVal.isString && !(pathVal.toString() ?? "").isEmpty) ? (pathVal.toString() ?? ".") : "."
            do {
                let url = try self.artifactJail.resolveURL(for: rawPath, createRootIfNeeded: false)
                let entries = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
                return JSValue(object: entries, in: ctx)
            } catch {
                setJSError(error)
                return JSValue(undefinedIn: ctx)
            }
        }

        let fsObj = JSValue(newObjectIn: ctx)!
        fsObj.setObject(unsafeBitCast(mkdirBlock, to: AnyObject.self), forKeyedSubscript: "mkdir" as NSString)
        fsObj.setObject(unsafeBitCast(writeFileBlock, to: AnyObject.self), forKeyedSubscript: "writeFile" as NSString)
        fsObj.setObject(unsafeBitCast(readFileBlock, to: AnyObject.self), forKeyedSubscript: "readFile" as NSString)
        fsObj.setObject(unsafeBitCast(statBlock, to: AnyObject.self), forKeyedSubscript: "stat" as NSString)
        fsObj.setObject(unsafeBitCast(readdirBlock, to: AnyObject.self), forKeyedSubscript: "readdir" as NSString)
        ctx.setObject(fsObj, forKeyedSubscript: "fs" as NSString)
    }

    private func installPlaywrightWrapperJS(in ctx: JSContext) {
        ctx.evaluateScript(
            """
            (() => {
              let currentPageTabID = null;

              const tabIDFrom = (pageOrID) => {
                if (!pageOrID) return undefined;
                if (typeof pageOrID === 'string') return pageOrID;
                if (typeof pageOrID === 'object') return pageOrID.id || pageOrID.tabID || pageOrID.targetId || undefined;
                return undefined;
              };

              const buildSnapshotArgs = (tabID, opts) => {
                const o = (opts && typeof opts === 'object') ? opts : {};
                const args = {};
                const resolvedTabID = o.tabID || tabID;
                if (resolvedTabID) args.tabID = resolvedTabID;
                if (typeof o.interactiveOnly === 'boolean') {
                  args.interactiveOnly = o.interactiveOnly;
                } else if (typeof o.interactive === 'boolean') {
                  args.interactiveOnly = o.interactive;
                } else {
                  args.interactiveOnly = true;
                }
                if (typeof o.showHidden === 'boolean') args.showHidden = o.showHidden;
                if (typeof o.selector === 'string') args.selector = o.selector;
                if (typeof o.ref === 'string') args.ref = o.ref;
                else if (typeof o.rootRef === 'string') args.ref = o.rootRef;
                return args;
              };

              // One `browser_act` route for locator, page, and global helpers (`press` text = key names).
              const act = (tabID, ref, action, extra) => __ohmDispatch('browser_act', {
                ...(tabID ? { tabID } : {}), ref: String(ref ?? ''), action, ...(extra || {})
              });
              const text = (value) => ({ text: String(value ?? '') });
              const uploadArgs = (content, opts) => ({
                text: String(content ?? ''),
                ...(opts?.fileName ? { fileName: String(opts.fileName) } : {}),
                ...(opts?.mimeType ? { mimeType: String(opts.mimeType) } : {}),
                ...(opts?.path ? { path: String(opts.path) } : {}),
                ...(opts?.base64 ? { contentBase64: String(opts.base64) } : {})
              });
              // Playwright's setInputFiles: a local path, or { name, mimeType, buffer: base64 }.
              const fileArgs = (file) => typeof file === 'string'
                ? uploadArgs('', { path: file })
                : uploadArgs('', { fileName: file?.name, mimeType: file?.mimeType, base64: file?.buffer });
              const download = (tabID, url, opts) => __ohmDispatch('browser_download', {
                ...(tabID ? { tabID } : {}), url: String(url ?? ''),
                ...(opts?.path || opts?.filename ? { filename: String(opts.path ?? opts.filename) } : {})
              });
              const requireKey = (key) => {
                if (key === undefined || key === null || key === '') {
                  throw new Error("press(ref, key) needs the element ref that receives the key, e.g. press('e3', 'Enter')");
                }
                return text(key);
              };

              // Text of a snapshot tree: each `[ref] role "name" … value="…"` or `kind "text"` entry reads as its quoted
              // name, else its value, else its unquoted words minus state flags. Hints, the truncation footer, and
              // field syntax drop out; quoted values may span lines.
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
                const entries = [''];
                let quoted = false;
                for (let i = 0; i < tree.length; i++) {
                  const c = tree[i];
                  if (c === '\\n' && !quoted) { entries.push(''); continue; }
                  if (c === '\\\\' && quoted) { entries[entries.length - 1] += c + (tree[++i] ?? ''); continue; }
                  if (c === '"') quoted = !quoted;
                  entries[entries.length - 1] += c;
                }
                return entries.map(entryText).filter(Boolean).join('\\n');
              };

              // A `ref`-scoped snapshot holds just that element's subtree, read inside the current generation so every
              // ref on the page keeps naming the same element; its text is the element's text.
              const refText = async (tabID, ref) => {
                const snap = await __ohmDispatch('browser_snapshot', { ...(tabID ? { tabID } : {}), ref, interactiveOnly: false });
                return treeText(String(snap?.tree ?? ''));
              };

              const makeLocator = (tabID, ref) => ({
                ref,
                click: () => act(tabID, ref, 'click'),
                fill: (value) => act(tabID, ref, 'type', text(value)),
                type: (value) => act(tabID, ref, 'type', text(value)),
                press: (key) => act(tabID, ref, 'press', requireKey(key)),
                selectOption: (value) => act(tabID, ref, 'select', text(value)),
                hover: () => act(tabID, ref, 'hover'),
                focus: () => act(tabID, ref, 'focus'),
                scroll: (direction) => act(tabID, ref, 'scroll', text(direction ?? 'down')),
                upload: (content, opts) => act(tabID, ref, 'upload', uploadArgs(content, opts)),
                setInputFiles: (file) => act(tabID, ref, 'upload', fileArgs(Array.isArray(file) ? file[0] : file)),
                textContent: () => refText(tabID, ref),
                innerText: () => refText(tabID, ref)
              });

              const makePage = (tabID, metadata) => {
                const p = {
                  __isOhmPage: true,
                  id: tabID ?? null,
                  tabID: tabID ?? null,
                  targetId: tabID ?? null,
                  ...(metadata && typeof metadata === 'object' ? metadata : {}),
                  url: async () => {
                    const res = await __ohmDispatch('browser_evaluate', { ...(tabID ? { tabID } : {}), query: 'url' });
                    return res?.result ?? '';
                  },
                  title: async () => {
                    const res = await __ohmDispatch('browser_evaluate', { ...(tabID ? { tabID } : {}), query: 'title' });
                    return res?.result ?? '';
                  },
                  // Playwright-style: runs JS in the page (free on localhost; elsewhere the user approves) and returns its
                  // JSON-parsed result, or the raw text when it isn't JSON.
                  // `{ world: 'page' }` runs among the page's own scripts, e.g. to reach a CodeMirror view.
                  evaluate: async (expression, opts) => {
                    const source = typeof expression === 'function' ? `(${expression.toString()})()` : String(expression ?? '');
                    const res = await __ohmDispatch('browser_evaluate', {
                      ...(tabID ? { tabID } : {}), expression: source, ...(opts?.world === 'page' ? { world: 'page' } : {})
                    });
                    const out = res?.result;
                    if (typeof out !== 'string') return out;
                    try { return JSON.parse(out); } catch { return out; }
                  },
                  download: (url, opts) => download(tabID, url, opts),
                  console: (opts) => __ohmDispatch('browser_console', { ...(tabID ? { tabID } : {}), ...(opts || {}) }),
                  network: (opts) => __ohmDispatch('browser_network', { ...(tabID ? { tabID } : {}), ...(opts || {}) }),
                  // The page's own API responses (redacted), newest last; `json` is the parsed body or null.
                  networkTap: async (opts) => {
                    const res = await __ohmDispatch('browser_network_tap', { ...(tabID ? { tabID } : {}), ...(opts || {}) });
                    return (Array.isArray(res?.entries) ? res.entries : []).map((e) => {
                      let json = null;
                      try { json = JSON.parse(e.bodyPreview); } catch {}
                      return { ...e, json };
                    });
                  },
                  snapshot: (opts) => __ohmDispatch('browser_snapshot', buildSnapshotArgs(tabID, opts)),
                  read: () => __ohmDispatch('browser_read', tabID ? { tabID } : {}),
                  screenshot: (opts) => __ohmDispatch('browser_screenshot', {
                    ...(tabID ? { tabID } : {}),
                    annotated: Boolean(opts && opts.annotated)
                  }),
                  annotatedScreenshot: () => __ohmDispatch('browser_screenshot', {
                    ...(tabID ? { tabID } : {}),
                    annotated: true
                  }),
                  pdf: async (opts) => {
                    const res = await __ohmDispatch('browser_pdf', tabID ? { tabID } : {});
                    if (opts && typeof opts.path === 'string' && opts.path.length > 0 && res?.base64PDF) {
                      return await __ohmWritePDFArtifact(res.base64PDF, opts.path);
                    }
                    return res;
                  },
                  setViewportSize: (size) => __ohmDispatch('browser_viewport', {
                    ...(tabID ? { tabID } : {}),
                    width: Number(size?.width ?? 0),
                    height: Number(size?.height ?? 0)
                  }),
                  waitForSelector: (selector, opts) => __ohmDispatch('browser_wait', {
                    ...(tabID ? { tabID } : {}),
                    selector: String(selector ?? ''),
                    timeoutMs: Number(opts?.timeout ?? opts?.timeoutMs ?? 5000)
                  }),
                  goto: (url) => __ohmDispatch('browser_navigate', {
                    ...(tabID ? { tabID } : {}),
                    action: 'goto',
                    url: String(url ?? '')
                  }),
                  goBack: () => __ohmDispatch('browser_navigate', { ...(tabID ? { tabID } : {}), action: 'back' }),
                  goForward: () => __ohmDispatch('browser_navigate', { ...(tabID ? { tabID } : {}), action: 'forward' }),
                  reload: () => __ohmDispatch('browser_navigate', { ...(tabID ? { tabID } : {}), action: 'reload' }),
                  bringToFront: () => __ohmDispatch('browser_bring_to_front', tabID ? { tabID } : {}),
                  close: () => __ohmDispatch('browser_close', tabID ? { tabID } : {}),
                  listWebMCPTools: () => __ohmDispatch('browser_webmcp_list', tabID ? { tabID } : {}),
                  callWebMCPTool: (name, args) => __ohmDispatch('browser_webmcp_call', {
                    ...(tabID ? { tabID } : {}),
                    name: String(name ?? ''),
                    arguments: (args && typeof args === 'object') ? args : {}
                  }),
                  locator: (ref) => makeLocator(tabID, String(ref ?? '')),
                  click: (ref) => act(tabID, ref, 'click'),
                  fill: (ref, value) => act(tabID, ref, 'type', text(value)),
                  press: (ref, key) => act(tabID, ref, 'press', requireKey(key)),
                  hover: (ref) => act(tabID, ref, 'hover')
                };
                p.id = tabID ?? metadata?.id ?? null;
                p.tabID = p.id;
                p.targetId = p.id;
                return p;
              };

              globalThis.listBrowserTabs = async () => {
                const list = await __ohmDispatch('browser_tabs', {});
                return Array.isArray(list)
                  ? list.map((t) => ({ ...t, targetId: t.id, url: t.urlString }))
                  : [];
              };

              globalThis.attachBrowserTab = async (targetId) => {
                const res = await __ohmAttachTab(String(targetId ?? ''));
                currentPageTabID = res?.id || String(targetId ?? '');
                return makePage(currentPageTabID);
              };

              globalThis.attachActiveBrowserTab = async () => {
                const res = await __ohmAttachActiveTab();
                currentPageTabID = res?.id || null;
                return makePage(currentPageTabID);
              };

              globalThis.getTabByTargetId = async (targetId) => {
                const idStr = String(targetId ?? '');
                const tabs = await globalThis.listBrowserTabs();
                const found = tabs.find((t) => t.id === idStr || t.targetId === idStr);
                if (!found) return null;
                return makePage(found.id, found);
              };

              globalThis.openTab = async (url, background) => {
                const bg = Boolean(background);
                const tab = await __ohmDispatch('browser_open', { url: String(url ?? ''), background: bg });
                if (!bg || !currentPageTabID) {
                  currentPageTabID = tab?.id || currentPageTabID;
                }
                return makePage(tab?.id, tab);
              };

              globalThis.openBackgroundTab = (url) => globalThis.openTab(url, true);

              globalThis.vault = {
                list: (origin) => __ohmDispatch('vault_list', origin ? { origin: String(origin) } : {}),
                fill: (credentialID, tabID) => __ohmDispatch('vault_fill', {
                  credentialID: String(credentialID ?? ''),
                  ...(tabID ? { tabID: String(tabID) } : {})
                }),
                totp: (credentialID, tabID) => __ohmDispatch('vault_totp', {
                  credentialID: String(credentialID ?? ''),
                  ...(tabID ? { tabID: String(tabID) } : {})
                }),
                passkey: (credentialID, tabID) => __ohmDispatch('vault_passkey', {
                  credentialID: String(credentialID ?? ''),
                  ...(tabID ? { tabID: String(tabID) } : {})
                })
              };

              // Runs `fn(p)` on its own background tab once it has loaded, and closes the tab however `fn` ends. `p` always
              // means that tab, so calls never land on the tab a person is looking at.
              const ownedPage = (tabID) => {
                const p = makePage(tabID);
                p.fill = (ref, value) => act(tabID, ref, 'fill', text(value));
                p.eval = p.evaluate;
                p.text = async () => {
                  const read = await p.read();
                  const body = (Array.isArray(read?.paragraphs) ? read.paragraphs : []).join('\\n\\n');
                  if (body) return body;
                  const visible = await __ohmDispatch('browser_evaluate', { tabID, query: 'visible_text' });
                  return visible?.result ?? '';
                };
                return p;
              };
              const needsFunction = (name, fn) => {
                if (typeof fn !== 'function') throw new TypeError(`${name} needs a function, e.g. ${name}(…, (p) => p.title())`);
              };
              globalThis.withTab = async (url, fn) => {
                needsFunction('withTab', fn);
                const { id } = await __ohmOpenOwnedTab(String(url ?? ''));
                try {
                  return await fn(ownedPage(id));
                } finally {
                  await __ohmCloseOwnedTab(id);
                }
              };
              // `withTab` over many pages, four at a time. Results keep the order of `urls`; a page that fails becomes
              // `{ url, error }`, like `openAll`, so one bad page never costs the others.
              globalThis.withTabs = async (urls, fn) => {
                needsFunction('withTabs', fn);
                const list = Array.isArray(urls) ? urls.map(String) : [];
                const results = new Array(list.length);
                let next = 0;
                const worker = async () => {
                  while (next < list.length) {
                    const i = next++;
                    try {
                      results[i] = await globalThis.withTab(list[i], (p) => fn(p, list[i], i));
                    } catch (e) {
                      const error = String(e?.message ?? e);
                      // This evaluation is over; carrying on would open tabs on behalf of the next one.
                      if (error === 'Evaluation expired') throw e;
                      results[i] = { url: list[i], error };
                    }
                  }
                };
                await Promise.all(Array.from({ length: Math.min(4, list.length) }, worker));
                return results;
              };
              globalThis.openAll = (urls, opts) => __ohmDispatch('browser_open', {
                urls: Array.isArray(urls) ? urls.map(String) : [],
                returnSnapshot: opts?.returnSnapshot ?? true,
                returnRead: Boolean(opts?.returnRead)
              });
              globalThis.fetchAll = (urls, opts) => __ohmDispatch('browser_fetch', {
                urls: Array.isArray(urls) ? urls.map(String) : [String(urls ?? '')],
                ...(opts?.maxChars ? { maxChars: Number(opts.maxChars) } : {}),
                ...(opts?.maxLinks ? { maxLinks: Number(opts.maxLinks) } : {})
              });
              globalThis.readAll = (tabIDs) => __ohmDispatch('browser_read', {
                tabIDs: Array.isArray(tabIDs) ? tabIDs.map(tabIDFrom).filter(Boolean) : []
              });

              globalThis.closeTab = (tabOrID) => __ohmDispatch('browser_close', { tabID: tabIDFrom(tabOrID) || '' });

              globalThis.snapshot = (pageOrOpts, maybeOpts) => {
                if (pageOrOpts && typeof pageOrOpts === 'object' && (pageOrOpts.__isOhmPage || typeof pageOrOpts.tabID === 'string' || typeof pageOrOpts.id === 'string')) {
                  return __ohmDispatch('browser_snapshot', buildSnapshotArgs(tabIDFrom(pageOrOpts), maybeOpts));
                }
                if (typeof pageOrOpts === 'string') {
                  return __ohmDispatch('browser_snapshot', buildSnapshotArgs(pageOrOpts, maybeOpts));
                }
                return __ohmDispatch('browser_snapshot', buildSnapshotArgs(undefined, pageOrOpts));
              };

              globalThis.annotatedScreenshot = (pageOrID) => {
                const tid = tabIDFrom(pageOrID);
                return __ohmDispatch('browser_screenshot', { ...(tid ? { tabID: tid } : {}), annotated: true });
              };

              globalThis.click = (ref) => act(undefined, ref, 'click');
              globalThis.type = (ref, value) => act(undefined, ref, 'type', text(value));
              globalThis.fill = (ref, value) => act(undefined, ref, 'fill', text(value));
              globalThis.press = (ref, key) => act(undefined, ref, 'press', requireKey(key));
              globalThis.select = (ref, value) => act(undefined, ref, 'select', text(value));
              globalThis.hover = (ref) => act(undefined, ref, 'hover');
              globalThis.focus = (ref) => act(undefined, ref, 'focus');
              globalThis.scroll = (ref, direction) => act(undefined, ref, 'scroll', text(direction ?? 'down'));
              globalThis.upload = (ref, fileName, content) => act(undefined, ref, 'upload', uploadArgs(content ?? 'Sample content', { fileName: fileName ?? 'document.txt' }));
              globalThis.setInputFiles = (ref, file) => act(undefined, ref, 'upload', fileArgs(Array.isArray(file) ? file[0] : file));
              // Fetches with the active tab's cookies into ./artifacts/downloads; returns { path, byteCount, mimeType, text? }.
              globalThis.download = (url, opts) => download(opts?.tabID, url, opts);
              globalThis.batch = (actions) => __ohmDispatch('browser_batch', { actions: Array.isArray(actions) ? actions : [] });
              globalThis.navigate = (url) => __ohmDispatch('browser_navigate', { action: 'goto', url: String(url ?? '') });
              globalThis.read = () => __ohmDispatch('browser_read', {});
              globalThis.screenshot = (annotated) => __ohmDispatch('browser_screenshot', { annotated: Boolean(annotated) });

              // Mac apps outside Ohm, when the person turned computer use on: `computer('tree', { app: 'Notes' })`.
              globalThis.computer = (action, opts) => __ohmDispatch('computer', { ...(opts || {}), action: String(action ?? '') });

              // MARK: - CAPTCHA helper global (checkbox click, slider drag, bitmap OCR).
              const asBox = (value) => {
                if (Array.isArray(value) && value.length >= 4) {
                  return { x: Number(value[0]), y: Number(value[1]), width: Number(value[2]), height: Number(value[3]) };
                }
                if (value && typeof value === 'object') {
                  return {
                    x: Number(value.x ?? value.left ?? 0),
                    y: Number(value.y ?? value.top ?? 0),
                    width: Number(value.width ?? 0),
                    height: Number(value.height ?? 0)
                  };
                }
                return null;
              };

              const boxFromRef = async (tabID, ref) => {
                const snap = await __ohmDispatch('browser_snapshot', {
                  ...(tabID ? { tabID } : {}),
                  ref: String(ref),
                  interactiveOnly: true
                });
                const list = Array.isArray(snap?.refs) ? snap.refs : [];
                const match = list.find((r) => r && r.raw === String(ref)) || list[0];
                return match ? asBox(match.rect) : null;
              };

              const resolveBox = async (tabID, bounds) => {
                if (typeof bounds === 'string' && bounds.length > 0) return await boxFromRef(tabID, bounds);
                return asBox(bounds);
              };

              globalThis.captcha = {
                // Checkbox widget: click the left-center of the widget bounds (where the box sits).
                click: async (pageOrID, bounds) => {
                  const tabID = tabIDFrom(pageOrID);
                  const box = await resolveBox(tabID, bounds);
                  if (box && Number.isFinite(box.x) && Number.isFinite(box.y)) {
                    const inset = Number.isFinite(box.width) && box.width > 0
                      ? Math.min(box.width * 0.12, 24)
                      : 12;
                    return __ohmDispatch('browser_click_point', {
                      ...(tabID ? { tabID } : {}),
                      x: box.x + inset,
                      y: box.y + (Number.isFinite(box.height) ? box.height / 2 : 0)
                    });
                  }
                  const snap = await __ohmDispatch('browser_snapshot', { ...(tabID ? { tabID } : {}), interactiveOnly: true });
                  const first = (Array.isArray(snap?.refs) ? snap.refs : [])[0];
                  return __ohmDispatch('browser_act', {
                    ...(tabID ? { tabID } : {}),
                    ref: String(first?.raw ?? ''),
                    action: 'click'
                  });
                },

                drag: async (pageOrID, from, to, opts) => {
                  const tabID = tabIDFrom(pageOrID);
                  const a = asBox(from) ?? { x: 0, y: 0, width: 0, height: 0 };
                  const b = asBox(to) ?? { x: 0, y: 0, width: 0, height: 0 };
                  return __ohmDispatch('browser_drag_point', {
                    ...(tabID ? { tabID } : {}),
                    fromX: a.x,
                    fromY: a.y,
                    toX: b.x,
                    toY: b.y,
                    steps: Number(opts?.steps ?? 20),
                    settleMs: Number(opts?.settleMs ?? 1500)
                  });
                },

                readText: async (pageOrID, bounds) => {
                  const tabID = tabIDFrom(pageOrID);
                  const box = await resolveBox(tabID, bounds);
                  const args = { ...(tabID ? { tabID } : {}) };
                  if (box && Number.isFinite(box.width) && Number.isFinite(box.height)
                      && box.width > 0 && box.height > 0) {
                    args.x = box.x;
                    args.y = box.y;
                    args.width = box.width;
                    args.height = box.height;
                  }
                  const result = await __ohmDispatch('browser_ocr', args);
                  return result?.text ?? null;
                },

                // Read-only: { kind, ref, rect } of the interstitial challenge, or null.
                detect: async (pageOrID) => {
                  const tabID = tabIDFrom(pageOrID);
                  const result = await __ohmDispatch('browser_challenge', { ...(tabID ? { tabID } : {}) });
                  return result?.challenge ?? null;
                }
              };
              globalThis.memorySearch = (query, limit) => __ohmDispatch('memory_search', { query: String(query ?? ''), limit: limit === undefined ? 10 : Number(limit) });
              globalThis.historySearch = (query, opts) => __ohmDispatch('history_search', {
                query: String(query ?? ''), ...(opts?.domain ? { domain: String(opts.domain) } : {}),
                ...(opts?.limit ? { limit: Number(opts.limit) } : {})
              });
              globalThis.skillsList = () => __ohmDispatch('skills_list', {});
              globalThis.skillsShow = (name) => __ohmDispatch('skills_show', { name: String(name ?? '') });

              // Live `page`/`tabs` getters; a top-level `const page = …` / `const tabs = …` (rewritten to a
              // globalThis assignment) replaces the getter with the user's value instead of silently dropping it.
              const liveGlobal = (name, get) => Object.defineProperty(globalThis, name, {
                configurable: true,
                enumerable: true,
                get,
                set: (value) => Object.defineProperty(globalThis, name, {
                  value, writable: true, configurable: true, enumerable: true
                })
              });
              liveGlobal('page', () => makePage(currentPageTabID));
              liveGlobal('tabs', () => globalThis.listBrowserTabs());
            })();
            """)
    }

    private func describeException(
        _ exception: JSValue,
        in jsCtx: JSContext,
        terminateFlag: TerminateFlag,
        pollLimit: Double
    ) -> String {
        let raw = runWithExecutionLimit(in: jsCtx, terminateFlag: terminateFlag, pollLimit: pollLimit) {
            exception.toString() ?? "Unknown JS exception"
        }
        if jsCtx.exception != nil {
            jsCtx.exception = nil
            return terminateFlag.shouldStop() ? Self.terminationMessage : "Unknown JS exception"
        }
        return SecretRedactor.redact(raw)
    }

    private func runWithExecutionLimit<T>(
        in jsCtx: JSContext,
        terminateFlag: TerminateFlag,
        pollLimit: Double,
        _ work: () -> T
    ) -> T {
        let isOutermost = executionLimitDepth == 0
        executionLimitDepth += 1
        defer { executionLimitDepth -= 1 }
        guard isOutermost else {
            return work()
        }
        let groupRef = JSContextGetGroup(jsCtx.jsGlobalContextRef)
        return withExtendedLifetime(terminateFlag) {
            let flagPtr = Unmanaged.passUnretained(terminateFlag).toOpaque()
            jscSetExecutionTimeLimit?(groupRef, pollLimit, jscTerminateCallback, flagPtr)
            defer { jscClearExecutionTimeLimit?(groupRef) }
            return work()
        }
    }

    private func makePromise(
        token: REPLEvaluationToken?,
        operation: @escaping @Sendable () async throws -> String
    ) -> JSValue {
        let ctx = box.context
        let queue = self.queue
        let pollLimit = min(self.timeoutSeconds, 0.05)
        return JSValue(newPromiseIn: ctx) { [weak self] resolve, reject in
            let resolveBox = UncheckedJSValueBox(resolve)
            let rejectBox = UncheckedJSValueBox(reject)
            guard let token, !token.isRevoked else {
                let errVal = JSValue(newErrorFromMessage: "Evaluation expired", in: ctx)
                rejectBox.value?.call(withArguments: [errVal as Any])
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
                    queue.async { [weak self] in
                        guard let self,
                            !token.isRevoked,
                            self.activeEvaluationToken === token,
                            let terminateFlag = self.activeTerminateFlag
                        else { return }
                        let parsed = Self.parseJSONIntoJSValue(jsonString, in: ctx)
                        self.runWithExecutionLimit(
                            in: ctx, terminateFlag: terminateFlag, pollLimit: pollLimit
                        ) {
                            _ = resolveBox.value?.call(withArguments: [parsed])
                        }
                        if ctx.exception != nil {
                            ctx.exception = nil
                            if token.isRevoked || terminateFlag.shouldStop(),
                                self.activeEvaluationToken === token
                            {
                                self.activeEvaluationToken = nil
                                self.activeTerminateFlag = nil
                            }
                        }
                    }
                } catch {
                    let msg = (token.isRevoked || Task.isCancelled) ? "Evaluation expired" : "\(error)"
                    queue.async { [weak self] in
                        guard let self,
                            !token.isRevoked,
                            self.activeEvaluationToken === token,
                            let terminateFlag = self.activeTerminateFlag
                        else { return }
                        let errVal = JSValue(newErrorFromMessage: msg, in: ctx)
                        self.runWithExecutionLimit(
                            in: ctx, terminateFlag: terminateFlag, pollLimit: pollLimit
                        ) {
                            _ = rejectBox.value?.call(withArguments: [errVal as Any])
                        }
                        if ctx.exception != nil {
                            ctx.exception = nil
                            if token.isRevoked || terminateFlag.shouldStop(),
                                self.activeEvaluationToken === token
                            {
                                self.activeEvaluationToken = nil
                                self.activeTerminateFlag = nil
                            }
                        }
                    }
                }
            }
            if !launched {
                let errVal = JSValue(newErrorFromMessage: "Evaluation expired", in: ctx)
                rejectBox.value?.call(withArguments: [errVal as Any])
            }
        }
    }

    // MARK: - Helpers

    /// Top-level `const/let/var name =` become `globalThis` assignments so bindings persist and re-running a
    /// snippet doesn't redeclare them. A plain script then runs as-is (its completion value is the result);
    /// one with top-level `await` or `return` runs in an async function that returns its trailing expression.
    /// Every rewrite is syntax-checked, so the first one that parses wins; when none does, the plain async form
    /// runs so the SyntaxError names the real mistake rather than the top-level `return` or `await`.
    static func prepareScript(_ raw: String, in ctx: JSContext) -> String {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "undefined" }
        let body = hoistTopLevelDeclarations(raw)
        if hasValidSyntax(body, in: ctx) { return body }

        var core = body.trimmingCharacters(in: .whitespacesAndNewlines)
        while core.hasSuffix(";") { core = String(core.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
        let units = Array(core.utf16)
        let breaks = topLevelBreaks(units)
        // Try the longest trailing expression first: the whole body, then after the last `;`, then the last line.
        let splits =
            [-1]
            + Set(
                [
                    breaks.last { units[$0] == semicolon },
                    breaks.last { units[$0] == newline },
                ].compactMap { $0 }
            ).sorted()
        let returning = splits.compactMap { split -> String? in
            let head = String(decoding: units[..<(split + 1)], as: UTF16.self)
            let tail = String(decoding: units[(split + 1)...], as: UTF16.self).trimmingCharacters(
                in: .whitespacesAndNewlines)
            let declares = ["function", "async function", "class", "{"].contains { tail.hasPrefix($0) }
            return tail.isEmpty || declares ? nil : "\(head)\nreturn (\(tail)\n);"
        }
        let wrapped = (returning + [body]).map { "(async () => {\n\($0)\n})()" }
        return wrapped.first { hasValidSyntax($0, in: ctx) } ?? wrapped[wrapped.count - 1]
    }

    private static let terminationMessage = "JavaScript execution terminated."
    private static let semicolon = UInt16(UInt8(ascii: ";"))
    private static let newline = UInt16(UInt8(ascii: "\n"))
    private static let topLevelDeclaration = try! NSRegularExpression(
        pattern: #"[ \t]*(?:const|let|var)[ \t]+(?=[A-Za-z_$][A-Za-z0-9_$]*[ \t]*=(?!=))"#
    )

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

    /// UTF-16 offsets of every `;` and newline outside brackets, strings, regex literals, and comments: where
    /// top-level statements can end.
    static func topLevelBreaks(_ s: [UInt16]) -> [Int] {
        func ascii(_ c: Unicode.Scalar) -> UInt16 { UInt16(c.value) }
        var breaks: [Int] = []
        var depth = 0
        var i = 0
        var previous: Int?  // Last code unit outside whitespace and comments; decides whether `/` opens a regex.
        while i < s.count {
            let start = i
            switch s[i] {
            case ascii("\""), ascii("'"), ascii("`"):
                let quote = s[i]
                i += 1
                while i < s.count, s[i] != quote { i += s[i] == ascii("\\") ? 2 : 1 }
            case ascii("/") where i + 1 < s.count && s[i + 1] == ascii("/"):
                while i + 1 < s.count, s[i + 1] != newline { i += 1 }
            case ascii("/") where i + 1 < s.count && s[i + 1] == ascii("*"):
                i += 2
                while i + 1 < s.count, !(s[i] == ascii("*") && s[i + 1] == ascii("/")) { i += 1 }
                i += 1
            case ascii("/") where slashStartsRegex(s, previous: previous):
                var inClass = false
                i += 1
                while i < s.count, s[i] != newline, inClass || s[i] != ascii("/") {
                    if s[i] == ascii("\\") {
                        i += 1
                    } else if s[i] == ascii("[") {
                        inClass = true
                    } else if s[i] == ascii("]") {
                        inClass = false
                    }
                    i += 1
                }
            case ascii("("), ascii("["), ascii("{"):
                depth += 1
            case ascii(")"), ascii("]"), ascii("}"):
                depth = max(0, depth - 1)
            case semicolon, newline:
                if depth == 0 { breaks.append(i) }
            default:
                break
            }
            let isComment =
                s[start] == ascii("/") && start + 1 < s.count && [ascii("/"), ascii("*")].contains(s[start + 1])
            if !isComment, ![ascii(" "), ascii("\t"), ascii("\r"), newline].contains(s[start]) {
                previous = min(i, s.count - 1)
            }
            i += 1
        }
        return breaks
    }

    /// A `/` opens a regex at the start, after an operator or opening punctuation, or after a keyword such as
    /// `return`; after a value (identifier, number, `)`, `]`, string) it divides.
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
        let word = String(decoding: s[wordStart...previous], as: UTF16.self)
        return [
            "return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "throw", "case", "do", "else",
            "yield", "await",
        ].contains(word)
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
        guard let data = jsonString.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else {
            return JSValue(object: jsonString, in: ctx)
        }
        return JSValue(object: obj, in: ctx)
    }

    private static func serializeJSValue(_ value: JSValue?, in ctx: JSContext) -> String {
        guard let value, !value.isUndefined else { return "null" }
        if value.isNull { return "null" }
        if value.isBoolean { return value.toBool() ? "true" : "false" }
        if value.isNumber {
            return value.toNumber().stringValue
        }
        if value.isString {
            if let str = value.toString(),
                let data = try? JSONSerialization.data(withJSONObject: [str]),
                let arr = String(data: data, encoding: .utf8),
                arr.count >= 2
            {
                return String(arr.dropFirst().dropLast())
            }
            return "\"\""
        }
        let jsonFunc = ctx.objectForKeyedSubscript("JSON")?.objectForKeyedSubscript("stringify")
        if let stringified = jsonFunc?.call(withArguments: [value]),
            stringified.isString,
            let s = stringified.toString()
        {
            return s
        }
        return value.toString() ?? "null"
    }

    private static func formatLogValue(_ value: JSValue, in ctx: JSContext) -> String {
        if value.isString { return value.toString() ?? "" }
        if value.isUndefined { return "undefined" }
        if value.isNull { return "null" }
        if value.isObject {
            return serializeJSValue(value, in: ctx)
        }
        return value.toString() ?? ""
    }

    private static func redactedResult(valueJSON: String, logs: [String]) -> JSREPLResult {
        let safeJSON: String
        if let data = valueJSON.data(using: .utf8),
            let scrubbedData = SecretRedactor.redactStrings(inJSON: data),
            let scrubbedString = String(data: scrubbedData, encoding: .utf8)
        {
            safeJSON = scrubbedString
        } else {
            safeJSON = SecretRedactor.redact(valueJSON)
        }
        let safeLogs = logs.map { SecretRedactor.redact($0) }
        return JSREPLResult(valueJSON: safeJSON, logs: safeLogs)
    }

    private static func encodeArgs(_ dict: [String: Any]) -> String {
        OhmJSON.string(dict)
    }
}

private final class UncheckedJSValueBox: @unchecked Sendable {
    let value: JSValue?
    init(_ value: JSValue?) { self.value = value }
}
