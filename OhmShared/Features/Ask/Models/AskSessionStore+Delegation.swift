import Foundation
import OhmCore

/// The tasks agents gave to other chats, and how the turn that gave one away says how it stands.
extension AskSessionStore {
    // MARK: - Types

    struct DelegatedTaskRecord: Sendable {
        let taskID: UUID
        let parentThreadID: UUID
        let parentTurnID: UUID
        let childThreadID: UUID
        let title: String
        let providerID: String?
        let modelID: String?
        let macName: String?
        let worktreePath: String?
        let parentGeneration: UInt64
        var didNotifyTerminal = false
        var wasCancelled = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    struct PendingWake: Sendable {
        let id: UUID
        var notification: AskWakeNotification
        var prompts: [String]
        var state: AskCompletionDeliveryState = .pending
        var generation: UInt64 = 1
    }

    struct OrchestrationState {
        var tasks: [UUID: DelegatedTaskRecord] = [:]
        var taskIDByChildThread: [UUID: UUID] = [:]
        var pendingWakesByThread: [UUID: [PendingWake]] = [:]
        var wakeDeliveryStates: [UUID: AskCompletionDeliveryState] = [:]
        var wakeFlushTasks: [UUID: Task<Void, Never>] = [:]
        var stoppedTasksNoteByThread: [UUID: String] = [:]
        var nonAwaitedTaskIDsByThread: [UUID: Set<String>] = [:]
    }

    // MARK: - Actions - Reactive Wakeups

    /// Current live work state for `threadID`, including active delegated children and registered background tasks.
    func delegatedWorkState(for threadID: UUID) -> AskDelegatedWorkState {
        _ = backgroundWorkRevision
        if threadMetadata(threadID)?.isRunning == true { return .working }
        let hasActiveChild = orchestration.tasks.values.contains {
            $0.parentThreadID == threadID && !$0.didNotifyTerminal && !$0.wasCancelled
        }
        let nonAwaited = orchestration.nonAwaitedTaskIDsByThread[threadID] ?? []
        let hasBackground = (pendingBackgroundTasksByThread[threadID] ?? []).contains { !nonAwaited.contains($0.id) }
        return (hasActiveChild || hasBackground) ? .waitingForBackground : .idle
    }

    func registerBackgroundTask(_ task: AskPendingBackgroundTask, in threadID: UUID, awaited: Bool = true) {
        let currentGen = currentCancellationGeneration(for: threadID)
        var stamped = task
        if stamped.generation == 0 {
            stamped.generation = currentGen
        } else if stamped.generation != currentGen {
            return
        }
        var tasks = pendingBackgroundTasksByThread[threadID] ?? []
        if let idx = tasks.firstIndex(where: { $0.id == stamped.id }) {
            tasks[idx] = stamped
        } else {
            tasks.append(stamped)
        }
        if awaited {
            orchestration.nonAwaitedTaskIDsByThread[threadID]?.remove(stamped.id)
            if orchestration.nonAwaitedTaskIDsByThread[threadID]?.isEmpty == true {
                orchestration.nonAwaitedTaskIDsByThread.removeValue(forKey: threadID)
            }
        } else {
            orchestration.nonAwaitedTaskIDsByThread[threadID, default: []].insert(stamped.id)
        }
        pendingBackgroundTasksByThread[threadID] = tasks
        backgroundWorkRevision &+= 1
    }

    func completeBackgroundTask(
        id taskID: String,
        in threadID: UUID,
        outcome: String,
        summary: String,
        wakePrompt: String? = nil,
        mode: AskWakeDeliveryMode = .immediate,
        generation: UInt64? = nil
    ) {
        let currentGen = currentCancellationGeneration(for: threadID)
        if let generation, generation != currentGen { return }
        guard var tasks = pendingBackgroundTasksByThread[threadID],
            let idx = tasks.firstIndex(where: { $0.id == taskID })
        else { return }
        let removed = tasks.remove(at: idx)
        pendingBackgroundTasksByThread[threadID] = tasks.isEmpty ? nil : tasks
        orchestration.nonAwaitedTaskIDsByThread[threadID]?.remove(taskID)
        if orchestration.nonAwaitedTaskIDsByThread[threadID]?.isEmpty == true {
            orchestration.nonAwaitedTaskIDsByThread.removeValue(forKey: threadID)
        }
        backgroundWorkRevision &+= 1
        guard removed.generation == currentGen else { return }
        let notification = AskWakeNotification(
            source: removed.source,
            outcome: outcome,
            summary: summary,
            taskIDs: [taskID])
        let prompt = wakePrompt ?? "Background task \"\(removed.title)\" [\(outcome)]: \(summary)"
        enqueueWake(notification, prompt: prompt, in: threadID, mode: mode, generation: removed.generation)
    }

    /// Enqueues a structured system wake turn, coalescing simultaneous sibling completions into one wake turn.
    @discardableResult
    func enqueueWake(
        _ notification: AskWakeNotification,
        prompt: String,
        in threadID: UUID,
        mode: AskWakeDeliveryMode = .immediate,
        generation: UInt64? = nil
    ) -> UUID? {
        let currentGen = currentCancellationGeneration(for: threadID)
        if let generation, generation != currentGen { return nil }
        guard let target = thread(threadID), isVisible(target) else { return nil }
        let wakeID = UUID()
        let entry = PendingWake(
            id: wakeID, notification: notification, prompts: [prompt], state: .pending,
            generation: generation ?? currentGen)
        orchestration.pendingWakesByThread[threadID, default: []].append(entry)
        orchestration.wakeDeliveryStates[wakeID] = .pending

        if target.isRunning { return wakeID }
        switch mode {
        case .coalesce:
            scheduleWakeFlush(in: threadID)
        case .immediate, .queue:
            flushPendingWakes(in: threadID)
        }
        return wakeID
    }

    private func scheduleWakeFlush(in threadID: UUID) {
        guard orchestration.wakeFlushTasks[threadID] == nil else { return }
        let delay = wakeCoalesceDelay
        orchestration.wakeFlushTasks[threadID] = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            self.orchestration.wakeFlushTasks.removeValue(forKey: threadID)
            self.flushPendingWakes(in: threadID)
        }
    }

    func flushPendingWakes(in threadID: UUID) {
        orchestration.wakeFlushTasks.removeValue(forKey: threadID)?.cancel()
        guard let rawPending = orchestration.pendingWakesByThread.removeValue(forKey: threadID), !rawPending.isEmpty
        else {
            return
        }
        let currentGen = currentCancellationGeneration(for: threadID)
        var pending: [PendingWake] = []
        for item in rawPending {
            if item.generation == currentGen {
                pending.append(item)
            } else {
                orchestration.wakeDeliveryStates[item.id] = .disposed
            }
        }
        guard !pending.isEmpty else { return }
        guard let target = thread(threadID), isVisible(target) else {
            for item in pending { orchestration.wakeDeliveryStates[item.id] = .disposed }
            return
        }
        if target.isRunning {
            orchestration.pendingWakesByThread[threadID] =
                pending + (orchestration.pendingWakesByThread[threadID] ?? [])
            return
        }
        guard sendBlocker(in: target) == nil else {
            for item in pending { orchestration.wakeDeliveryStates[item.id] = .disposed }
            return
        }
        for item in pending { orchestration.wakeDeliveryStates[item.id] = .claimed }
        let coalesced = Self.coalesceWakes(pending)
        send(
            coalesced.prompt,
            in: threadID,
            clearsPendingAttachments: false,
            wakeNotification: coalesced.notification)
        for item in pending { orchestration.wakeDeliveryStates[item.id] = .delivered }
    }

    /// Disposes pending wake deliveries on user Stop and records a note so the next turn knows stopped children won't auto-report.
    /// When `turnID` is supplied, validates it matches the running turn before disposing any pending wakes.
    func disposePendingWakes(in threadID: UUID, turnID: UUID? = nil) {
        if let turnID {
            guard let runningTurn = threadMetadata(threadID)?.runningTurn, runningTurn.id == turnID else { return }
        }
        orchestration.wakeFlushTasks.removeValue(forKey: threadID)?.cancel()
        let disposed = orchestration.pendingWakesByThread.removeValue(forKey: threadID) ?? []
        for item in disposed { orchestration.wakeDeliveryStates[item.id] = .disposed }

        let removedTasks = pendingBackgroundTasksByThread.removeValue(forKey: threadID) ?? []
        orchestration.nonAwaitedTaskIDsByThread.removeValue(forKey: threadID)
        if !removedTasks.isEmpty { backgroundWorkRevision &+= 1 }

        var affectedNames: [String] = []
        for item in disposed {
            let summary = item.notification.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty { affectedNames.append(summary) }
        }
        for record in orchestration.tasks.values
        where record.parentThreadID == threadID && !record.didNotifyTerminal && !record.wasCancelled {
            affectedNames.append(record.title)
        }
        for task in removedTasks {
            affectedNames.append(task.title)
        }
        guard !disposed.isEmpty || !affectedNames.isEmpty else { return }
        let uniqueNames = affectedNames.reduce(into: [String]()) { acc, name in
            if !acc.contains(name) { acc.append(name) }
        }
        let note =
            uniqueNames.isEmpty
            ? "Pending background wakeups were stopped and will not auto-report."
            : "Stopped tasks will not auto-report: \(uniqueNames.joined(separator: ", "))."
        orchestration.stoppedTasksNoteByThread[threadID] = note
    }

    func wakeDeliveryState(for wakeID: UUID) -> AskCompletionDeliveryState? {
        orchestration.wakeDeliveryStates[wakeID]
    }

    func stoppedTasksNote(for threadID: UUID) -> String? {
        orchestration.stoppedTasksNoteByThread[threadID]
    }

    private static func coalesceWakes(_ items: [PendingWake]) -> (notification: AskWakeNotification, prompt: String) {
        if items.count == 1 {
            return (items[0].notification, items[0].prompts.joined(separator: "\n"))
        }
        let firstSource = items[0].notification.source
        let source: AskWakeSource = items.allSatisfy { $0.notification.source == firstSource } ? firstSource : .system
        let firstOutcome = items[0].notification.outcome
        let outcome = items.allSatisfy { $0.notification.outcome == firstOutcome } ? firstOutcome : "coalesced"
        var taskIDs: [String] = []
        for item in items {
            for id in item.notification.taskIDs where !taskIDs.contains(id) { taskIDs.append(id) }
        }
        let summary = items.map(\.notification.summary).joined(separator: " | ")
        let prompt = items.flatMap(\.prompts).joined(separator: "\n")
        return (
            AskWakeNotification(source: source, outcome: outcome, summary: summary, taskIDs: taskIDs),
            prompt
        )
    }

    // MARK: - Actions - Parent

    func notifyParentOfDelegatedChange(
        childThreadID: UUID,
        pausedForApproval: Bool = false,
        forceTerminalStatus: String? = nil
    ) {
        guard let taskID = orchestration.taskIDByChildThread[childThreadID],
            let record = orchestration.tasks[taskID]
        else { return }
        let child = thread(childThreadID)
        let projected: (workState: String, status: String, summary: String)
        if let forceTerminalStatus {
            projected = ("result_available", forceTerminalStatus, forceTerminalStatus.capitalized)
        } else if let child {
            projected = Self.delegatedProjection(for: child, wasCancelled: record.wasCancelled)
        } else {
            projected = ("result_available", record.wasCancelled ? "cancelled" : "failed", "Ended")
        }

        let isTerminal = projected.workState == "result_available"
        let status = pausedForApproval ? "waiting_for_approval" : projected.status
        let summaryStep = BrowserAskStep.DelegatedSummary(
            taskID: taskID,
            childThreadID: childThreadID,
            providerID: record.providerID,
            title: record.title,
            summary: projected.summary,
            status: status,
            macName: record.macName)
        applyDelegatedSummary(summaryStep, to: record.parentTurnID, in: record.parentThreadID)

        if pausedForApproval || isTerminal {
            let waiters = orchestration.tasks[taskID]?.waiters ?? []
            orchestration.tasks[taskID]?.waiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }

        guard isTerminal, orchestration.tasks[taskID]?.didNotifyTerminal == false else { return }
        orchestration.tasks[taskID]?.didNotifyTerminal = true
        backgroundWorkRevision &+= 1

        guard let parent = thread(record.parentThreadID), isVisible(parent) else { return }
        let notification = AskWakeNotification(
            source: .delegatedTask,
            outcome: status,
            summary: projected.summary,
            taskIDs: [taskID.uuidString])
        let message = "Delegated task \"\(record.title)\" [\(status)]: \(projected.summary)"
        let hasOtherActiveSibling = orchestration.tasks.values.contains {
            $0.parentThreadID == parent.id && $0.taskID != taskID && !$0.didNotifyTerminal && !$0.wasCancelled
        }
        let mode: AskWakeDeliveryMode =
            parent.isRunning ? .queue : (hasOtherActiveSibling ? .coalesce : .immediate)
        enqueueWake(notification, prompt: message, in: parent.id, mode: mode, generation: record.parentGeneration)
    }

    /// `summary` as its chat stands now, which goes on after an answer or another message from the person.
    func latest(_ summary: BrowserAskStep.DelegatedSummary) -> BrowserAskStep.DelegatedSummary {
        guard let child = visibleThread(summary.childThreadID), !child.turns.isEmpty else { return summary }
        var latest = summary
        (_, latest.status, latest.summary) = Self.delegatedProjection(for: child, wasCancelled: false)
        return latest
    }

    /// The chat an agent named `id`, which a paired device keeps under an ID of its own.
    func namedChat(_ id: UUID) -> BrowserAskThread? {
        let found = thread(id) ?? threads.first { $0.remoteSessionID == id }.flatMap { thread($0.id) }
        return found.flatMap { isVisible($0) ? $0 : nil }
    }

    func applyDelegatedSummary(
        _ summary: BrowserAskStep.DelegatedSummary,
        to turnID: UUID,
        in parentThreadID: UUID
    ) {
        let stepID = "delegated-\(summary.taskID.uuidString.lowercased())"
        let isFinished = summary.status == "done" || summary.status == "failed" || summary.status == "cancelled"
        let isError = summary.status == "failed"
        let targetTurnID =
            thread(parentThreadID)?.turns.contains(where: { $0.id == turnID }) == true
            ? turnID : thread(parentThreadID)?.turns.last?.id
        guard let targetTurnID else { return }
        setTurn(targetTurnID, in: parentThreadID) { turn in
            if let idx = turn.steps.firstIndex(where: { $0.id == stepID }) {
                turn.steps[idx].delegated = summary
                turn.steps[idx].detail = summary.title
                turn.steps[idx].isFinished = isFinished
                turn.steps[idx].isError = isError
                if isFinished { turn.steps[idx].finishedAt = .now }
            } else {
                let offset = turn.reasoning.count
                var step = BrowserAskStep(
                    id: stepID,
                    toolName: "delegate_task",
                    detail: summary.title,
                    kind: .agent,
                    isFinished: isFinished,
                    isError: isError,
                    reasoningOffset: offset,
                    startedAt: .now,
                    finishedAt: isFinished ? .now : nil)
                step.delegated = summary
                turn.steps.append(step)
            }
        }
        save()
    }

    static func delegatedProjection(
        for child: BrowserAskThread,
        wasCancelled: Bool
    ) -> (workState: String, status: String, summary: String) {
        if let approval = child.pendingApproval {
            return ("waiting_for_approval", "waiting_for_approval", approval.summary)
        }
        guard let last = child.turns.last else {
            return ("working", "running", String(localized: "Starting…"))
        }
        switch last.state {
        case .running:
            return ("working", "running", child.shortLiveSummary)
        case .done:
            let reply = last.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            let clipped = reply.count > 400 ? String(reply.prefix(399)) + "…" : reply
            return ("result_available", "done", clipped.isEmpty ? String(localized: "Finished.") : clipped)
        case .failed(let message):
            let clipped = message.count > 300 ? String(message.prefix(299)) + "…" : message
            return ("result_available", "failed", clipped)
        case .stopped, .redirected:
            return ("result_available", wasCancelled ? "cancelled" : "cancelled", String(localized: "Cancelled."))
        }
    }
}
