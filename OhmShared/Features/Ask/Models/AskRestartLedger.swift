import Foundation
import OhmCore
import os

/// The turns running on this Mac now, and those a quit or crash cut short, kept in a private file beside the chats.
/// The file exists only while it lists a turn, so a launch learns from its size alone whether Ask has work to take up.
@MainActor
final class AskRestartLedger {
    // MARK: - Types

    struct Entry: Codable, Equatable, Sendable {
        let threadID: UUID
        var turnID: UUID
        /// The turn this one goes on from, which is still the chat's last if Ohm crashed before it saved this one.
        var priorTurnID: UUID?
        /// The first turn of a chain of automatic attempts, which they are counted against.
        let originTurnID: UUID
        let parentThreadID: UUID?
        var startedAt: Date
        /// When the turn was last known to run, which is all that tells when a crash cut it short.
        var lastSeenAt: Date
        /// Nil while the turn runs.
        var interruptedAt: Date?
        var wasAwaitingApproval = false
        /// Whether it waited for a secret or the answer to a question.
        var hadPendingSecretPrompt = false
        var hadPausedQueue = false
        var attemptCount = 0
        var lastAttemptAt: Date?

        var isDelegatedChild: Bool { parentThreadID != nil }

        fileprivate func secondsSinceAttempt(at now: Date) -> Int {
            lastAttemptAt.map { AskRestartLedger.seconds(from: $0, to: now) } ?? 0
        }
    }

    // MARK: - Static Variables

    static let autoResumeDefaultsKey = "ohm.ask.autoResumeOnRestart"
    nonisolated static var defaultStoreURL: URL { OhmLocalArchive<[Entry]>("Ask", "restart-recovery.json").url }
    /// The least time between two attempts at one turn, as `AskRestartRecovery` has it.
    static let cooldown: TimeInterval = 10
    private static let heartbeatInterval: Duration = .seconds(5 * 60)
    /// Serializes all ledger sorting, encoding, atomic writes, and removals off the main actor.
    private static let writeQueue = DispatchQueue(label: "ohm.ask-restart-ledger", qos: .utility)

    // MARK: - Variables

    private(set) var entries: [UUID: Entry] = [:]
    var now: () -> Date = Date.init
    private let storeURL: URL
    private let writeGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private var heartbeat: Task<Void, Never>?

    /// The turns that were cut short, a chat's delegated children before the chats that wait for them, and the most
    /// recent first.
    var interruptions: [Entry] {
        entries.values.filter { $0.interruptedAt != nil }.sorted {
            if $0.isDelegatedChild != $1.isDelegatedChild { return $0.isDelegatedChild }
            return ($0.startedAt, $0.threadID.uuidString) > ($1.startedAt, $1.threadID.uuidString)
        }
    }

    /// How long until every turn that was cut short may be tried again.
    var remainingCooldown: TimeInterval {
        let waits = interruptions.compactMap(\.lastAttemptAt).map { Self.cooldown - now().timeIntervalSince($0) }
        return min(max(waits.max() ?? 0, 0), Self.cooldown)
    }

    // MARK: - Initializers

    init(storeURL: URL) {
        self.storeURL = storeURL
        guard let data = try? Data(contentsOf: storeURL) else { return }
        guard let saved = try? JSONDecoder().decode([Entry].self, from: data) else {
            try? FileManager.default.removeItem(at: storeURL)
            return
        }
        entries = Dictionary(saved.map { ($0.threadID, $0) }, uniquingKeysWith: { $1 })
    }

    deinit { heartbeat?.cancel() }

    // MARK: - Actions - Running

    /// Notes that `turnID` runs. A turn already noted, as one claimed for a resume or reconnecting is, keeps its count.
    func begin(_ turnID: UUID, in thread: BrowserAskThread) {
        guard entries[thread.id]?.turnID != turnID else { return }
        entries[thread.id] = Entry(
            threadID: thread.id, turnID: turnID, originTurnID: turnID, parentThreadID: thread.parentThreadID,
            startedAt: now(), lastSeenAt: now())
        save()
    }

    /// Notes what the running turn waits for the person to answer. One already cut short keeps what it waited for.
    func note(_ threadID: UUID, isAwaitingApproval: Bool? = nil, hasPrompt: Bool? = nil) {
        guard var entry = entries[threadID], entry.interruptedAt == nil else { return }
        if let isAwaitingApproval { entry.wasAwaitingApproval = isAwaitingApproval }
        if let hasPrompt { entry.hadPendingSecretPrompt = hasPrompt }
        guard entry != entries[threadID] else { return }
        entries[threadID] = entry
        save()
    }

    /// Forgets `turnID` once it ended by itself. One a quit cut short stays.
    func end(_ turnID: UUID, in threadID: UUID) {
        guard let entry = entries[threadID], entry.turnID == turnID, entry.interruptedAt == nil else { return }
        remove(threadID)
    }

    func remove(_ threadID: UUID) {
        guard entries.removeValue(forKey: threadID) != nil else { return }
        save()
    }

    func removeAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        save()
    }

    // MARK: - Actions - Interruptions

    /// Notes that a quit cut `turn` short now, or that a crash did when it was last seen. The caller saves.
    func interrupt(_ turn: BrowserAskTurn, in thread: BrowserAskThread, byCrash: Bool, hadPausedQueue: Bool) {
        let known = entries[thread.id].flatMap { $0.turnID == turn.id ? $0 : nil }
        guard known?.interruptedAt == nil else { return }
        let lastStep = turn.steps.compactMap { $0.finishedAt ?? $0.startedAt }.max()
        var entry =
            known
            ?? Entry(
                threadID: thread.id, turnID: turn.id, originTurnID: turn.id, parentThreadID: thread.parentThreadID,
                startedAt: turn.startedAt, lastSeenAt: max(turn.startedAt, lastStep ?? turn.startedAt))
        entry.interruptedAt = byCrash ? entry.lastSeenAt : now()
        entry.wasAwaitingApproval = entry.wasAwaitingApproval || !turn.pendingApprovals.isEmpty
        entry.hadPendingSecretPrompt = entry.hadPendingSecretPrompt || thread.hasPendingPrompt
        entry.hadPausedQueue = hadPausedQueue
        entries[thread.id] = entry
    }

    /// Keeps, of what was saved, only the turns that are still the last of their chat and were cut short.
    func reconcile(lastInterruptedTurn: (UUID) -> UUID?) {
        for entry in entries.values {
            guard let last = lastInterruptedTurn(entry.threadID), last == entry.turnID || last == entry.priorTurnID
            else {
                entries[entry.threadID] = nil
                continue
            }
            entries[entry.threadID]?.turnID = last
            entries[entry.threadID]?.interruptedAt = entry.interruptedAt ?? entry.lastSeenAt
        }
        save()
    }

    /// Gives up on resuming the chat's turn that was cut short, which leaves it to the person. A running one stays.
    func withdraw(_ threadID: UUID) {
        guard entries[threadID]?.interruptedAt != nil else { return }
        remove(threadID)
    }

    /// Spends an attempt on the chat's turn that was cut short and returns the ID of the turn that goes on with it, or
    /// nil when it may not. The attempt is on disk before the turn can start, so a crash can't undo the count.
    func claim(
        _ threadID: UUID, isAllowed: Bool, isLocal: Bool, isOpen: Bool, isInterrupted: Bool, isRetired: Bool,
        relaunchedAt: Date
    ) -> UUID? {
        guard var entry = entries[threadID], let interruptedAt = entry.interruptedAt else { return nil }
        var gate = AskRestartRecovery(attempts: entry.attemptCount)
        guard
            gate.claim(
                isAllowed: isAllowed, isLocal: isLocal, isOpen: isOpen,
                awaitedPerson: entry.wasAwaitingApproval || entry.hadPendingSecretPrompt,
                isInterrupted: isInterrupted, isRetired: isRetired,
                age: Self.seconds(from: interruptedAt, to: relaunchedAt),
                sinceAttempt: entry.secondsSinceAttempt(at: now()))
        else { return nil }
        let before = entry
        entry.priorTurnID = entry.turnID
        entry.turnID = UUID()
        entry.startedAt = now()
        entry.interruptedAt = nil
        entry.attemptCount = gate.attempts
        entry.lastAttemptAt = now()
        entries[threadID] = entry
        guard save() else {
            entries[threadID] = before
            return nil
        }
        return entry.turnID
    }

    // MARK: - Actions - Saving

    /// Captures an immutable snapshot and writes the turns synchronously on the ledger queue,
    /// or removes the file when there is none.
    @discardableResult
    func save() -> Bool {
        let (snapshot, generation) = prepareSnapshot()
        let url = storeURL
        let writeGeneration = self.writeGeneration
        return Self.writeQueue.sync {
            guard writeGeneration.withLock({ $0 == generation }) else { return true }
            return Self.persist(snapshot, to: url)
        }
    }

    /// Captures an immutable snapshot on the main actor and persists it asynchronously on the ledger queue.
    private func saveSoon() {
        let (snapshot, generation) = prepareSnapshot()
        let url = storeURL
        let writeGeneration = self.writeGeneration
        Self.writeQueue.async {
            guard writeGeneration.withLock({ $0 == generation }) else { return }
            _ = Self.persist(snapshot, to: url)
        }
    }

    private func prepareSnapshot() -> ([Entry], UInt64) {
        let timestamp = now()
        for (id, entry) in entries where entry.interruptedAt == nil { entries[id]?.lastSeenAt = timestamp }
        keepSeen()
        let generation = writeGeneration.withLock { state in
            state &+= 1
            return state
        }
        return (Array(entries.values), generation)
    }

    /// Notes now and then that long turns still run, only while there are any.
    private func keepSeen() {
        guard entries.values.contains(where: { $0.interruptedAt == nil }) else {
            heartbeat?.cancel()
            heartbeat = nil
            return
        }
        guard heartbeat == nil else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.heartbeatInterval)
                guard !Task.isCancelled else { return }
                self?.saveSoon()
            }
        }
    }

    nonisolated private static func persist(_ snapshot: [Entry], to url: URL) -> Bool {
        guard !snapshot.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return true
        }
        do {
            let sorted = snapshot.sorted { $0.threadID.uuidString < $1.threadID.uuidString }
            let data = try JSONEncoder().encode(sorted)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PrivateFile.replace(url, with: data)
            return true
        } catch {
            return false
        }
    }

    nonisolated private static func seconds(from start: Date, to end: Date) -> Int {
        let seconds = end.timeIntervalSince(start).rounded(.down)
        return Int(exactly: seconds) ?? .max
    }
}
