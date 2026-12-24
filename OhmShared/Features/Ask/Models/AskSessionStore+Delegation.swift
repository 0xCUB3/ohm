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
        var didNotifyTerminal = false
        var wasCancelled = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    struct OrchestrationState {
        var tasks: [UUID: DelegatedTaskRecord] = [:]
        var taskIDByChildThread: [UUID: UUID] = [:]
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

        guard let parent = thread(record.parentThreadID), isVisible(parent) else { return }
        let message = "Delegated task \"\(record.title)\" [\(status)]: \(projected.summary)"
        if parent.isRunning {
            _ = enqueue(message, in: parent.id)
        } else if sendBlocker(in: parent) == nil {
            send(message, in: parent.id, clearsPendingAttachments: false)
        }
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
