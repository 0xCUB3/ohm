import Foundation
import OhmCore

/// How the turns a quit or crash cut short go on by themselves once Ohm opens again.
extension AskSessionStore {
    // MARK: - Static Variables

    static let maxConcurrentRestarts = 3
    /// How long after a quit a chat's Mac is given to go on by itself before the person is offered to.
    private static let resumePatience: TimeInterval = 60

    // MARK: - Actions

    /// Whether a quit cut `turn` short so lately that its Mac is about to go on with it.
    func isAboutToResume(_ turn: BrowserAskTurn, in thread: BrowserAskThread, at date: Date) -> Bool {
        guard turn.endedByQuit, turn.state == .stopped, let end = turn.finishedAt,
            date.timeIntervalSince(end) < Self.resumePatience
        else { return false }
        return thread.hostDeviceID != nil || restartLedger?.entries[thread.id] != nil
    }

    /// Goes on with every turn that was cut short and still may, once the windows, Spaces and agents are there.
    func resumeInterruptedTurns() {
        isSuspended = false
        guard let restartLedger, restartSettling == nil, pendingRestarts.isEmpty else { return }
        pendingRestarts = restartLedger.interruptions.map(\.threadID)
        guard
            !pendingRestarts.isEmpty
                || threads.contains(where: {
                    $0.owesWake || $0.delegatedTasks.contains(where: { $0.isOpen || $0.hasPendingGitImport })
                })
        else { return }
        guard allowsRestartResume() else { return cancelRestarts() }
        restartedAt = restartLedger.now()
        restartSettling = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let wait = max(restartSettleDelay, .seconds(restartLedger.remainingCooldown))
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            restartSettling = nil
            startPendingRestarts()
            resumeDelegatedTasks()
        }
    }

    /// Leaves every turn that still waits to go on to the person, who can press Continue.
    func cancelRestarts() {
        restartSettling?.cancel()
        restartSettling = nil
        let waiting = pendingRestarts
        pendingRestarts.removeAll()
        for id in waiting {
            restartLedger?.withdraw(id)
            flushPendingWakes(in: id)
            syncDelegatedTask(of: id)
        }
        for chat in threads where chat.delegatedTasks.contains(where: \.isOpen) {
            for task in chat.delegatedTasks where task.isOpen { sync(task, in: chat.id) }
        }
    }

    /// Notes that turn `turnID` of chat `id` ended, which makes room for the next one that waits to go on.
    func turnEnded(_ turnID: UUID, in id: UUID) {
        restartLedger?.end(turnID, in: id)
        guard restartedTurns.remove(turnID) != nil, !pendingRestarts.isEmpty else { return }
        Task { [weak self] in self?.startPendingRestarts() }
    }

    private func startPendingRestarts() {
        guard restartSettling == nil else { return }
        while !pendingRestarts.isEmpty,
            threads.count(where: { $0.runningTurn.map { restartedTurns.contains($0.id) } == true })
                < Self.maxConcurrentRestarts
        {
            let id = pendingRestarts.removeFirst()
            guard !resumeInterruptedTurn(in: id) else { continue }
            restartLedger?.withdraw(id)
            flushPendingWakes(in: id)
            syncDelegatedTask(of: id)
        }
    }

    /// Goes on with the turn of chat `id` that was cut short, unless something since then says it shouldn't.
    private func resumeInterruptedTurn(in id: UUID) -> Bool {
        guard let restartLedger, let entry = restartLedger.entries[id], entry.interruptedAt != nil else { return false }
        hydrateInPlace(id, evict: false, waitForPendingWrite: true)
        guard let thread = threadMetadata(id), !thread.isCold, let turn = thread.turns.last,
            sendBlocker(in: thread) == nil,
            let nextID = restartLedger.claim(
                id, isAllowed: allowsRestartResume(), isLocal: thread.hostDeviceID == nil,
                isOpen: isPrivateSpace != nil && isVisible(thread) && !touchesPrivateSpace(thread),
                isInterrupted: turn.id == entry.turnID && turn.state == .stopped && turn.endedByQuit,
                isRetired: thread.settledAt != nil || thread.isArchived || thread.leaseHeldByUser,
                relaunchedAt: restartedAt)
        else { return false }
        if !entry.hadPausedQueue { update(id, touch: false, content: false) { $0.isQueuePaused = false } }
        restartedTurns.insert(nextID)
        goOn(from: turn, in: thread, saying: BrowserAskTurn.restartResumePrompt, as: nextID)
        guard threadMetadata(id)?.runningTurn?.id == nextID else {
            restartedTurns.remove(nextID)
            restartLedger.remove(id)
            return false
        }
        return true
    }

    /// Takes up every task and wake that was under way when Ohm quit, as the chats themselves have them. A tool call
    /// that waited for one ended with the process, so its result wakes the chat instead.
    private func resumeDelegatedTasks() {
        let owing = threads.filter { !$0.delegatedTasks.isEmpty || $0.owesWake }
        for chat in owing {
            if chat.delegatedTasks.contains(where: { $0.delivery.wake == .settledOnly || $0.delivery.state == .claimed }
            )
                || chat.wakes.contains(where: { $0.state == .claimed })
            {
                update(chat.id, touch: false, content: false) { chat in
                    for index in chat.delegatedTasks.indices {
                        chat.delegatedTasks[index].delivery.release()
                        chat.delegatedTasks[index].delivery.wakeAlways()
                    }
                    for index in chat.wakes.indices where chat.wakes[index].state == .claimed {
                        chat.wakes[index].state = .pending
                    }
                }
            }
            for task in chat.delegatedTasks where task.isOpen || task.hasPendingGitImport {
                sync(task, in: chat.id)
            }
            flushPendingWakes(in: chat.id)
        }
    }
}
