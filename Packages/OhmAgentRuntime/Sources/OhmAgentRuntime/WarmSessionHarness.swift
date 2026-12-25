import Darwin
import Foundation
import Synchronization

protocol WarmSessionKey: Equatable, Sendable {
    var permissionMode: HarnessPermissionMode { get }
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

/// A turn an interrupt can reach: its process, and what to write there once the agent has named the turn.
final class InterruptibleTurn: Sendable {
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
    }

    private let inWriteFD: Int32
    private let state = Mutex(State.starting)
    init(child: SubprocessLifecycle.PersistentChild) { inWriteFD = child.inWriteFD }

    var isReadyOrSettled: Bool { state.withLock { if case .starting = $0 { false } else { true } } }
    var wasInterrupted: Bool { state.withLock(\.wasInterrupted) }
    /// Sets what stops this turn. The first message stays.
    func allowInterrupt(_ message: [String: Any]) {
        guard let line = SubprocessLifecycle.jsonLine(message) else { return }
        state.withLock { if case .starting = $0 { $0 = .running(stop: line) } }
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
        return line.map { PrivateFile.writeAll($0, to: inWriteFD) } ?? false
    }
    func settle() { state.withLock { $0 = .settled(wasInterrupted: $0.wasInterrupted) } }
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
    var activePID: pid_t?
    var turn: InterruptibleTurn?
    var turnConfigDirectory: URL?
    var streamTask: Task<Void, Never>?
    /// Bumped per turn so a cancelled turn finishing late can't clear the next turn's `streamTask`.
    var turnGeneration = 0
    var prewarm: Prewarm?
    var idleReapTask: Task<Void, Never>?
    /// The agent's own session for each of Ohm's that a later run can go on with.
    var savedSessionIDs: [UUID: String] = [:]
    /// What the agent's session for each of Ohm's was last told of its folder.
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
    func endHandshake()
    nonisolated func offer(in message: [String: Any], from child: SubprocessLifecycle.PersistentChild) -> HarnessOffer?
}

extension WarmSessionHarness {
    public var spawnCount: Int { warm.spawnCount }
    public var warmSessionReuseCount: Int { warm.reuseCount }
    public var hasWarmSession: Bool { warm.session?.isRunning == true }
    func endHandshake() {}
    nonisolated func hears(
        _ message: [String: Any], from child: SubprocessLifecycle.PersistentChild, in mode: HarnessPermissionMode
    ) -> Bool {
        guard let offer = offer(in: message, from: child) else { return false }
        offers.take(offer, in: mode)
        return true
    }

    // MARK: - Actions - Turns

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
    func beginTurn(key: Session.Key, usesPrewarm: Bool = true) async -> Int? {
        cancelIdleReap()
        if warm.streamTask != nil { await stop() }
        warm.turnGeneration &+= 1
        let generation = warm.turnGeneration
        if let pending = warm.prewarm {
            if usesPrewarm, pending.key == key {
                await pending.task.value
                guard generation == warm.turnGeneration, !Task.isCancelled else { return nil }
            } else {
                cancelPrewarm()
            }
        }
        cancelIdleReap()
        return generation
    }
    func takeWarmSession(key: Session.Key, where canResume: (Session) -> Bool) -> Session? {
        guard var session = warm.session, session.key == key, canResume(session), session.isRunning else {
            endWarmSession()
            return nil
        }
        if let unread = warm.idleReader?.stop() { session.readBuffer = unread }
        warm.idleReader = nil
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

    func finishTurn(
        generation: Int, with event: HarnessEvent?, on continuation: AsyncStream<HarnessEvent>.Continuation
    ) {
        clearProcess(pid: nil)
        clearStreamTask(generation: generation)
        if let event, !Task.isCancelled { continuation.yield(event) }
        continuation.finish()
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
        if let session = warm.session, session.key == key, fits(session), session.isRunning { return }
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
        warm.idleReader = IdleReader(fd: session.child.outReadFD, unread: session.readBuffer) { [weak self] message in
            self?.hears(message, from: session.child, in: session.key.permissionMode) ?? false
        }
        scheduleIdleReap(after: isSpare ? warm.spareIdleTimeout : warm.idleTimeout)
        return true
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
        if warm.activePID == session.child.pid { warm.activePID = nil }
        session.end()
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
        await stop()
    }
}
