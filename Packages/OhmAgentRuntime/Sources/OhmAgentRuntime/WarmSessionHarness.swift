import Darwin
import Foundation
import Synchronization

struct MCPSpec: Sendable {
    let command: String
    let args: [String]
    let nonce: String?

    init?(command: String, baseArgs: [String], socketPath: String?, nonce: String?) {
        guard let socketPath, !socketPath.isEmpty else { return nil }
        var args = baseArgs + ["--socket", socketPath]
        let cleanNonce = nonce?.isEmpty == false ? nonce : nil
        if let cleanNonce { args += ["--nonce", cleanNonce] }
        self.command = command
        self.args = args
        self.nonce = cleanNonce
    }

    var env: [String: String] { nonce.map { ["OHM_MCP_NONCE": $0] } ?? [:] }
    var envEntries: [[String: String]] { nonce.map { [["name": "OHM_MCP_NONCE", "value": $0]] } ?? [] }
}

protocol WarmSessionKey: Equatable, Sendable {
    var process: HarnessProcessIdentity { get }
}

/// An agent process that outlives the turn it was started for, so the next one skips its startup.
protocol WarmAgentSession: Sendable {
    associatedtype Key: WarmSessionKey
    var key: Key { get }
    var child: SubprocessLifecycle.PersistentChild { get }
    var configDirectory: URL? { get }
    var readBuffer: LineBuffer { get set }
}

extension WarmAgentSession {
    var configDirectory: URL? { nil }
    var isRunning: Bool { SubprocessLifecycle.isRunning(child.pid) }
    func end() {
        SubprocessLifecycle.closeAndReap(child)
        if let configDirectory { SubprocessLifecycle.removePrivateTempDir(configDirectory) }
    }
}

/// Routes events from one live transport turn to whichever stream currently owns it (for example after `turn/steer`).
final class SteerableEventSink: Sendable {
    private let current: Mutex<AsyncStream<HarnessEvent>.Continuation>
    init(_ continuation: AsyncStream<HarnessEvent>.Continuation) { current = Mutex(continuation) }
    func yield(_ event: HarnessEvent) { current.withLock { _ = $0.yield(event) } }
    func swap(to next: AsyncStream<HarnessEvent>.Continuation) {
        let previous = current.withLock { state -> AsyncStream<HarnessEvent>.Continuation in
            let old = state
            state = next
            return old
        }
        previous.finish()
    }
    func finish() { current.withLock { $0.finish() } }
}

/// A turn an interrupt or live steer can reach: its process, and what to write there once the agent has named the turn.
final class InterruptibleTurn: Sendable {
    private enum SteerProtocol: Sendable {
        case codex(threadID: String, turnID: String)
        case prompt(sessionID: String, metaJSON: Data?, guardSlashCommands: Bool)
        case claude(onSteer: @Sendable () -> Void)
    }
    private struct SteerTarget {
        let proto: SteerProtocol
        let sink: SteerableEventSink
    }
    private struct PendingSteer {
        var seq: Int = 0
        var target: SteerTarget?
        var waiting: [String: CheckedContinuation<Bool, Never>] = [:]
        // ACP prompt steering state.
        var activePromptID: String?
        var promptStarted = false
        var promptStartWaiters: [CheckedContinuation<Bool, Never>] = []
        var promptMetaFallbacks: [String: (id: String, line: Data)] = [:]
        var needsOutputReset = false
        // Claude Code stream-json steering state.
        var wasSteered = false
        var allSteerUUIDs: Set<String> = []
        var pendingClaudeSteers: Set<String> = []
    }
    private enum State {
        case starting
        case running(stop: Data)
        case interrupted(stop: Data)
        case settled(wasInterrupted: Bool)
        var wasInterrupted: Bool {
            switch self {
            case .interrupted, .settled(wasInterrupted: true): true
            case .starting, .running, .settled(wasInterrupted: false): false
            }
        }
        var isRunning: Bool {
            if case .running = self { true } else { false }
        }
    }
    private let inWriteFD: Int32
    private let state = Mutex(State.starting)
    private let steerState = Mutex(PendingSteer())
    init(child: SubprocessLifecycle.PersistentChild) { inWriteFD = child.inWriteFD }
    var isReadyOrSettled: Bool { state.withLock { if case .starting = $0 { false } else { true } } }
    var wasInterrupted: Bool { state.withLock(\.wasInterrupted) }
    var wasSteered: Bool { steerState.withLock(\.wasSteered) }
    var hasPendingClaudeSteers: Bool { steerState.withLock { !$0.pendingClaudeSteers.isEmpty } }
    func isSteerUUID(_ uuid: String) -> Bool { steerState.withLock { $0.allSteerUUIDs.contains(uuid) } }
    func allowInterrupt(_ message: [String: Any]) {
        guard let line = SubprocessLifecycle.jsonLine(message) else { return }
        state.withLock { if case .starting = $0 { $0 = .running(stop: line) } }
    }
    func allowSteer(threadID: String, turnID: String, sink: SteerableEventSink) {
        steerState.withLock {
            $0.target = SteerTarget(proto: .codex(threadID: threadID, turnID: turnID), sink: sink)
        }
    }
    func allowPromptSteer(
        sessionID: String, initialPromptID: String, metaJSON: Data?, guardSlashCommands: Bool,
        sink: SteerableEventSink
    ) {
        steerState.withLock {
            $0.target = SteerTarget(
                proto: .prompt(sessionID: sessionID, metaJSON: metaJSON, guardSlashCommands: guardSlashCommands),
                sink: sink)
            $0.activePromptID = initialPromptID
        }
    }
    func allowClaudeSteer(sink: SteerableEventSink, onSteer: @escaping @Sendable () -> Void) {
        steerState.withLock { $0.target = SteerTarget(proto: .claude(onSteer: onSteer), sink: sink) }
    }
    /// Marks that the ACP agent began working on the initial prompt, releasing any queued steer.
    func markPromptStarted() {
        let waiters = steerState.withLock { steer -> [CheckedContinuation<Bool, Never>] in
            guard !steer.promptStarted else { return [] }
            steer.promptStarted = true
            let pending = steer.promptStartWaiters
            steer.promptStartWaiters.removeAll()
            return pending
        }
        for waiter in waiters { waiter.resume(returning: true) }
    }
    func takeOutputReset() -> Bool {
        steerState.withLock { steer in
            guard steer.needsOutputReset else { return false }
            steer.needsOutputReset = false
            return true
        }
    }
    /// Returns true when `responseID` belongs to the currently active ACP prompt.
    func isActivePromptResponse(_ responseID: String) -> Bool {
        steerState.withLock { $0.activePromptID == nil || $0.activePromptID == responseID }
    }
    /// If `responseID` was a `_meta`-marked steer rejected with `-32600`, returns a plain retry line and activates it.
    func consumePromptMetaFallback(for responseID: String, errorCode: Int?) -> Data? {
        guard errorCode == -32600, state.withLock(\.isRunning) else {
            steerState.withLock { _ = $0.promptMetaFallbacks.removeValue(forKey: responseID) }
            return nil
        }
        return steerState.withLock { steer in
            guard let fallback = steer.promptMetaFallbacks.removeValue(forKey: responseID),
                steer.activePromptID == responseID
            else { return nil }
            steer.activePromptID = fallback.id
            return fallback.line
        }
    }
    /// Records that Claude started or finished reading `uuid` from `pendingClaudeSteers`.
    func acknowledgeClaudeSteer(_ uuid: String) -> Bool {
        steerState.withLock { $0.pendingClaudeSteers.remove(uuid) != nil }
    }
    func resolveSteer(id: String, accepted: Bool) -> Bool {
        let continuation = steerState.withLock { $0.waiting.removeValue(forKey: id) }
        guard let continuation else { return false }
        continuation.resume(returning: accepted)
        return true
    }
    func steer(prompt: String) async -> AsyncStream<HarnessEvent>? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, state.withLock(\.isRunning),
            let target = steerState.withLock(\.target)
        else { return nil }
        switch target.proto {
        case .codex(let threadID, let turnID):
            return await steerCodex(prompt: trimmed, threadID: threadID, turnID: turnID, sink: target.sink)
        case .prompt(let sessionID, let metaJSON, let guardSlashCommands):
            return await steerWithPrompt(
                prompt: trimmed, sessionID: sessionID, metaJSON: metaJSON, guardSlashCommands: guardSlashCommands,
                sink: target.sink)
        case .claude(let onSteer):
            return steerClaude(prompt: trimmed, sink: target.sink, onSteer: onSteer)
        }
    }
    private func steerCodex(
        prompt: String, threadID: String, turnID: String, sink: SteerableEventSink
    ) async -> AsyncStream<HarnessEvent>? {
        let prepared: (id: String, line: Data)? = steerState.withLock { steer in
            steer.seq &+= 1
            let id = "ohm-steer-\(steer.seq)"
            let payload: [String: Any] = [
                "jsonrpc": "2.0", "id": id, "method": "turn/steer",
                "params": [
                    "threadId": threadID,
                    "expectedTurnId": turnID,
                    "input": [["type": "text", "text": prompt]],
                ],
            ]
            guard let line = SubprocessLifecycle.jsonLine(payload) else { return nil }
            return (id, line)
        }
        guard let prepared else { return nil }
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            _ = self?.resolveSteer(id: prepared.id, accepted: false)
        }
        let accepted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            guard state.withLock(\.isRunning) else {
                continuation.resume(returning: false)
                return
            }
            steerState.withLock { $0.waiting[prepared.id] = continuation }
            if !PrivateFile.writeAll(prepared.line, to: inWriteFD) {
                _ = resolveSteer(id: prepared.id, accepted: false)
            }
        }
        timeoutTask.cancel()
        guard accepted, state.withLock(\.isRunning) else { return nil }
        return swapSink(sink)
    }
    private func steerWithPrompt(
        prompt: String, sessionID: String, metaJSON: Data?, guardSlashCommands: Bool, sink: SteerableEventSink
    ) async -> AsyncStream<HarnessEvent>? {
        // agy accepts concurrent prompts in any order, so wait until the initial prompt has started working.
        let started = await waitForPromptStart(timeout: .seconds(10))
        guard started, state.withLock(\.isRunning) else { return nil }
        let text =
            guardSlashCommands && prompt.drop(while: \.isWhitespace).hasPrefix("/")
            ? "## User Request\n\(prompt)" : prompt
        var nextContinuation: AsyncStream<HarnessEvent>.Continuation?
        let stream = AsyncStream<HarnessEvent> { nextContinuation = $0 }
        guard let nextContinuation else { return nil }
        let meta = metaJSON.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let written: Bool = steerState.withLock { steer in
            guard state.withLock(\.isRunning), steer.activePromptID != nil else { return false }
            steer.seq &+= 1
            let id = "ohm-steer-\(steer.seq)"
            var params: [String: Any] = ["sessionId": sessionID, "prompt": [["type": "text", "text": text]]]
            let plainParams = params
            if let meta { params["_meta"] = meta }
            guard
                let line = SubprocessLifecycle.jsonLine([
                    "jsonrpc": "2.0", "id": id, "method": "session/prompt", "params": params,
                ])
            else { return false }
            let previousID = steer.activePromptID
            let previousFallback = steer.promptMetaFallbacks
            steer.activePromptID = id
            steer.wasSteered = true
            steer.needsOutputReset = true
            if meta != nil {
                let plainID = "\(id)-plain"
                if let plainLine = SubprocessLifecycle.jsonLine([
                    "jsonrpc": "2.0", "id": plainID, "method": "session/prompt", "params": plainParams,
                ]) {
                    steer.promptMetaFallbacks[id] = (plainID, plainLine)
                }
            }
            guard PrivateFile.writeAll(line, to: inWriteFD) else {
                steer.activePromptID = previousID
                steer.promptMetaFallbacks = previousFallback
                return false
            }
            sink.swap(to: nextContinuation)
            return true
        }
        return written ? stream : nil
    }
    private func steerClaude(
        prompt: String, sink: SteerableEventSink, onSteer: @Sendable () -> Void
    ) -> AsyncStream<HarnessEvent>? {
        var nextContinuation: AsyncStream<HarnessEvent>.Continuation?
        let stream = AsyncStream<HarnessEvent> { nextContinuation = $0 }
        guard let nextContinuation else { return nil }
        let uuid = UUID().uuidString
        let payload: [String: Any] = [
            "type": "user", "uuid": uuid, "priority": "next",
            "message": ["role": "user", "content": prompt],
        ]
        guard let line = SubprocessLifecycle.jsonLine(payload) else { return nil }
        // Register before writing so a concurrent result line sees the pending steer before settling.
        let written: Bool = steerState.withLock { steer in
            guard state.withLock(\.isRunning), steer.target != nil else { return false }
            steer.allSteerUUIDs.insert(uuid)
            steer.pendingClaudeSteers.insert(uuid)
            steer.wasSteered = true
            guard PrivateFile.writeAll(line, to: inWriteFD) else {
                steer.pendingClaudeSteers.remove(uuid)
                steer.allSteerUUIDs.remove(uuid)
                return false
            }
            sink.swap(to: nextContinuation)
            return true
        }
        guard written else { return nil }
        onSteer()
        return stream
    }
    private func waitForPromptStart(timeout: Duration) async -> Bool {
        if steerState.withLock(\.promptStarted) { return true }
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.cancelPromptStartWaiters()
        }
        let started = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let already = steerState.withLock { steer -> Bool in
                if steer.promptStarted { return true }
                guard state.withLock(\.isRunning) else { return false }
                steer.promptStartWaiters.append(continuation)
                return false
            }
            if already {
                continuation.resume(returning: true)
                return
            }
            if !state.withLock(\.isRunning) { cancelPromptStartWaiters() }
        }
        timeoutTask.cancel()
        return started
    }
    private func cancelPromptStartWaiters() {
        let waiters = steerState.withLock { steer -> [CheckedContinuation<Bool, Never>] in
            let pending = steer.promptStartWaiters
            steer.promptStartWaiters.removeAll()
            return pending
        }
        for waiter in waiters { waiter.resume(returning: false) }
    }
    private func swapSink(_ sink: SteerableEventSink) -> AsyncStream<HarnessEvent>? {
        var nextContinuation: AsyncStream<HarnessEvent>.Continuation?
        let stream = AsyncStream<HarnessEvent> { nextContinuation = $0 }
        guard let nextContinuation else { return nil }
        sink.swap(to: nextContinuation)
        return stream
    }
    func interrupt() -> Bool {
        let line = state.withLock { state -> Data? in
            switch state {
            case .running(let line), .interrupted(let line):
                state = .interrupted(stop: line)
                return line
            case .starting, .settled: return nil
            }
        }
        let (pending, startWaiters) = steerState.withLock {
            steer -> ([CheckedContinuation<Bool, Never>], [CheckedContinuation<Bool, Never>]) in
            let waiting = Array(steer.waiting.values)
            let start = steer.promptStartWaiters
            steer.waiting.removeAll()
            steer.promptStartWaiters.removeAll()
            steer.promptMetaFallbacks.removeAll()
            steer.pendingClaudeSteers.removeAll()
            return (waiting, start)
        }
        for continuation in pending + startWaiters { continuation.resume(returning: false) }
        return line.map { PrivateFile.writeAll($0, to: inWriteFD) } ?? false
    }
    func settle() {
        state.withLock { $0 = .settled(wasInterrupted: $0.wasInterrupted) }
        let (pending, startWaiters) = steerState.withLock {
            steer -> ([CheckedContinuation<Bool, Never>], [CheckedContinuation<Bool, Never>]) in
            let waiting = Array(steer.waiting.values)
            let start = steer.promptStartWaiters
            steer.waiting.removeAll()
            steer.promptStartWaiters.removeAll()
            steer.promptMetaFallbacks.removeAll()
            steer.pendingClaudeSteers.removeAll()
            steer.activePromptID = nil
            steer.target = nil
            return (waiting, start)
        }
        for continuation in pending + startWaiters { continuation.resume(returning: false) }
    }
}

/// A job of an agent's, and what to write to the agent to end it.
struct HarnessBackgroundJob: Sendable, Equatable {
    var task: HarnessPendingBackgroundTask
    var stop: Data?

    init(
        id: String, title: String?, kind: String, startedAt: Date = Date(),
        command: String? = nil, output: String? = nil, stop: [String: Any]?
    ) {
        let title = SubprocessLifecycle.sanitizedNonEmpty(title) ?? "Background command"
        task = HarnessPendingBackgroundTask(
            id: id, title: title, kind: kind, startedAt: startedAt,
            command: SubprocessLifecycle.sanitizedNonEmpty(command),
            output: SubprocessLifecycle.sanitizedNonEmpty(output))
        self.stop = stop.flatMap(SubprocessLifecycle.jsonLine)
    }
}

/// The jobs an agent runs on past its turns, and how the ones that ended reach its chat.
///
/// Some agents tell of a job as it goes to the background. With the others, a call still out as its turn ends is one.
/// An agent that answers an ended job unasked does so in a turn no one sees or can stop. Here that turn is cut short as
/// it begins and the chat is woken instead, so the job is answered once, where the person can follow it.
final class HarnessBackgroundTasks: Sendable {
    // MARK: - Types

    private struct State {
        var observer: HarnessBackgroundTaskObserver?
        var child: SubprocessLifecycle.PersistentChild?
        var isParked = false
        /// The turn's calls that are still out, and may outlive it.
        var calls: [HarnessBackgroundJob] = []
        var running: [HarnessBackgroundJob] = []
        /// Jobs stopped here, which the agent may still list or tell of.
        var stopped: Set<String> = []
        /// Jobs that ended and that the agent has yet to take up, and whether the chat was already woken for them.
        var ended: [(completion: HarnessBackgroundTaskCompletion, isTold: Bool)] = []
        /// What waits for a prompt to be written whole, while one is.
        var held: [Data]?

        /// The ended jobs the chat has yet to be woken for, which it now is.
        mutating func takeUntold() -> [HarnessBackgroundTaskCompletion] {
            defer { for index in ended.indices { ended[index].isTold = true } }
            return ended.filter { !$0.isTold }.map(\.completion)
        }
    }

    // MARK: - Variables

    private let state = Mutex(State())
    private let answersEndedJobs: Bool
    private let stopsTogether: Bool

    var running: [HarnessPendingBackgroundTask] { state.withLock { $0.running.map(\.task) } }
    var hasCallOut: Bool { state.withLock { !$0.calls.isEmpty } }

    // MARK: - Initializers

    /// `answersEndedJobs` says the agent takes up a job that ended by itself, in this turn or one of its own.
    /// `stopsTogether` says its one way to stop a job stops everything it runs.
    init(answersEndedJobs: Bool = false, stopsTogether: Bool = false) {
        self.answersEndedJobs = answersEndedJobs
        self.stopsTogether = stopsTogether
    }

    // MARK: - Actions - Session

    /// A turn is about to write its prompt to `child`.
    func beginPrompt(to child: SubprocessLifecycle.PersistentChild) {
        state.withLock {
            $0.child = child
            $0.isParked = false
            $0.calls = []
            $0.held = []
            if !answersEndedJobs { $0.ended = [] }
        }
    }

    func finishPrompt() {
        state.withLock { state in
            let held = state.held ?? []
            state.held = nil
            for line in held { Self.write(line, in: &state) }
        }
    }

    /// The turn in `child` is over, and what it left out goes on as jobs.
    func park(_ child: SubprocessLifecycle.PersistentChild) {
        let untold = change { state in
            state.child = child
            state.isParked = true
            state.running += state.calls
            state.calls = []
            return answersEndedJobs ? [] : state.takeUntold()
        }
        wake(for: untold)
    }

    /// Forgets what `child` ran. Called before its session closes, whose descriptors nothing here uses after that.
    func detach(from child: SubprocessLifecycle.PersistentChild) {
        change { state in
            guard state.child?.pid == child.pid else { return }
            state = State(observer: state.observer)
        }
    }

    // MARK: - Actions - Jobs

    func began(_ job: HarnessBackgroundJob) { change { Self.add(job, to: \.running, in: &$0) } }

    /// A call that is a job only once it outlives its turn. One heard before any prompt is of a chat's past, which an
    /// agent repeats as it loads it.
    func callBegan(_ job: HarnessBackgroundJob) {
        change { state in
            guard state.child != nil else { return }
            Self.add(job, to: state.isParked ? \.running : \.calls, in: &state)
        }
    }

    private static func add(
        _ job: HarnessBackgroundJob, to list: WritableKeyPath<State, [HarnessBackgroundJob]>, in state: inout State
    ) {
        guard !state.stopped.contains(job.task.id) else { return }
        for known in [\State.running, \State.calls] {
            guard let index = state[keyPath: known].firstIndex(where: { $0.task.id == job.task.id }) else { continue }
            if let stop = job.stop { state[keyPath: known][index].stop = stop }
            let existing = state[keyPath: known][index].task
            let command = job.task.command ?? existing.command
            let output = job.task.output ?? existing.output
            if command != existing.command || output != existing.output {
                state[keyPath: known][index].task = HarnessPendingBackgroundTask(
                    id: existing.id, title: existing.title, kind: existing.kind, startedAt: existing.startedAt,
                    command: command, output: output)
            }
            return
        }
        state[keyPath: list].append(job)
    }

    /// Takes `jobs` as every job there is.
    func reconcile(with jobs: [HarnessBackgroundJob]) {
        change { state in
            state.running = jobs.filter { !state.stopped.contains($0.task.id) }.map { job in
                guard let existing = state.running.first(where: { $0.task.id == job.task.id }) else { return job }
                var merged = existing
                if let command = job.task.command, existing.task.command == nil {
                    merged.task = HarnessPendingBackgroundTask(
                        id: existing.task.id, title: existing.task.title, kind: existing.task.kind,
                        startedAt: existing.task.startedAt, command: command, output: existing.task.output)
                }
                return merged
            }
        }
    }

    /// Updates a job's title, command, or live output tail without changing its identity.
    func update(id: String, title: String? = nil, command: String? = nil, appendingOutput chunk: String? = nil) {
        change { state in
            for list in [\State.running, \State.calls] {
                guard let index = state[keyPath: list].firstIndex(where: { $0.task.id == id }) else { continue }
                let old = state[keyPath: list][index].task
                let nextTitle = SubprocessLifecycle.sanitizedNonEmpty(title) ?? old.title
                let nextCommand = SubprocessLifecycle.sanitizedNonEmpty(command) ?? old.command
                let nextOutput: String?
                if let chunk, !chunk.isEmpty {
                    let combined = (old.output ?? "") + chunk
                    nextOutput = combined.count > 8_192 ? String(combined.suffix(8_192)) : combined
                } else {
                    nextOutput = old.output
                }
                if nextTitle != old.title || nextCommand != old.command || nextOutput != old.output {
                    state[keyPath: list][index].task = HarnessPendingBackgroundTask(
                        id: old.id, title: nextTitle, kind: old.kind, startedAt: old.startedAt,
                        command: nextCommand, output: nextOutput)
                }
                return
            }
        }
    }

    /// Drops the jobs `isGone` picks, which ended without a word.
    func forget(where isGone: (HarnessPendingBackgroundTask) -> Bool) {
        change { $0.running.removeAll { isGone($0.task) } }
    }

    /// Job or call `id` ended, as `summary` says, or its exit code and the end of its `output`. The agent never takes up
    /// one that was `wasStopped`, so only an idle chat is told of it; `suppressWake` drops the completion notice even
    /// while idle. Answers whether it was a job, whose turn was over before.
    @discardableResult
    func ended(
        _ id: String, outcome: String, summary: String? = nil, exitCode: Int? = nil, output: String? = nil,
        wasStopped: Bool = false, suppressWake: Bool = false
    ) -> Bool {
        let (isJob, told) = change { state -> (Bool, [HarnessBackgroundTaskCompletion]) in
            state.calls.removeAll { $0.task.id == id }
            if state.stopped.remove(id) != nil { return (true, []) }
            guard let index = state.running.firstIndex(where: { $0.task.id == id }) else { return (false, []) }
            let removed = state.running.remove(at: index).task
            if suppressWake { return (true, []) }
            let title = removed.title
            let finalOutput = SubprocessLifecycle.sanitizedNonEmpty(output) ?? removed.output
            let completion = HarnessBackgroundTaskCompletion(
                taskID: id, title: title, outcome: outcome,
                summary: SubprocessLifecycle.sanitizedNonEmpty(summary)
                    ?? Self.summary(of: title, outcome: outcome, exitCode: exitCode, output: finalOutput))
            if !wasStopped { state.ended.append((completion, state.isParked)) }
            return (true, state.isParked ? [completion] : [])
        }
        wake(for: told)
        return isJob
    }

    /// The agent read in its turn that the jobs `isNamed` picks have ended.
    func tookUp(where isNamed: (_ taskID: String) -> Bool) {
        state.withLock { $0.ended.removeAll { isNamed($0.completion.taskID) } }
    }

    /// The agent began a turn nobody asked for, which `interrupt` ends. One about an ended job stops here, and its chat
    /// goes on instead. A job that ended as the last turn wrote its answer is only told of now, since that turn could
    /// still have taken it up.
    func beganUnaskedTurn(interrupt: [String: Any]) {
        let untold = state.withLock { state -> [HarnessBackgroundTaskCompletion] in
            guard !state.ended.isEmpty else { return [] }
            let untold = state.isParked ? state.takeUntold() : []
            state.ended = []
            // Where that would end the other jobs too, the turn goes on unheard.
            if !stopsTogether || state.running.isEmpty, let line = SubprocessLifecycle.jsonLine(interrupt) {
                Self.write(line, in: &state)
            }
            return untold
        }
        wake(for: untold)
    }

    func stop(_ id: String) -> Bool {
        change { state in
            guard let job = state.running.first(where: { $0.task.id == id }) else { return false }
            let gone = stopsTogether ? state.running : [job]
            state.stopped.formUnion(gone.map(\.task.id))
            state.running.removeAll(where: gone.contains)
            if let line = job.stop { Self.write(line, in: &state) }
            return true
        }
    }

    /// Stops every job, and the turn's own calls so that none becomes one.
    func stopAll() {
        change { state in
            // The interrupt of a turn already ends the calls of an agent that stops them together.
            for job in stopsTogether ? Array(state.running.prefix(1)) : state.running + state.calls {
                if let line = job.stop { Self.write(line, in: &state) }
            }
            state.stopped.formUnion((state.running + state.calls).map(\.task.id))
            state.running = []
            state.calls = []
        }
    }

    /// Writes `line` to the agent without waiting for it to read, through a descriptor of its own since the session may
    /// close the other meanwhile.
    private static func write(_ line: Data, in state: inout State) {
        guard state.held == nil else {
            state.held?.append(line)
            return
        }
        guard let child = state.child else { return }
        let input = dup(child.inWriteFD)
        guard input >= 0 else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = PrivateFile.writeAll(line, to: input)
            close(input)
        }
    }

    // MARK: - Actions - Observing

    func observe(_ observer: HarnessBackgroundTaskObserver?) { state.withLock { $0.observer = observer } }

    /// How a job ended, with the end of what it printed, since its agent may not have read it.
    private static func summary(of title: String, outcome: String, exitCode: Int?, output: String?) -> String {
        let line = exitCode.map { "\(title) exited (\($0))" } ?? "\(title) \(outcome)"
        guard let output = SubprocessLifecycle.sanitizedNonEmpty(output) else { return line }
        return "\(line)\nOutput ends with:\n\(output.suffix(2_000))"
    }

    private func change<Result: Sendable>(_ body: (inout State) -> Result) -> Result {
        let (result, observer) = state.withLock { state in
            let before = state.running.map(\.task)
            let result = body(&state)
            return (result, before == state.running.map(\.task) ? nil : state.observer)
        }
        observer?.onChanged()
        return result
    }

    private func wake(for completions: [HarnessBackgroundTaskCompletion]) {
        guard !completions.isEmpty, let observer = state.withLock(\.observer) else { return }
        for completion in completions { observer.onCompletedWhileIdle(completion) }
    }
}

/// What a harness keeps between turns, all of it guarded by the harness's own actor.
struct WarmSessionState<Session: WarmAgentSession> {
    struct Prewarm {
        let id: UUID
        let key: Session.Key
        let task: Task<Void, Never>
    }
    private(set) var idleTimeout: TimeInterval
    private(set) var spareIdleTimeout: TimeInterval
    var session: Session?
    var idleReader: IdleReader?
    var exitSource: (any DispatchSourceProcess)?
    var activePID: pid_t?
    var turn: InterruptibleTurn?
    var turnConfigDirectory: URL?
    var streamTask: Task<Void, Never>?
    var turnGeneration = 0
    var prewarm: Prewarm?
    var idleReapTask: Task<Void, Never>?
    var savedSessionIDs: [UUID: String] = [:]
    var toldFolders: [UUID: String] = [:]
    var reuseCount = 0
    var spawnCount = 0
    init(idleTimeout: TimeInterval, spareIdleTimeout: TimeInterval) {
        self.idleTimeout = max(1.0, idleTimeout)
        self.spareIdleTimeout = max(1.0, spareIdleTimeout)
    }
}

/// A harness that keeps its agent running between turns: it starts one ahead of a turn, goes on in it while the
/// turn asks for the same setup, and ends it once nobody has used it for a while.
protocol WarmSessionHarness: Actor, HarnessTransport {
    associatedtype Session: WarmAgentSession
    var warm: WarmSessionState<Session> { get set }
    nonisolated var backgroundTasks: HarnessBackgroundTasks { get }
    func endHandshake()
    nonisolated func offer(in message: [String: Any], from child: SubprocessLifecycle.PersistentChild) -> HarnessOffer?
    /// Hears `message` between turns, and answers whether the next turn has no need of it.
    nonisolated func hearsWhileParked(_ message: [String: Any], in session: Session) -> Bool
}

extension WarmSessionHarness {
    public var spawnCount: Int { warm.spawnCount }
    public var warmSessionReuseCount: Int { warm.reuseCount }
    public var hasWarmSession: Bool { warm.session?.isRunning == true }
    public nonisolated var pendingBackgroundTasks: [HarnessPendingBackgroundTask] { backgroundTasks.running }
    public nonisolated func setBackgroundTaskObserver(_ observer: HarnessBackgroundTaskObserver?) {
        backgroundTasks.observe(observer)
    }
    public nonisolated func stopBackgroundTask(id: String) -> Bool { backgroundTasks.stop(id) }
    public nonisolated func stopAllBackgroundTasks() { backgroundTasks.stopAll() }
    func endHandshake() {}
    nonisolated func hears(_ message: [String: Any], in session: Session) -> Bool {
        hears(message, from: session.child, in: session.key.process.permissionMode)
    }
    nonisolated func hears(
        _ message: [String: Any], from child: SubprocessLifecycle.PersistentChild, in mode: HarnessPermissionMode
    ) -> Bool {
        guard let offer = offer(in: message, from: child) else { return false }
        offers.take(offer, in: mode)
        return true
    }
    /// Writes the message that starts a turn, whole before anything about a job.
    nonisolated func writePrompt(_ message: [String: Any], to child: SubprocessLifecycle.PersistentChild) -> Bool {
        backgroundTasks.beginPrompt(to: child)
        defer { backgroundTasks.finishPrompt() }
        return SubprocessLifecycle.writeJSONLine(message, to: child.inWriteFD)
    }

    // MARK: - Actions - Turns

    public func steer(prompt: String) async -> AsyncStream<HarnessEvent>? {
        guard warm.streamTask != nil, let turn = warm.turn else { return nil }
        let clock = ContinuousClock()
        let readyDeadline = clock.now.advanced(by: .milliseconds(300))
        while !turn.isReadyOrSettled && clock.now < readyDeadline { try? await Task.sleep(for: .milliseconds(15)) }
        return await turn.steer(prompt: prompt)
    }

    public func interrupt() async -> Bool {
        guard let stream = warm.streamTask, let turn = warm.turn else { return false }
        let clock = ContinuousClock()
        let readyDeadline = clock.now.advanced(by: .milliseconds(300))
        while !turn.isReadyOrSettled && clock.now < readyDeadline { try? await Task.sleep(for: .milliseconds(15)) }
        guard turn.interrupt() else { return false }
        let settleDeadline = clock.now.advanced(by: .seconds(2))
        while warm.streamTask != nil && clock.now < settleDeadline { try? await Task.sleep(for: .milliseconds(25)) }
        if warm.streamTask != nil { return false }
        await stream.value
        return warm.session?.isRunning == true
    }
    public func stop() async {
        warm.turnGeneration &+= 1
        cancelPrewarm()
        cancelIdleReap()
        endHandshake()
        let priorStream = warm.streamTask
        priorStream?.cancel()
        warm.streamTask = nil
        warm.turn?.settle()
        warm.turn = nil
        endWarmSession()
        if let pid = warm.activePID {
            warm.activePID = nil
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid, blocking: true)
        }
        await priorStream?.value
        removeTurnConfigDirectory()
    }
    /// Preparation and stream installation stay on the actor, including registration of a child before its handshake.
    func startTurn(
        for request: HarnessRequest, key: Session.Key, usesPrewarm: Bool = true,
        canResume: (Session) -> Bool,
        start: (Int, Session?, String?) -> AsyncStream<HarnessEvent>
    ) async -> AsyncStream<HarnessEvent> {
        // The stream runs on without its caller, so a turn that was stopped on its way here must not install one.
        guard !Task.isCancelled else { return AsyncStream { $0.finish() } }
        cancelIdleReap()
        if warm.streamTask != nil {
            let earlier = warm.turnGeneration
            await stop()
            guard warm.turnGeneration == earlier &+ 1, !Task.isCancelled else { return AsyncStream { $0.finish() } }
        }
        warm.turnGeneration &+= 1
        let generation = warm.turnGeneration
        if let pending = warm.prewarm {
            if usesPrewarm, pending.key == key {
                await pending.task.value
                guard generation == warm.turnGeneration, !Task.isCancelled else { return AsyncStream { $0.finish() } }
            } else {
                cancelPrewarm()
            }
        }
        cancelIdleReap()
        let resumed = takeWarmSession(key: key, where: canResume)
        return start(generation, resumed, resumeID(for: request))
    }

    func installStream(
        _ run: @escaping @Sendable (AsyncStream<HarnessEvent>.Continuation) async -> Void
    ) -> AsyncStream<HarnessEvent> {
        let (stream, continuation) = AsyncStream<HarnessEvent>.makeStream()
        warm.streamTask = Task.detached { await run(continuation) }
        return stream
    }

    private func takeWarmSession(key: Session.Key, where canResume: (Session) -> Bool) -> Session? {
        guard var session = warm.session, session.key == key, canResume(session), session.isRunning else {
            endWarmSession()
            return nil
        }
        if let unread = warm.idleReader?.stop() { session.readBuffer = unread }
        warm.idleReader = nil
        warm.exitSource?.cancel()
        warm.exitSource = nil
        warm.session = nil
        warm.reuseCount += 1
        return session
    }

    func resumeID(for request: HarnessRequest) -> String? {
        request.explicitResumeID ?? (request.persistSession ? warm.savedSessionIDs[request.sessionID] : nil)
    }
    func noteTold(_ request: HarnessRequest, ifHeard isHeard: Bool = true) {
        warm.toldFolders[request.sessionID] = isHeard ? request.folderBrief : nil
    }
    func telling(_ request: HarnessRequest) -> HarnessRequest {
        warm.toldFolders[request.sessionID] == request.folderBrief ? request : request.tellingFolder()
    }
    func forgetSession(_ id: UUID) { warm.savedSessionIDs.removeValue(forKey: id) }
    func countSpawn() { warm.spawnCount += 1 }
    func setTurnConfigDirectory(_ directory: URL?) { warm.turnConfigDirectory = directory }
    func clearTurn(_ turn: InterruptibleTurn) { if warm.turn === turn { warm.turn = nil } }
    func clearStreamTask(generation: Int) { if generation == warm.turnGeneration { warm.streamTask = nil } }
    func recordSpawn(pid: pid_t) {
        warm.activePID = pid
        warm.spawnCount += 1
    }
    func setTurn(_ turn: InterruptibleTurn, pid: pid_t) {
        warm.activePID = pid
        warm.turn = turn
    }
    func clearProcess(pid: pid_t?) {
        guard warm.activePID == pid else { return }
        warm.activePID = nil
        removeTurnConfigDirectory()
    }

    func finishTurn(generation: Int, with event: HarnessEvent?, on continuation: AsyncStream<HarnessEvent>.Continuation)
    {
        clearProcess(pid: nil)
        clearStreamTask(generation: generation)
        if let event, !Task.isCancelled { continuation.yield(event) }
        continuation.finish()
    }
    nonisolated func end(_ session: Session) {
        backgroundTasks.detach(from: session.child)
        session.end()
    }
    @discardableResult
    func parkOrEnd(_ session: Session, turn: InterruptibleTurn, canPark: Bool) -> Bool {
        let wasInterrupted = turn.wasInterrupted
        turn.settle()
        clearTurn(turn)
        if canPark && session.isRunning, park(session, evenIfCancelled: wasInterrupted) { return true }
        end(session)
        clearProcess(pid: session.child.pid)
        return false
    }
    func finishOneShot(
        pid: pid_t, generation: Int, succeeded: Bool, continuation: AsyncStream<HarnessEvent>.Continuation
    ) {
        continuation.finish()
        if succeeded {
            SubprocessLifecycle.reapAfterGrace(pid: pid)
        } else {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid)
        }
        clearProcess(pid: pid)
        clearStreamTask(generation: generation)
    }
    nonisolated func failedStream(_ message: String) -> AsyncStream<HarnessEvent> {
        AsyncStream {
            $0.yield(.failed(message: message))
            $0.finish()
        }
    }
    static func startPrewarmWatchdog(pid: pid_t, clock: ActivityClock, idleTimeout: TimeInterval) -> Task<Void, Never> {
        clock.startWatchdog(timeoutSeconds: min(idleTimeout, 20.0)) {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
        }
    }
    static func parseJSONObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        let lower = text.lowercased()
        return needles.contains(where: lower.contains)
    }
    static func rpc(_ id: Any, method: String, params: [String: Any] = [:]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    }
    static func lineOverflowMessage(agent: String) -> String {
        "\(agent) output line exceeded \(LineBuffer.maxIncompleteLineBytes) bytes"
    }
    static func joinParagraph(_ existing: String, _ text: String) -> String {
        existing.isEmpty ? text : "\n\n\(text)"
    }
    static func combinedPromptText(for request: HarnessRequest) -> String {
        guard let system = SubprocessLifecycle.sanitizedNonEmpty(request.resolvedSystemInstructions) else {
            return request.prompt
        }
        return "\(system)\n\n\(request.prompt)"
    }
    static func emptyResponseFailureMessage(stopReason: String, agentName: String) -> String {
        switch stopReason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "max_tokens": "Reached the token limit before producing an answer."
        case "max_turn_requests": "Reached the maximum number of tool steps before producing an answer."
        case "refusal", "refused": "The request was declined."
        case "cancelled", "canceled": "\(agentName) stopped before producing an answer."
        default:
            "\(agentName) stopped before producing an answer (\(stopReason.replacingOccurrences(of: "_", with: " ")))."
        }
    }
    static func exitFailureMessage(
        waitResult: pid_t, status: Int32, waitErrno: Int32, stderrTail: String, agent: String = "codex"
    ) -> String? {
        let fallback = stderrTail.isEmpty ? nil : stderrTail
        guard waitResult >= 0 else { return fallback ?? "\(agent) waitpid failed (errno \(waitErrno))" }
        let signal = status & 0x7f
        if signal != 0, signal != 0x7f { return fallback ?? "\(agent) terminated by signal \(signal)" }
        let code = (status >> 8) & 0xff
        return signal == 0 && code != 0 ? (fallback ?? "\(agent) exited with status \(code)") : nil
    }
    static func toolEventPair(
        started: Bool, name: String, callID: String, kind: HarnessToolKind, target: String?, count: Int?,
        input: [String: Any]?, isError: Bool = false, failure: String? = nil
    ) -> [HarnessEvent] {
        [
            started
                ? .toolCallStarted(name: name, callID: callID)
                : .toolCallFinished(name: name, callID: callID, isError: isError, failure: failure),
            .toolCallDetail(
                callID: callID, kind: kind, target: target, count: count,
                intent: HarnessToolKind.intent(in: input, of: kind)),
        ]
    }
    static func toolDetail(name: String, input: [String: Any]?) -> (kind: HarnessToolKind, target: String?, count: Int?)
    {
        func extract(_ keys: [String]) -> (target: String?, count: Int?) {
            HarnessToolKind.extractTarget(from: input, keys: keys)
        }
        let lower = name.lowercased()
        if let mcpKind = HarnessToolKind.ohmToolKind(for: name) ?? (lower.hasPrefix("mcp__") ? .mcp : nil) {
            let found = extract(["url", "urls", "file_path", "path", "query", "selector"])
            return (mcpKind, found.target, found.count)
        }
        switch lower {
        case "read", "view", "read_file", "view_file", "view_image":
            return (
                .read, extract(["file_path", "path", "Path", "AbsolutePath", "target_file", "filePath"]).target, nil
            )
        case "grep", "glob", "grep_search", "find_by_name":
            return (.codeSearch, extract(["pattern", "glob", "query", "path"]).target, nil)
        case "websearch", "web_search", "search_web": return (.webSearch, extract(["query"]).target, nil)
        case "webfetch", "web_fetch", "read_url_content": return (.fetch, extract(["url"]).target, nil)
        case "task", "agent", "invoke_subagent":
            return (.agent, extract(["description", "subagent_type", "role"]).target, nil)
        case "edit", "write", "multiedit", "notebookedit", "edit_file", "write_file":
            let primary = extract(["file_path", "path", "notebook_path", "target_file"]).target
            let edits = ((input?["edits"] as? [[String: Any]]) ?? []).compactMap {
                HarnessToolKind.extractTarget(from: $0, keys: ["file_path", "path", "target_file"]).target
            }
            let distinct = Set((primary.map { [$0] } ?? []) + edits)
            return (.edit, primary ?? edits.first, distinct.count > 1 ? distinct.count : nil)
        case "bash", "execute_command", "run_command":
            return (.command, extract(["command", "cmd"]).target.flatMap(HarnessToolKind.firstProgramToken), nil)
        case "todowrite", "todo_write": return (.reasoning, nil, nil)
        default:
            let fallback = extract(["file_path", "path", "url", "query"])
            return (.other, fallback.target, fallback.count)
        }
    }
    private func removeTurnConfigDirectory() {
        guard let directory = warm.turnConfigDirectory else { return }
        SubprocessLifecycle.removePrivateTempDir(directory)
        warm.turnConfigDirectory = nil
    }

    // MARK: - Actions - Warm Session

    func prewarm(
        key: Session.Key, where fits: (Session) -> Bool = { _ in true },
        start: @escaping @Sendable (Self) async -> Session?
    ) async {
        if let session = warm.session, session.isRunning {
            // Another setup can wait for its turn, since the jobs of this one would end with it.
            if session.key == key && fits(session) || !pendingBackgroundTasks.isEmpty { return }
        }
        if let pending = warm.prewarm {
            if pending.key == key {
                await pending.task.value
                return
            }
            cancelPrewarm()
        }
        endWarmSession()
        let id = UUID()
        let task = Task.detached { [weak self] in
            guard let self else { return }
            let session = Task.isCancelled ? nil : await start(self)
            await self.finishPrewarm(id, session: session)
        }
        warm.prewarm = .init(id: id, key: key, task: task)
        await task.value
    }
    func park(_ session: Session, isSpare: Bool = false, evenIfCancelled: Bool = false) -> Bool {
        guard evenIfCancelled || !Task.isCancelled else { return false }
        endWarmSession()
        warm.session = session
        warm.activePID = session.child.pid
        backgroundTasks.park(session.child)
        warm.idleReader = IdleReader(fd: session.child.outReadFD, unread: session.readBuffer) { [weak self] message in
            self?.hearsWhileParked(message, in: session) ?? false
        }
        watchForExit(of: session.child.pid)
        scheduleIdleReap(after: isSpare ? warm.spareIdleTimeout : warm.idleTimeout)
        return true
    }
    private func watchForExit(of pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in Task { await self?.parkedAgentExited(pid) } }
        warm.exitSource = source
        source.resume()
        // One gone before the source watched it says nothing more.
        if !SubprocessLifecycle.isRunning(pid) { Task { [weak self] in await self?.parkedAgentExited(pid) } }
    }
    /// Ends the session of a kept agent that quit on its own, once its last words are heard, so no job of it seems to go
    /// on.
    private func parkedAgentExited(_ pid: pid_t) {
        guard let session = warm.session, session.child.pid == pid, var unread = warm.idleReader?.stop() else { return }
        // A process it leaves behind may hold the other end open.
        if SubprocessLifecycle.setNonBlocking(fd: session.child.outReadFD) {
            let clock = ActivityClock()
            while case .line(let line)? = unread.nextAvailable(from: session.child.outReadFD, clock: clock) {
                guard let message = Self.parseJSONObject(line) else { continue }
                _ = hearsWhileParked(message, in: session)
            }
        }
        endWarmSession()
    }
    private func finishPrewarm(_ id: UUID, session: Session?) {
        guard warm.prewarm?.id == id else {
            session?.end()
            return
        }
        warm.prewarm = nil
        guard let session, warm.streamTask == nil, session.isRunning, park(session, isSpare: true) else {
            session?.end()
            return
        }
    }
    private func cancelPrewarm() {
        warm.prewarm?.task.cancel()
        warm.prewarm = nil
    }
    private func endWarmSession() {
        guard let session = warm.session else { return }
        warm.session = nil
        _ = warm.idleReader?.stop()
        warm.idleReader = nil
        warm.exitSource?.cancel()
        warm.exitSource = nil
        if warm.activePID == session.child.pid { warm.activePID = nil }
        end(session)
    }

    // MARK: - Actions - Idle Reaping

    private func cancelIdleReap() {
        warm.idleReapTask?.cancel()
        warm.idleReapTask = nil
    }
    private func scheduleIdleReap(after seconds: TimeInterval) {
        cancelIdleReap()
        warm.idleReapTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            await self?.reapIfIdle()
        }
    }
    private func reapIfIdle() async {
        guard !Task.isCancelled, warm.streamTask == nil, warm.turn == nil, warm.prewarm == nil else { return }
        if warm.session != nil, !pendingBackgroundTasks.isEmpty {
            scheduleIdleReap(after: warm.idleTimeout)
            return
        }
        await stop()
    }
}
