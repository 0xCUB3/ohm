import Foundation
import OhmCore

/// How the turns a quit or crash cut short go on by themselves once Ohm opens again.
extension AskSessionStore {
    // MARK: - Static Variables

    static let maxConcurrentRestarts = 3

    // MARK: - Actions

    /// Goes on with every turn that was cut short and still may, once the windows, Spaces and agents are there.
    func resumeInterruptedTurns() {
        isSuspended = false
        guard let restartLedger, restartSettling == nil, pendingRestarts.isEmpty else { return }
        pendingRestarts = restartLedger.interruptions.map(\.threadID)
        guard !pendingRestarts.isEmpty else { return }
        guard allowsRestartResume() else { return cancelRestarts() }
        restartedAt = restartLedger.now()
        restartSettling = Task { [weak self] in
            await self?.refreshProviders()
            guard let self, !Task.isCancelled else { return }
            let wait = max(restartSettleDelay, .seconds(restartLedger.remainingCooldown))
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            restartSettling = nil
            startPendingRestarts()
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

    /// Links a delegated chat to the one that waits for it again, which only memory did, so its end still wakes that one.
    func restoreDelegatedRecord(of child: BrowserAskThread) {
        guard let taskID = child.delegatedTaskID, orchestration.tasks[taskID] == nil,
            let parentID = child.parentThreadID
        else { return }
        hydrateInPlace(parentID, evict: false, waitForPendingWrite: true)
        guard let parent = threadMetadata(parentID), !parent.isCold, parent.hostDeviceID == nil else { return }
        func summary(in turn: BrowserAskTurn) -> BrowserAskStep.DelegatedSummary? {
            turn.steps.lazy.compactMap(\.delegated).first { $0.taskID == taskID }
        }
        guard let turn = parent.turns.last(where: { summary(in: $0) != nil }) ?? parent.turns.last else { return }
        let given = summary(in: turn)
        orchestration.tasks[taskID] = DelegatedTaskRecord(
            taskID: taskID, parentThreadID: parentID, parentTurnID: turn.id, childThreadID: child.id,
            title: given?.title ?? child.title, providerID: child.providerID, modelID: child.modelID,
            macName: given?.macName, worktreePath: child.delegatedWorktreePath,
            parentGeneration: currentCancellationGeneration(for: parentID))
        orchestration.taskIDByChildThread[child.id] = taskID
        backgroundWorkRevision &+= 1
    }
}
