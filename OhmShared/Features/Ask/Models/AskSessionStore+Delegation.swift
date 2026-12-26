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
        var startedAt: Date = Date()
        var didNotifyTerminal = false
        var wasCancelled = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    struct AskSubagentItem: Identifiable, Hashable, Sendable {
        let childThreadID: UUID
        let taskID: UUID?
        let providerID: String?
        let modelTitle: String?
        let role: String?
        let title: String
        let summary: String
        let status: String
        let startedAt: Date?
        let finishedAt: Date?
        let macName: String?
        let needsApproval: Bool
        let isActive: Bool
        let isLiveThread: Bool

        var id: UUID { childThreadID }

        var state: BrowserAskStep.DelegatedSummary.State {
            if needsApproval { return .needsInput }
            return BrowserAskStep.DelegatedSummary.State.all.first { $0.id == status } ?? .running
        }

        var displayTitle: String {
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedTitle.isEmpty ? String(localized: "Subagent") : trimmedTitle
        }

        /// The same child as a step of its parent's turn tells of it, so both show one row.
        var delegated: BrowserAskStep.DelegatedSummary {
            BrowserAskStep.DelegatedSummary(
                taskID: taskID ?? childThreadID, childThreadID: childThreadID, providerID: providerID,
                title: displayTitle, summary: summary, status: state.id, macName: macName)
        }
    }

    struct AskSubagentSummary: Equatable, Sendable {
        var activeCount: Int = 0
        var totalCount: Int = 0
        var backgroundTaskCount: Int = 0
        var hasChildPendingApproval: Bool = false
        var waitingSince: Date? = nil
        var isWaitingForBackground: Bool { waitingSince != nil }
        /// Whether the panel below the last turn has something its timeline doesn't already show.
        var showsPanel: Bool { isWaitingForBackground || hasChildPendingApproval || backgroundTaskCount > 0 }
    }

    struct PendingWake: Sendable {
        let id: UUID
        var notification: AskWakeNotification
        var prompts: [String]
        var state: AskCompletionDeliveryState = .pending
        var generation: UInt64 = 1
    }

    /// A live source of pending background work (process watches, PR watches, schedules, timers, etc.)
    /// that keeps a thread in the Waiting state and supports cancellation without special-casing per tool.
    struct PendingWorkProvider {
        let id: String
        let tasks: @MainActor (_ threadID: UUID) -> [AskPendingBackgroundTask]
        let cancelTask: @MainActor (_ threadID: UUID, _ taskID: String) -> Bool
        let cancelAll: @MainActor (_ threadID: UUID) -> Void
    }

    struct OrchestrationState {
        var tasks: [UUID: DelegatedTaskRecord] = [:]
        var taskIDByChildThread: [UUID: UUID] = [:]
        var pendingWakesByThread: [UUID: [PendingWake]] = [:]
        var wakeDeliveryStates: [UUID: AskCompletionDeliveryState] = [:]
        var wakeFlushTasks: [UUID: Task<Void, Never>] = [:]
        var stoppedTasksNoteByThread: [UUID: String] = [:]
        var nonAwaitedTaskIDsByThread: [UUID: Set<String>] = [:]
        var pendingWorkProviders: [PendingWorkProvider] = []
        var onCancelBackgroundTask: (@MainActor (_ threadID: UUID, _ taskID: String) -> Void)?
        var onCancelAllBackgroundTasks: (@MainActor (_ threadID: UUID) -> Void)?
    }

    // MARK: - Actions - Reactive Wakeups

    func registerPendingWorkProvider(_ provider: PendingWorkProvider) {
        if let idx = orchestration.pendingWorkProviders.firstIndex(where: { $0.id == provider.id }) {
            orchestration.pendingWorkProviders[idx] = provider
        } else {
            orchestration.pendingWorkProviders.append(provider)
        }
        backgroundWorkRevision &+= 1
    }

    func notifyBackgroundWorkChanged() {
        backgroundWorkRevision &+= 1
    }

    /// Awaited background jobs currently keeping `threadID` alive across explicit registrations and live providers.
    func awaitedBackgroundTasks(for threadID: UUID) -> [AskPendingBackgroundTask] {
        _ = backgroundWorkRevision
        let nonAwaited = orchestration.nonAwaitedTaskIDsByThread[threadID] ?? []
        var seen = Set<String>()
        var combined: [AskPendingBackgroundTask] = []
        for task in pendingBackgroundTasksByThread[threadID] ?? [] where !nonAwaited.contains(task.id) {
            if seen.insert(task.id).inserted { combined.append(task) }
        }
        for provider in orchestration.pendingWorkProviders {
            for task in provider.tasks(threadID) where !nonAwaited.contains(task.id) {
                if seen.insert(task.id).inserted { combined.append(task) }
            }
        }
        if let remote = threadMetadata(threadID), remote.hostDeviceID != nil {
            for task in remote.remotePendingBackgroundTasks where !nonAwaited.contains(task.id) {
                if seen.insert(task.id).inserted { combined.append(task) }
            }
        }
        return combined
    }

    /// Current live work state for `threadID`, including active delegated children,
    /// live child threads restored without orchestration records, remote sync state,
    /// and awaited background tasks.
    func delegatedWorkState(for threadID: UUID) -> AskDelegatedWorkState {
        _ = backgroundWorkRevision
        guard let thread = threadMetadata(threadID) else { return .idle }
        if thread.isRunning { return .working }
        return isWaitingForBackgroundWork(for: threadID) ? .waitingForBackground : .idle
    }

    /// Snapshot of subagent activity, child approvals, and deterministic `waitingSince` for `threadID`.
    func subagentSummary(for threadID: UUID) -> AskSubagentSummary {
        _ = backgroundWorkRevision
        let parent = threadMetadata(threadID)
        var activeChildIDs = Set<UUID>()
        var totalChildIDs = Set<UUID>()
        var hasChildApproval = parent?.remoteHasChildPendingApproval == true
        var waitStarts: [Date] = []

        for record in orchestration.tasks.values where record.parentThreadID == threadID {
            totalChildIDs.insert(record.childThreadID)
            if !record.didNotifyTerminal && !record.wasCancelled {
                activeChildIDs.insert(record.childThreadID)
                waitStarts.append(record.startedAt)
            }
        }

        for child in threads where child.parentThreadID == threadID && !child.isArchived {
            totalChildIDs.insert(child.id)
            let childNeedsInput =
                child.pendingApproval != nil || child.hasPendingSecretPrompt
                || child.remoteHasChildPendingApproval
            if childNeedsInput {
                hasChildApproval = true
                activeChildIDs.insert(child.id)
                waitStarts.append(child.runningTurn?.startedAt ?? child.updatedAt)
            } else if child.isRunning {
                activeChildIDs.insert(child.id)
                waitStarts.append(child.runningTurn?.startedAt ?? child.updatedAt)
            }
        }

        let awaitedTasks = awaitedBackgroundTasks(for: threadID)
        for task in awaitedTasks {
            waitStarts.append(task.startedAt)
        }

        var waitingSince: Date? = nil
        if let parent, !parent.isRunning {
            if let earliest = waitStarts.min() {
                if let lastTurn = parent.turns.last, let finishedAt = lastTurn.finishedAt,
                    earliest >= lastTurn.startedAt && earliest < finishedAt
                {
                    waitingSince = finishedAt
                } else {
                    waitingSince = earliest
                }
            } else if parent.hostDeviceID != nil && parent.remoteIsWaitingForBackgroundWork {
                waitingSince = parent.remoteWaitingSince ?? parent.turns.last?.finishedAt ?? parent.updatedAt
            }
        }

        return AskSubagentSummary(
            activeCount: activeChildIDs.count,
            totalCount: totalChildIDs.count,
            backgroundTaskCount: awaitedTasks.count,
            hasChildPendingApproval: hasChildApproval,
            waitingSince: waitingSince)
    }

    func waitingSince(for threadID: UUID) -> Date? {
        subagentSummary(for: threadID).waitingSince
    }

    func hasChildPendingApproval(for threadID: UUID) -> Bool {
        subagentSummary(for: threadID).hasChildPendingApproval
    }

    func isWaitingForBackgroundWork(for threadID: UUID) -> Bool {
        subagentSummary(for: threadID).isWaitingForBackground
    }

    /// Authoritative lifecycle state combining the thread's own turn state with live subagent
    /// approvals and background waiting state.
    func effectiveLifecycleState(of thread: BrowserAskThread) -> BrowserAskLifecycleState {
        _ = backgroundWorkRevision
        if thread.hostDeviceID != nil, thread.runningTurn?.isReconnecting == true { return .unreachable }
        let summary = subagentSummary(for: thread.id)
        if thread.pendingApproval != nil || thread.hasPendingSecretPrompt || summary.hasChildPendingApproval {
            return .needsInput
        }
        if thread.isRunning { return .working }
        if summary.isWaitingForBackground { return .waiting }
        return thread.lifecycleState
    }

    func canSettle(_ thread: BrowserAskThread) -> Bool {
        !thread.isSettled && effectiveLifecycleState(of: thread).settleBlocker == nil
    }

    func isWorkingForShelf(_ thread: BrowserAskThread) -> Bool {
        [.working, .waiting, .unreachable].contains(effectiveLifecycleState(of: thread))
    }

    /// Unified, deduplicated subagents list for `threadID`, ordered with needs-approval and active rows first.
    func subagents(of threadID: UUID) -> [AskSubagentItem] {
        _ = backgroundWorkRevision
        var byChildID: [UUID: AskSubagentItem] = [:]

        func modelLabel(providerID: String?, modelID: String?, hostDeviceID: UUID?, fallback: String?) -> String? {
            if let provider = provider(providerID, for: hostDeviceID) {
                if let modelID, let model = provider.models.first(where: { $0.id == modelID }) {
                    return model.title
                }
                return provider.title
            }
            return fallback
        }

        // 1. Live orchestration records for this parent.
        for record in orchestration.tasks.values where record.parentThreadID == threadID {
            let child = threadMetadata(record.childThreadID)
            let isLive = child != nil
            let childNeedsInput =
                child?.pendingApproval != nil || child?.hasPendingSecretPrompt == true
                || child?.remoteHasChildPendingApproval == true
            let projection: (status: String, summary: String, isActive: Bool)
            if let child {
                let projected = Self.delegatedProjection(for: child, wasCancelled: record.wasCancelled)
                let active =
                    !record.wasCancelled && (projected.workState != "result_available" || childNeedsInput)
                let label = Self.cleanPlainSummary(
                    from: projected.summary,
                    fallback: active ? String(localized: "Working…") : "\(child.title) finished")
                projection = (projected.status, label, active)
            } else {
                let active = !record.didNotifyTerminal && !record.wasCancelled
                projection = (
                    record.wasCancelled ? "cancelled" : (record.didNotifyTerminal ? "done" : "running"),
                    record.wasCancelled ? String(localized: "Cancelled.") : String(localized: "Working…"),
                    active
                )
            }
            let lastTurn = child?.turns.last
            byChildID[record.childThreadID] = AskSubagentItem(
                childThreadID: record.childThreadID,
                taskID: record.taskID,
                providerID: child?.providerID ?? record.providerID,
                modelTitle: modelLabel(
                    providerID: child?.providerID ?? record.providerID,
                    modelID: child?.modelID ?? record.modelID,
                    hostDeviceID: child?.hostDeviceID,
                    fallback: lastTurn?.modelTitle),
                role: child?.delegatedRole,
                title: child?.title ?? record.title,
                summary: projection.summary,
                status: projection.status,
                startedAt: child?.runningTurn?.startedAt ?? record.startedAt,
                finishedAt: projection.isActive ? nil : (lastTurn?.finishedAt ?? child?.updatedAt),
                macName: record.macName,
                needsApproval: childNeedsInput,
                isActive: projection.isActive,
                isLiveThread: isLive)
        }

        // 2. Live child threads (covers reloads, remote sync, and nested spawns without in-memory records).
        for child in threads where child.parentThreadID == threadID && !child.isArchived {
            if byChildID[child.id] != nil { continue }
            let childNeedsInput =
                child.pendingApproval != nil || child.hasPendingSecretPrompt
                || child.remoteHasChildPendingApproval
            let projected = Self.delegatedProjection(for: child, wasCancelled: false)
            let isActive = projected.workState != "result_available" || childNeedsInput
            let label = Self.cleanPlainSummary(
                from: projected.summary,
                fallback: isActive ? String(localized: "Working…") : "\(child.title) finished")
            let lastTurn = child.turns.last
            let macName = host(of: child).flatMap { $0.isLocal ? nil : $0.name }
            byChildID[child.id] = AskSubagentItem(
                childThreadID: child.id,
                taskID: child.delegatedTaskID,
                providerID: child.providerID ?? lastTurn?.providerID,
                modelTitle: modelLabel(
                    providerID: child.providerID ?? lastTurn?.providerID,
                    modelID: child.modelID ?? lastTurn?.modelID,
                    hostDeviceID: child.hostDeviceID,
                    fallback: lastTurn?.modelTitle),
                role: child.delegatedRole,
                title: child.title,
                summary: label,
                status: projected.status,
                startedAt: child.runningTurn?.startedAt ?? lastTurn?.startedAt ?? child.updatedAt,
                finishedAt: isActive ? nil : (lastTurn?.finishedAt ?? child.updatedAt),
                macName: macName,
                needsApproval: childNeedsInput,
                isActive: isActive,
                isLiveThread: true)
        }

        // 3. Fallback for active/recent delegated step summaries inside the parent's hydrated turns.
        if let parent = threadMetadata(threadID), !parent.isCold {
            let lastUserIndex = parent.turns.lastIndex { !$0.isSystemWake } ?? parent.turns.startIndex
            for turn in parent.turns[lastUserIndex...] {
                for step in turn.steps {
                    guard let summary = step.delegated, byChildID[summary.childThreadID] == nil else { continue }
                    let live = latest(summary)
                    let isActive = !live.state.hasEnded
                    byChildID[summary.childThreadID] = AskSubagentItem(
                        childThreadID: summary.childThreadID,
                        taskID: summary.taskID,
                        providerID: live.providerID,
                        modelTitle: modelLabel(
                            providerID: live.providerID, modelID: nil,
                            hostDeviceID: parent.hostDeviceID, fallback: nil),
                        role: nil,
                        title: live.title,
                        summary: live.summary,
                        status: live.status,
                        startedAt: step.startedAt,
                        finishedAt: step.finishedAt,
                        macName: live.macName,
                        needsApproval: live.state == .needsInput,
                        isActive: isActive,
                        isLiveThread: visibleThread(summary.childThreadID) != nil)
                }
            }
        }

        return byChildID.values.sorted { lhs, rhs in
            let lRank = lhs.needsApproval ? 0 : (lhs.isActive ? 1 : 2)
            let rRank = rhs.needsApproval ? 0 : (rhs.isActive ? 1 : 2)
            if lRank != rRank { return lRank < rRank }
            let lDate = lhs.startedAt ?? lhs.finishedAt ?? .distantPast
            let rDate = rhs.startedAt ?? rhs.finishedAt ?? .distantPast
            if lDate != rDate { return lDate < rDate }
            return lhs.title < rhs.title
        }
    }

    /// Whether pending background work for `thread` can actually be stopped from this device: its Mac stops its own,
    /// while it can be reached.
    func canCancelPendingWork(in thread: BrowserAskThread) -> Bool {
        if let mac = thread.hostDeviceID, !canReach(mac) { return false }
        return isWaitingForBackgroundWork(for: thread.id)
            || !awaitedBackgroundTasks(for: thread.id).isEmpty
            || subagents(of: thread.id).contains(where: \.isActive)
    }

    /// Cancels a single delegated subagent (whether tracked in `orchestration.tasks` or restored from disk).
    func cancelSubagent(childThreadID: UUID) {
        #if os(macOS)
            if let taskID = orchestration.taskIDByChildThread[childThreadID] {
                _ = try? cancelDelegatedTask(taskID: taskID)
                if orchestration.tasks[taskID]?.didNotifyTerminal == false {
                    notifyParentOfDelegatedChange(childThreadID: childThreadID, forceTerminalStatus: "cancelled")
                }
                backgroundWorkRevision &+= 1
                return
            }
        #endif
        if let taskID = orchestration.taskIDByChildThread[childThreadID] {
            orchestration.tasks[taskID]?.wasCancelled = true
            if threadMetadata(childThreadID)?.isRunning == true {
                stop(childThreadID)
            }
            if orchestration.tasks[taskID]?.didNotifyTerminal == false {
                notifyParentOfDelegatedChange(childThreadID: childThreadID, forceTerminalStatus: "cancelled")
            }
        } else if threadMetadata(childThreadID)?.isRunning == true {
            stop(childThreadID)
        }
        backgroundWorkRevision &+= 1
    }

    /// Cancels a single tracked background job, stopping its underlying watcher and disposing its pending wakes.
    func cancelBackgroundTask(id taskID: String, in threadID: UUID) {
        let providerTitle = awaitedBackgroundTasks(for: threadID).first(where: { $0.id == taskID })?.title
        let removedTitle: String? = {
            guard var tasks = pendingBackgroundTasksByThread[threadID],
                let idx = tasks.firstIndex(where: { $0.id == taskID })
            else { return nil }
            let removed = tasks.remove(at: idx)
            pendingBackgroundTasksByThread[threadID] = tasks.isEmpty ? nil : tasks
            orchestration.nonAwaitedTaskIDsByThread[threadID]?.remove(taskID)
            if orchestration.nonAwaitedTaskIDsByThread[threadID]?.isEmpty == true {
                orchestration.nonAwaitedTaskIDsByThread.removeValue(forKey: threadID)
            }
            return removed.title
        }()

        var disposedAnyWake = false
        if var wakes = orchestration.pendingWakesByThread[threadID] {
            var remaining: [PendingWake] = []
            for wake in wakes {
                if wake.notification.taskIDs.contains(taskID) {
                    orchestration.wakeDeliveryStates[wake.id] = .disposed
                    disposedAnyWake = true
                } else {
                    remaining.append(wake)
                }
            }
            if remaining.isEmpty {
                orchestration.pendingWakesByThread.removeValue(forKey: threadID)
                orchestration.wakeFlushTasks.removeValue(forKey: threadID)?.cancel()
            } else {
                wakes = remaining
                orchestration.pendingWakesByThread[threadID] = wakes
            }
        }

        if removedTitle != nil { orchestration.onCancelBackgroundTask?(threadID, taskID) }
        var cancelledByProvider = false
        for provider in orchestration.pendingWorkProviders {
            if provider.cancelTask(threadID, taskID) { cancelledByProvider = true }
        }

        if let title = removedTitle ?? (cancelledByProvider ? providerTitle : nil) {
            orchestration.stoppedTasksNoteByThread[threadID] =
                "Stopped tasks will not auto-report: \(title)."
        } else if disposedAnyWake {
            orchestration.stoppedTasksNoteByThread[threadID] =
                "Pending background wakeups were stopped and will not auto-report."
        }
        if removedTitle != nil || cancelledByProvider || disposedAnyWake {
            backgroundWorkRevision &+= 1
        }
    }

    /// Cancels every active subagent, pending wake, and background task for `threadID`, on the Mac that runs it.
    func cancelAllPendingWork(in threadID: UUID) {
        stopPendingWorkOnMac(of: threadID)
        disposePendingWakes(in: threadID)
        let activeRecords = orchestration.tasks.values.filter {
            $0.parentThreadID == threadID && !$0.didNotifyTerminal && !$0.wasCancelled
        }
        for record in activeRecords {
            orchestration.tasks[record.taskID]?.wasCancelled = true
            orchestration.tasks[record.taskID]?.didNotifyTerminal = true
            let waiters = orchestration.tasks[record.taskID]?.waiters ?? []
            orchestration.tasks[record.taskID]?.waiters.removeAll()
            for waiter in waiters { waiter.resume() }
            if threadMetadata(record.childThreadID)?.isRunning == true {
                stop(record.childThreadID)
            }
        }
        for child in threads where child.parentThreadID == threadID && child.isRunning {
            stop(child.id)
        }
        for provider in orchestration.pendingWorkProviders {
            provider.cancelAll(threadID)
        }
        pendingBackgroundTasksByThread[threadID] = nil
        orchestration.nonAwaitedTaskIDsByThread.removeValue(forKey: threadID)
        backgroundWorkRevision &+= 1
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

    func unregisterBackgroundTask(id taskID: String, in threadID: UUID) {
        guard var tasks = pendingBackgroundTasksByThread[threadID] else { return }
        let before = tasks.count
        tasks.removeAll { $0.id == taskID }
        pendingBackgroundTasksByThread[threadID] = tasks.isEmpty ? nil : tasks
        orchestration.nonAwaitedTaskIDsByThread[threadID]?.remove(taskID)
        if orchestration.nonAwaitedTaskIDsByThread[threadID]?.isEmpty == true {
            orchestration.nonAwaitedTaskIDsByThread.removeValue(forKey: threadID)
        }
        if tasks.count != before { backgroundWorkRevision &+= 1 }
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
        // A turn a restart cut short goes on first, and takes the wakes that came meanwhile when it ends.
        if target.isRunning || isSuspended || pendingRestarts.contains(threadID) {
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
        for task in removedTasks {
            orchestration.onCancelBackgroundTask?(threadID, task.id)
        }
        let awaited = awaitedBackgroundTasks(for: threadID)
        orchestration.onCancelAllBackgroundTasks?(threadID)
        let kept = Set(awaitedBackgroundTasks(for: threadID).map(\.id))
        let stoppedTasks = removedTasks + awaited.filter { !kept.contains($0.id) }
        if !stoppedTasks.isEmpty { backgroundWorkRevision &+= 1 }

        // If a remote stop or direct stop cancels a delegated child on the host, resolve its task record
        // immediately so the parent chat never stays stuck in Waiting.
        if let taskID = orchestration.taskIDByChildThread[threadID],
            orchestration.tasks[taskID]?.didNotifyTerminal == false
        {
            orchestration.tasks[taskID]?.wasCancelled = true
            notifyParentOfDelegatedChange(childThreadID: threadID, forceTerminalStatus: "cancelled")
        }

        var affectedNames: [String] = []
        for item in disposed {
            let summary = item.notification.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty { affectedNames.append(summary) }
        }
        for record in orchestration.tasks.values
        where record.parentThreadID == threadID && !record.didNotifyTerminal && !record.wasCancelled {
            affectedNames.append(record.title)
        }
        for task in stoppedTasks {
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
        let summary =
            source == .delegatedTask
            ? String(localized: "\(items.count) subagents finished")
            : items.map(\.notification.summary).joined(separator: " | ")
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
        let plainSummary = Self.cleanPlainSummary(
            from: projected.summary,
            fallback: isTerminal ? "\(record.title) finished" : record.title)
        let summaryStep = BrowserAskStep.DelegatedSummary(
            taskID: taskID,
            childThreadID: childThreadID,
            providerID: record.providerID,
            title: record.title,
            summary: plainSummary,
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
        let statusLabel: String =
            switch status {
            case "done": "\(record.title) finished"
            case "failed": "\(record.title) failed"
            case "cancelled": "\(record.title) cancelled"
            default: "\(record.title) \(status.replacingOccurrences(of: "_", with: " "))"
            }
        // The divider says only this much; the agent reads the whole summary in its prompt.
        let wakeSummary = Self.clipText(statusLabel, maxLength: 140)
        let notification = AskWakeNotification(
            source: .delegatedTask,
            outcome: status,
            summary: wakeSummary,
            taskIDs: [taskID.uuidString])
        var message = "Delegated task \"\(record.title)\" [\(status)]: \(projected.summary)"
        let activeSiblings = orchestration.tasks.values
            .filter {
                $0.parentThreadID == parent.id && $0.taskID != taskID
                    && !$0.didNotifyTerminal && !$0.wasCancelled
            }
            .sorted { $0.startedAt < $1.startedAt }
        if !activeSiblings.isEmpty {
            let now = Date()
            let noun = activeSiblings.count == 1 ? "sibling subagent" : "sibling subagents"
            let listed = activeSiblings.prefix(3).map { sibling in
                "\"\(sibling.title)\" (\(Self.elapsedClock(since: sibling.startedAt, relativeTo: now)))"
            }.joined(separator: ", ")
            let extra = activeSiblings.count > 3 ? ", +\(activeSiblings.count - 3) more" : ""
            message +=
                "\n\n[Still running: \(activeSiblings.count) \(noun), \(listed)\(extra). "
                + "If you need all results before acting, you can end your turn and wait for the remaining wake.]"
        }
        let mode: AskWakeDeliveryMode =
            parent.isRunning ? .queue : (!activeSiblings.isEmpty ? .coalesce : .immediate)
        enqueueWake(notification, prompt: message, in: parent.id, mode: mode, generation: record.parentGeneration)
    }

    /// `summary` as its chat stands now, which goes on after an answer or another message from the person.
    func latest(_ summary: BrowserAskStep.DelegatedSummary) -> BrowserAskStep.DelegatedSummary {
        guard let child = visibleThread(summary.childThreadID), !child.turns.isEmpty else { return summary }
        var latest = summary
        let projected = Self.delegatedProjection(for: child, wasCancelled: false)
        let needsInput = child.hasPendingSecretPrompt || child.remoteHasChildPendingApproval
        latest.status = needsInput ? BrowserAskStep.DelegatedSummary.State.needsInput.id : projected.status
        latest.summary = Self.cleanPlainSummary(from: projected.summary, fallback: "\(summary.title) finished")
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
                let bareIndex = turn.steps.firstIndex(where: { step in
                    step.id != stepID
                        && step.delegated == nil
                        && !step.isError
                        && OrbitAskWorkSummary.normalizedToolName(step.toolName) == "delegate_task"
                        && (step.detail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                })
                let bare = bareIndex.map { turn.steps[$0] }
                var step = BrowserAskStep(
                    id: stepID,
                    toolName: "delegate_task",
                    detail: summary.title,
                    kind: .agent,
                    isFinished: isFinished,
                    isError: isError,
                    reasoningOffset: bare?.reasoningOffset ?? turn.reasoning.count,
                    narrationStart: bare?.narrationStart,
                    startedAt: bare?.startedAt ?? .now,
                    finishedAt: isFinished ? .now : nil)
                step.delegated = summary
                // In the bare step's place, so what was said before it and after it stays in order.
                if let bareIndex { turn.steps[bareIndex] = step } else { turn.steps.append(step) }
            }
        }
        save()
    }

    static let maxDelegatedFullSummaryLength = 12_000

    static func delegatedProjection(
        for child: BrowserAskThread,
        wasCancelled: Bool,
        maxSummaryLength: Int = maxDelegatedFullSummaryLength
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
            let clipped = clipText(reply, maxLength: maxSummaryLength)
            return ("result_available", "done", clipped.isEmpty ? String(localized: "Finished.") : clipped)
        case .failed(let message):
            let limit = max(300, min(maxSummaryLength, 2_000))
            let clipped = clipText(message.trimmingCharacters(in: .whitespacesAndNewlines), maxLength: limit)
            return ("result_available", "failed", clipped)
        case .stopped, .redirected:
            return ("result_available", wasCancelled ? "cancelled" : "cancelled", String(localized: "Cancelled."))
        }
    }

    /// Formats a live elapsed duration such as `45s`, `3m 12s`, or `1h 2m`.
    static func elapsedClock(since start: Date, relativeTo now: Date = Date()) -> String {
        let totalSeconds = max(0, Int(now.timeIntervalSince(start)))
        if totalSeconds < 60 { return "\(totalSeconds)s" }
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes < 60 {
            return "\(minutes)m \(seconds)s"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        return "\(hours)h \(remainingMinutes)m"
    }

    /// Strips raw Markdown syntax and skips generic heading-only opening lines (for example `## Finding`).
    static func cleanPlainSummary(from raw: String, fallback: String, maxLength: Int = 140) -> String {
        let genericHeadings: Set<String> = [
            "finding", "findings", "diagnosis", "summary", "result", "results",
            "overview", "analysis", "conclusion", "answer", "notes", "update",
            "status", "details", "report", "root cause", "key findings",
            "final summary", "tldr", "tl dr", "next steps", "fix", "issue",
            "cause", "response",
        ]
        var candidates: [(text: String, isHeading: Bool)] = []
        var inCodeFence = false
        for rawLine in raw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence || trimmed.isEmpty { continue }
            if Self.isMarkdownRuleOrSeparator(trimmed) { continue }
            let isHeading = trimmed.range(of: #"^#{1,6}\s+"#, options: .regularExpression) != nil
            let cleaned = Self.stripMarkdownSyntax(from: trimmed)
            guard !cleaned.isEmpty else { continue }
            candidates.append((cleaned, isHeading))
        }
        guard !candidates.isEmpty else { return clipText(fallback, maxLength: maxLength) }

        var chosenIndex = 0
        while chosenIndex < candidates.count {
            let current = candidates[chosenIndex]
            let normalized = current.text
                .lowercased()
                .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            let wordCount = normalized.split(separator: " ").count
            let isGeneric = wordCount <= 2 && genericHeadings.contains(normalized)
            let isShortHeadingFollowedByMore =
                current.isHeading && wordCount <= 2 && chosenIndex + 1 < candidates.count
            if (isGeneric || isShortHeadingFollowedByMore) && chosenIndex + 1 < candidates.count {
                chosenIndex += 1
                continue
            }
            if isGeneric {
                return clipText(fallback, maxLength: maxLength)
            }
            break
        }
        return clipText(candidates[chosenIndex].text, maxLength: maxLength)
    }

    private static func isMarkdownRuleOrSeparator(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        guard !stripped.isEmpty else { return true }
        let ruleChars = CharacterSet(charactersIn: "-*_|:")
        return stripped.unicodeScalars.allSatisfy { ruleChars.contains($0) } && stripped.count >= 3
    }

    private static func stripMarkdownSyntax(from line: String) -> String {
        var text = line
        // Strip leading blockquote markers, heading hashes, and list bullets.
        while let range = text.range(of: #"^>\s*"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        if let range = text.range(of: #"^#{1,6}\s*"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        if let range = text.range(of: #"^([-*+•]|\d+[.)])\s+"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        // Images ![alt](url) -> alt, Links [label](url) -> label.
        text = text.replacingOccurrences(
            of: #"!\[([^\]]*)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        // Code ticks, strong, strikethrough, and emphasis markers (preserving snake_case underscores).
        text = text.replacingOccurrences(of: "`", with: "")
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "~~", with: "")
        text = text.replacingOccurrences(of: "*", with: "")
        text = text.replacingOccurrences(
            of: #"(?<!\w)_|_(?!\w)"#, with: "", options: .regularExpression)
        // Collapse pipe table rows into readable middot separators.
        if text.hasPrefix("|") || text.hasSuffix("|") {
            let cells = text.split(separator: "|", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            text = cells.joined(separator: " · ")
        }
        return
            text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clipText(_ text: String, maxLength: Int) -> String {
        guard maxLength > 1, text.count > maxLength else { return text }
        let limitIndex = text.index(text.startIndex, offsetBy: maxLength - 1)
        let prefix = String(text[..<limitIndex])
        if maxLength <= 200, let spaceIndex = prefix.lastIndex(of: " "),
            prefix.distance(from: spaceIndex, to: prefix.endIndex) <= 24
        {
            return String(prefix[..<spaceIndex]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

extension AskWakeSource {
    /// What stands for the source in the Waiting bar and on a wake's divider.
    var symbol: String {
        switch self {
        case .delegatedTask: "person.2"
        case .backgroundTask: "terminal"
        case .monitor: "arrow.triangle.pull"
        case .scheduledTask: "clock"
        case .system: "arrow.triangle.2.circlepath"
        }
    }

    /// The Waiting bar's words for `count` tasks that are all of this source.
    func waitingTitle(count: Int) -> String {
        switch self {
        case .backgroundTask:
            count == 1 ? String(localized: "Waiting on 1 command") : String(localized: "Waiting on \(count) commands")
        case .monitor:
            count == 1 ? String(localized: "Waiting on 1 PR") : String(localized: "Waiting on \(count) PRs")
        case .scheduledTask:
            count == 1
                ? String(localized: "Waiting on 1 scheduled task")
                : String(localized: "Waiting on \(count) scheduled tasks")
        case .delegatedTask, .system:
            count == 1 ? String(localized: "Waiting on 1 task") : String(localized: "Waiting on \(count) tasks")
        }
    }
}
