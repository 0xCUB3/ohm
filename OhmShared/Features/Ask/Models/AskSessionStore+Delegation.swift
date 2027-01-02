import Foundation
import OhmCore
import OhmDeviceLink

#if os(macOS)
    import OhmAgentRuntime
#endif

// MARK: - Types

/// What the person lets one `ohm exec` run and its tasks do. It ends with the run, and is never saved.
struct AskRunGrant: Hashable, Sendable {
    /// The skills its agents read, and change nothing in.
    var skillFolders: [String]
    /// The folders its agents work in, whether or not the person approved them for good.
    var folders: Set<String> = []
}

/// A task an agent gave another chat, kept with the chat that gave it until long after it is over.
struct DelegatedTask: Identifiable, Hashable, Sendable, Codable {
    struct Result: Hashable, Sendable, Codable {
        let status: String
        let summary: String
        /// The turn whose reply is the result.
        var turnID: UUID?
        var finishedAt = Date()

        static func cancelled() -> Self {
            .init(
                status: BrowserAskStep.DelegatedSummary.State.cancelled.id, summary: String(localized: "Cancelled."))
        }

        static func failed(_ reason: String) -> Self {
            .init(status: BrowserAskStep.DelegatedSummary.State.failed.id, summary: reason)
        }
    }

    let id: UUID
    let childThreadID: UUID
    let parentTurnID: UUID
    let title: String
    let providerID: String?
    let modelID: String?
    var effortID: String?
    /// The other Mac it runs on.
    let hostDeviceID: UUID?
    let macName: String?
    let worktreePath: String?
    var startedAt = Date()
    private(set) var result: Result?
    var delivery = AskCompletionDelivery()
    /// Whether the other Mac said that it stopped the chat, once it was asked to.
    var stoppedThere: Bool?
    /// Optional Git delegation metadata persisted for restart-safe result import and delivery.
    var baseCommit: String?
    var localRepoPath: String?
    var remoteWorktreePath: String?
    var resultRef: String?
    var resultDeliveryNote: String?
    var gitImportPending: Bool?
    /// What each turn its chat took for it used, by turn. One that says nothing is there too.
    var usageByTurn: [UUID: HarnessUsage]?

    var isOpen: Bool { result == nil }
    var hasPendingGitImport: Bool { gitImportPending == true }
    /// Whether the chat that gave it still has something to do with its result.
    var holdsCompletion: Bool { isOpen || hasPendingGitImport || [.pending, .claimed].contains(delivery.state) }

    mutating func finish(_ result: Result) {
        if isOpen { self.result = result }
    }

    func step(status: String, summary: String) -> BrowserAskStep.DelegatedSummary {
        .init(
            taskID: id, childThreadID: childThreadID, providerID: providerID, title: title, summary: summary,
            status: status, macName: macName)
    }
}

/// A wake for something other than a task, kept with the chat it is for until the chat takes it.
struct AskWake: Identifiable, Hashable, Sendable, Codable {
    var id = UUID()
    let notification: AskWakeNotification
    let prompt: String
    var state = AskCompletionDeliveryState.pending
}

enum DelegatedTaskProgress: String, Sendable {
    case working
    case waitingForChildren = "waiting_for_children"
    case resultAvailable = "result_available"
}

extension BrowserAskThread {
    /// Whether another chat gave this one its task, on this device or another.
    var isDelegatedChild: Bool { parentThreadID != nil || delegatedFrom != nil }
    var isSideChat: Bool { activeColdSummary.map { $0.isSideChat == true } ?? (sideOriginID != nil) }
    var isListedChat: Bool {
        ListedChat().permits(hasParent: parentThreadID != nil, hasOrigin: delegatedFrom != nil, isSide: isSideChat)
    }
    var owesWake: Bool {
        wakes.contains { $0.state == .pending }
            || delegatedTasks.contains { !$0.isOpen && $0.delivery.state == .pending }
    }
    /// Notes the wakes that its turns name as given, and answers whether any wasn't noted yet. Its turns are saved before
    /// the wakes are, so a crash in between leaves one that looks as if it still waits.
    mutating func acknowledgeGivenWakes() -> Bool {
        let given = Set(turns.flatMap { $0.wakeNotification?.wakeIDs ?? [] })
        let late = wakes.indices.filter {
            given.contains(wakes[$0].id) && (wakes[$0].state == .pending || wakes[$0].state == .claimed)
        }
        for index in late { wakes[index].state = .delivered }
        return !late.isEmpty
    }
    /// Has every result and wake that was being given as its process ended wait again, and answers whether there was any.
    /// One whose turn was saved in time is found in it once the turns are read.
    mutating func releaseClaims() -> Bool {
        let claimedTasks = delegatedTasks.indices.filter { delegatedTasks[$0].delivery.state == .claimed }
        let claimedWakes = wakes.indices.filter { wakes[$0].state == .claimed }
        for index in claimedTasks { delegatedTasks[index].delivery.release() }
        for index in claimedWakes { wakes[index].state = .pending }
        return !claimedTasks.isEmpty || !claimedWakes.isEmpty
    }
    /// Whether it asks the person for something other than a yes or a no.
    var asksQuestion: Bool {
        pendingApproval.map { $0.kind == .workspaceMissing } ?? hasPendingPrompt
    }
    var needsPersonsInput: Bool { pendingApproval != nil || hasPendingPrompt || remoteHasChildPendingApproval }
}

/// The tasks agents gave to other chats, and how the turn that gave one away says how it stands.
extension AskSessionStore {
    // MARK: - Types

    struct AskSubagentItem: Identifiable, Hashable, Sendable {
        let childThreadID: UUID
        let taskID: UUID?
        let providerID: String?
        let title: String
        let summary: String
        let state: BrowserAskStep.DelegatedSummary.State
        let startedAt: Date?
        let finishedAt: Date?
        let macName: String?
        let isActive: Bool

        var id: UUID { childThreadID }
        var needsApproval: Bool { state == .needsInput }
        var status: String { state.id }

        @MainActor var displayTitle: String {
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedTitle.isEmpty ? AgentTerminology.shared.subagent : trimmedTitle
        }

        /// The same child as a step of its parent's turn tells of it, so both show one row.
        @MainActor var delegated: BrowserAskStep.DelegatedSummary {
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
        var providerIDs: [String] = []
        var isWaitingForBackground: Bool { waitingSince != nil }
        /// Whether the quiet Waiting line below the last turn should appear — even while a turn runs.
        var showsPanel: Bool {
            isWaitingForBackground || hasChildPendingApproval || backgroundTaskCount > 0 || activeCount > 0
        }
    }

    /// A live source of pending background work (process watches, PR watches, schedules, timers, etc.)
    /// that keeps a thread in the Waiting state and supports cancellation without special-casing per tool.
    struct PendingWorkProvider {
        let id: String
        /// Whether these jobs end when the person stops the chat. What it scheduled goes on.
        var endsWithTurn = true
        let tasks: @MainActor (_ threadID: UUID) -> [AskPendingBackgroundTask]
        let cancelTask: @MainActor (_ threadID: UUID, _ taskID: String) -> Bool
        let cancelAll: @MainActor (_ threadID: UUID) -> Void
    }

    /// What only means something while this process runs. Tasks and wakes are with their chats.
    struct OrchestrationState {
        var waiters: [UUID: [@MainActor () -> Void]] = [:]
        var wakeFlushTasks: [UUID: Task<Void, Never>] = [:]
        var stoppedTasksNoteByThread: [UUID: String] = [:]
        var pendingWorkProviders: [PendingWorkProvider] = []
        /// The tasks being given, by the chat each goes back to, which count before their chats are made.
        var reservations: [UUID: (root: UUID, isLocal: Bool)] = [:]
        /// The `ohm exec` runs that go on, by their chats.
        var runs: [UUID: AskRunGrant] = [:]
        #if os(macOS)
            var delegatedGitRecords: [UUID: DelegatedGitRecord] = [:]
            var resultImportTasks: [UUID: Task<Void, Never>] = [:]
            var resultImportTokens: [UUID: UUID] = [:]
            var delegatedResultNotes: [UUID: String] = [:]
            /// Failed `ohm exec` dispatch attempts, kept across socket reconnects until `finishedRun` collects them.
            var failedRunDispatches: [(runID: UUID, tasks: [AgentDelegatedTaskStatus])] = []
        #endif
    }

    // MARK: - Actions - Tasks

    func delegatedTask(_ id: UUID) -> (parentID: UUID, task: DelegatedTask)? {
        for parent in threads {
            if let task = parent.delegatedTasks.first(where: { $0.id == id }) { return (parent.id, task) }
        }
        return nil
    }

    /// The run that chat `id` works for: its own, or the one its task comes from until that is done. What the person
    /// asks a chat after that is no part of a run.
    func run(of id: UUID) -> UUID? {
        if orchestration.runs[id] != nil { return id }
        guard let (parentID, task) = delegatedTask(of: id), task.isOpen else { return nil }
        return run(of: parentID)
    }

    /// Keeps what turn `turnID` used with the task its chat works on.
    func noteUsage(_ usage: HarnessUsage, of turnID: UUID, in id: UUID) {
        guard let (parentID, task) = delegatedTask(of: id), task.isOpen else { return }
        changeTask(task.id, in: parentID) { $0.usageByTurn = ($0.usageByTurn ?? [:]).merging([turnID: usage]) { $1 } }
    }

    /// What `task` used, with what its chat gave away in turn.
    func usage(of task: DelegatedTask) -> HarnessUsage {
        guard let turns = task.usageByTurn else { return [:] }
        return .total(turns.values + tasks(givenBy: task).map(usage(of:)))
    }

    /// The tasks the chat of `task` gave away for it, and none the person had it give since.
    func tasks(givenBy task: DelegatedTask) -> [DelegatedTask] {
        tasks(of: task.childThreadID) { task.usageByTurn?[$0] != nil }
    }

    func tasks(of id: UUID, givenIn isTurn: (UUID) -> Bool) -> [DelegatedTask] {
        (threadMetadata(id)?.delegatedTasks ?? []).filter { isTurn($0.parentTurnID) }
    }

    /// The task chat `childID` was given, when the chat that gave it runs on this Mac.
    func delegatedTask(of childID: UUID) -> (parentID: UUID, task: DelegatedTask)? {
        guard let parentID = threadMetadata(childID)?.parentThreadID,
            let task = threadMetadata(parentID)?.delegatedTasks.first(where: { $0.childThreadID == childID })
        else { return nil }
        return (parentID, task)
    }

    func childThreads(of parentID: UUID) -> [BrowserAskThread] {
        access(keyPath: \.threads)
        return childThreadIndices(of: parentID).map { threads[$0] }
    }

    /// Whether `chat` runs on another Mac for one of this Mac's own, whose linked devices then find it here.
    func passesOn(_ chat: BrowserAskThread) -> Bool {
        guard chat.hostDeviceID != nil else { return false }
        var (seen, next) = (Set([chat.id]), chat.parentThreadID)
        while let id = next, seen.insert(id).inserted, let parent = threadMetadata(id), parent.hostDeviceID != nil {
            next = parent.parentThreadID
        }
        let root = next.flatMap { threadMetadata($0) }
        return RelayedChat().permits(
            isDelegated: chat.isDelegatedChild, startedHere: root.map { $0.hostDeviceID == nil } == true)
    }

    func changeTask(_ id: UUID, in parentID: UUID, _ change: (inout DelegatedTask) -> Void) {
        update(parentID, touch: false, content: false) { parent in
            guard let index = parent.delegatedTasks.firstIndex(where: { $0.id == id }) else { return }
            change(&parent.delegatedTasks[index])
        }
        backgroundWorkRevision &+= 1
    }

    /// How far the work chat `childID` was given is. One whose own turn ended goes on while its subagents and the jobs
    /// it waits for do.
    func delegatedTaskProgress(of childID: UUID) -> DelegatedTaskProgress {
        #if os(macOS)
            if let (_, task) = delegatedTask(of: childID),
                task.hasPendingGitImport || orchestration.resultImportTasks[task.id] != nil
            {
                return .working
            }
        #endif
        guard let child = threadMetadata(childID) else { return .resultAvailable }
        let isWorking =
            child.turns.last?.state.isRunning == true || child.remoteIsWorking || child.hasPendingPrompt
            || pendingRestarts.contains(childID) || !child.queue.isEmpty && !child.isQueuePaused
        let isOwed = child.owesWake && sendBlocker(in: child) == nil
        let waits =
            isOwed || child.delegatedTasks.contains(where: \.isOpen)
            || childThreads(of: childID).contains(where: \.isRunning)
            || awaitedBackgroundTasks(for: childID).contains { $0.source != .scheduledTask }
            || child.remoteIsWaitingForBackgroundWork && child.remotePendingBackgroundTasks.isEmpty
        if DelegatedResult().permits(hasStarted: child.hasTurns, isWorking: isWorking, waits: waits) {
            return .resultAvailable
        }
        return isWorking || !child.hasTurns ? .working : .waitingForChildren
    }

    /// Brings the task chat `childID` was given up to how that chat stands now. Its result is written down before the
    /// chat that gave it hears of it, and only the first one counts.
    func syncDelegatedTask(of childID: UUID, as outcome: DelegatedTask.Result? = nil) {
        guard let (parentID, task) = delegatedTask(of: childID) else { return }
        sync(task, in: parentID, as: outcome)
    }

    /// The same for every open task whose chat runs on `mac`, one it no longer has included.
    func syncDelegatedTasks(on mac: UUID) {
        for parent in threads {
            for task in parent.delegatedTasks where task.isOpen && task.hostDeviceID == mac {
                sync(task, in: parent.id)
            }
        }
    }

    func sync(_ task: DelegatedTask, in parentID: UUID, as outcome: DelegatedTask.Result? = nil) {
        guard task.isOpen else { return }
        let child = threadMetadata(task.childThreadID)
        let standing = child.map(standing(of:))
        let reached = standing.map {
            DelegatedTask.Result(
                status: $0.state.id,
                summary: Self.cleanPlainSummary(from: $0.summary, fallback: "\(task.title) finished"),
                turnID: child?.turns.last?.id)
        }
        #if os(macOS)
            if outcome == nil, task.hostDeviceID != nil, task.hasPendingGitImport,
                orchestration.resultImportTasks[task.id] != nil
                    || startRemoteResultImportIfNeeded(
                        task: task, in: parentID, child: child,
                        pendingResult: reached ?? .init(status: "done", summary: "\(task.title) finished"))
            {
                return
            }
        #endif
        guard outcome != nil || delegatedTaskProgress(of: task.childThreadID) == .resultAvailable else {
            guard let standing else { return }
            let line = Self.cleanPlainSummary(from: standing.summary, fallback: task.title)
            applyDelegatedSummary(
                task.step(status: standing.state.id, summary: line), to: task.parentTurnID, in: parentID)
            if standing.state == .needsInput { resumeWaiters(for: task.id) }
            return
        }
        let result = outcome ?? reached ?? .failed(String(localized: "Its chat is no longer there."))
        #if os(macOS)
            if outcome == nil, task.hostDeviceID != nil, let child,
                startRemoteResultImportIfNeeded(task: task, in: parentID, child: child, pendingResult: result)
            {
                return
            }
        #endif
        finishDelegatedTask(task, in: parentID, with: result)
    }

    func finishDelegatedTask(_ task: DelegatedTask, in parentID: UUID, with result: DelegatedTask.Result) {
        #if os(macOS)
            orchestration.delegatedGitRecords.removeValue(forKey: task.id)
            orchestration.resultImportTokens.removeValue(forKey: task.id)
            orchestration.resultImportTasks.removeValue(forKey: task.id)
        #endif
        changeTask(task.id, in: parentID) {
            $0.gitImportPending = false
            $0.finish(result)
        }
        applyDelegatedSummary(
            task.step(status: result.status, summary: result.summary), to: task.parentTurnID, in: parentID)
        resumeWaiters(for: task.id)
        if threadMetadata(parentID)?.delegatedTasks.contains(where: \.isOpen) == true {
            scheduleWakeFlush(in: parentID)
        } else {
            flushPendingWakes(in: parentID)
        }
        syncDelegatedTask(of: parentID)
    }

    /// What the result of `task` says in full, which its own chat has.
    func fullSummary(of task: DelegatedTask) -> String {
        guard let result = task.result else { return "" }
        let base: String
        if let turnID = result.turnID, let child = thread(task.childThreadID),
            let turn = child.turns.first(where: { $0.id == turnID })
        {
            base = Self.standing(of: turn, in: child).summary
        } else {
            base = result.summary
        }
        #if os(macOS)
            if let note = orchestration.delegatedResultNotes[task.id] ?? task.resultDeliveryNote {
                return "\(base)\n\n\(note)"
            }
        #endif
        return base
    }

    func resumeWaiters(for taskID: UUID) {
        for waiter in orchestration.waiters.removeValue(forKey: taskID) ?? [] { waiter() }
    }

    /// How chat `child` stands to whoever gave it its task.
    func standing(of child: BrowserAskThread) -> (state: BrowserAskStep.DelegatedSummary.State, summary: String) {
        if let approval = child.pendingApproval { return (.needsInput, approval.summary) }
        guard let turn = child.turns.last else {
            if child.hostDeviceID != nil {
                if child.needsPersonsInput {
                    return (.needsInput, child.questionPreview ?? String(localized: "Waiting for your input"))
                }
                if child.remoteIsWorking || child.remoteIsWaitingForBackgroundWork {
                    return (.running, String(localized: "Working…"))
                }
                return (.done, String(localized: "Finished."))
            }
            return (.running, String(localized: "Starting…"))
        }
        let ended = Self.standing(of: turn, in: child)
        if child.needsPersonsInput { return (.needsInput, ended.summary) }
        let isOver = !ended.state.hasEnded || delegatedTaskProgress(of: child.id) == .resultAvailable
        return isOver ? ended : (.running, ended.summary)
    }

    private static func standing(
        of turn: BrowserAskTurn, in child: BrowserAskThread
    ) -> (state: BrowserAskStep.DelegatedSummary.State, summary: String) {
        func clipped(_ text: String, to limit: Int) -> String {
            clipText(text.trimmingCharacters(in: .whitespacesAndNewlines), maxLength: limit)
        }
        switch turn.state {
        case .running:
            var details: [String] = []
            let completedSteps = turn.steps.count(where: \.isFinished)
            if completedSteps > 0 { details.append("\(completedSteps) \(completedSteps == 1 ? "step" : "steps")") }
            if !turn.reasoning.isEmpty { details.append("\(turn.reasoning.count) reasoning chars") }
            if !turn.reply.isEmpty { details.append("\(turn.reply.count) reply chars") }
            let elapsed = Int(max(0, Date().timeIntervalSince(turn.startedAt)))
            if elapsed > 0 { details.append("\(elapsed)s") }
            let base = child.shortLiveSummary
            return (.running, details.isEmpty ? base : "\(base) (\(details.joined(separator: ", ")))")
        case .done:
            let reply = clipped(turn.reply, to: 12_000)
            return (.done, reply.isEmpty ? String(localized: "Finished.") : reply)
        case .failed(let message): return (.failed, clipped(message, to: 2_000))
        case .stopped where turn.endedByQuit: return (.failed, String(localized: "Interrupted when Ohm quit"))
        case .stopped, .redirected: return (.cancelled, String(localized: "Cancelled."))
        }
    }

    // MARK: - Actions - Stopping

    func discardDelegatedResult(_ taskID: UUID, in parentID: UUID) {
        #if os(macOS)
            orchestration.resultImportTokens.removeValue(forKey: taskID)
            orchestration.resultImportTasks.removeValue(forKey: taskID)?.cancel()
        #endif
        changeTask(taskID, in: parentID) {
            $0.gitImportPending = false
            $0.delivery.dispose()
        }
    }

    /// Stops chat `id` and every task it gave away, each chat once, and turns away what would still have woken one of
    /// them. With `onlyOpen`, a task that is done is left alone, since its chat may by now work for the person. Returns
    /// how many were at work.
    @discardableResult
    func stopDelegatedTasks(from id: UUID, onlyOpen: Bool = false, seen: inout Set<UUID>) -> Int {
        guard seen.insert(id).inserted, let chat = threadMetadata(id) else { return 0 }
        disposePendingWakes(in: id)
        endRun(of: id)
        var stopped = chat.isRunning ? 1 : 0
        // Cancel this task and dispose its wake before its own children so cancelling them can't finish it or wake its
        // parent.
        if let (parentID, task) = delegatedTask(of: id) {
            discardDelegatedResult(task.id, in: parentID)
            if let mac = task.hostDeviceID,
                task.isOpen || chat.isRunning || chat.remoteIsWaitingForBackgroundWork
            {
                changeTask(task.id, in: parentID) { $0.stoppedThere = false }
                Task { [weak self] in await self?.confirmStops(on: mac) }
            }
            sync(task, in: parentID, as: .cancelled())
        }
        for task in chat.delegatedTasks where !onlyOpen || task.isOpen {
            stopped += stopDelegatedTasks(from: task.childThreadID, onlyOpen: onlyOpen, seen: &seen)
        }
        return stopped
    }

    /// Asks `mac` to stop each chat that was stopped here, until it says that it did.
    func confirmStops(on mac: UUID) async {
        for parent in threads {
            for task in parent.delegatedTasks where task.hostDeviceID == mac && task.stoppedThere == false {
                let last = threadMetadata(task.childThreadID)?.turns.last
                // Someone went on with it there since.
                if let last, !last.isSystemWake, let ended = task.result?.finishedAt, last.startedAt > ended {
                    changeTask(task.id, in: parent.id) { $0.stoppedThere = nil }
                    continue
                }
                guard let isStopped = await remote.stopSession(task.childThreadID, on: mac) else { return }
                // One its Mac never listed never began there.
                guard isStopped || threadMetadata(task.childThreadID)?.remoteVersion == nil else { continue }
                changeTask(task.id, in: parent.id) { $0.stoppedThere = true }
            }
        }
    }

    /// Cancels a single delegated subagent.
    func cancelSubagent(childThreadID: UUID) {
        guard let child = threadMetadata(childThreadID) else { return }
        if child.isRunning || delegatedTask(of: childThreadID)?.task.isOpen == true {
            stop(childThreadID)
        } else if child.remoteIsWorking, let mac = child.hostDeviceID, let session = child.remoteSessionID {
            stopRemoteSubagent(session, on: mac)
        } else {
            cancelAllPendingWork(in: childThreadID)
        }
        backgroundWorkRevision &+= 1
    }

    /// Whether a visible subagent can be stopped from this device (its remote Mac must be reachable).
    func canStopSubagent(_ childThreadID: UUID) -> Bool {
        guard let child = visibleThread(childThreadID) else { return false }
        if let mac = child.hostDeviceID { return canReach(mac) }
        return true
    }

    private func stopRemoteSubagent(_ session: UUID, on mac: UUID) {
        let remote = remote
        Task { [weak self] in
            guard await remote.stopSession(session, on: mac) != nil else { return }
            await self?.syncChats(with: mac)
        }
    }

    /// Cancels every active subagent, pending wake, and background task for `threadID`, on the Mac that runs it.
    func cancelAllPendingWork(in threadID: UUID) {
        stopPendingWorkOnMac(of: threadID)
        disposePendingWakes(in: threadID)
        var seen: Set<UUID> = [threadID]
        for task in threadMetadata(threadID)?.delegatedTasks ?? [] {
            stopDelegatedTasks(from: task.childThreadID, seen: &seen)
        }
        for provider in orchestration.pendingWorkProviders { provider.cancelAll(threadID) }
        backgroundWorkRevision &+= 1
        syncDelegatedTask(of: threadID)
    }

    /// Whether pending background work for `thread` can actually be stopped from this device: its Mac stops its own,
    /// while it can be reached.
    func canCancelPendingWork(in thread: BrowserAskThread) -> Bool {
        if let mac = thread.hostDeviceID, !canReach(mac) { return false }
        return isWaitingForBackgroundWork(for: thread.id)
            || !awaitedBackgroundTasks(for: thread.id).isEmpty
            || subagents(of: thread.id).contains(where: \.isActive)
    }

    // MARK: - Actions - Standing

    /// Snapshot of subagent activity, child approvals, and deterministic `waitingSince` for `threadID`.
    func subagentSummary(for threadID: UUID, visibleOnly: Bool = false) -> AskSubagentSummary {
        _ = backgroundWorkRevision
        access(keyPath: \.threads)
        return subagentSummarySnapshot(for: threadID, visibleOnly: visibleOnly)
    }

    /// Unobserved snapshot of subagent activity for shell summary computation.
    func subagentSummarySnapshot(for threadID: UUID, visibleOnly: Bool = false) -> AskSubagentSummary {
        guard let index = threadIndex(threadID) else { return .init() }
        let parent = threadSnapshot(at: index)
        var children = childThreadIndices(of: threadID).map { threadSnapshot(at: $0) }
        var tasks = parent.delegatedTasks
        if visibleOnly {
            guard isVisible(parent) else { return .init() }
            children.removeAll { !isVisible($0) }
            // The task history outlives deleted chats and includes chats behind locked Spaces.
            let visibleIDs = Set(children.map(\.id))
            tasks.removeAll { !visibleIDs.contains($0.childThreadID) }
        }
        let given = Dictionary(tasks.map { ($0.childThreadID, $0) }, uniquingKeysWith: { $1 })
        var starts: [UUID: Date] = given.filter { $0.value.isOpen }.mapValues(\.startedAt)
        // A chat whose Mac is another one has its subagents here, but not the tasks it gave them.
        for child in children
        where child.needsPersonsInput || given[child.id] == nil && (child.isRunning || child.remoteIsWorking) {
            starts[child.id] = starts[child.id] ?? child.runningTurn?.startedAt ?? child.updatedAt
        }
        let jobs = awaitedBackgroundTasksSnapshot(for: threadID)
        var waitingSince: Date?
        if !parent.isRunning {
            if let earliest = (starts.values + jobs.map(\.startedAt)).min() {
                waitingSince = earliest
                if let last = parent.turns.last, let finishedAt = last.finishedAt, earliest >= last.startedAt {
                    waitingSince = max(earliest, finishedAt)
                }
            } else if parent.hostDeviceID != nil, parent.remoteIsWaitingForBackgroundWork {
                waitingSince = parent.remoteWaitingSince ?? parent.turns.last?.finishedAt ?? parent.updatedAt
            }
        }
        var providerIDs: [String] = []
        var seenProviders = Set<String>()
        for id in tasks.reversed().compactMap(\.providerID)
            + children.reversed().compactMap({ $0.providerID ?? $0.turns.last?.providerID })
        {
            let key = id.lowercased()
            if seenProviders.insert(key).inserted { providerIDs.append(id) }
        }
        return AskSubagentSummary(
            activeCount: starts.count, totalCount: Set(children.map(\.id)).union(given.keys).count,
            backgroundTaskCount: jobs.count,
            hasChildPendingApproval: (!visibleOnly && parent.remoteHasChildPendingApproval)
                || children.contains(where: \.needsPersonsInput),
            waitingSince: waitingSince,
            providerIDs: providerIDs)
    }

    func waitingSince(for threadID: UUID) -> Date? { subagentSummary(for: threadID).waitingSince }

    func hasChildPendingApproval(for threadID: UUID) -> Bool {
        subagentSummary(for: threadID).hasChildPendingApproval
    }

    func isWaitingForBackgroundWork(for threadID: UUID) -> Bool {
        subagentSummary(for: threadID).isWaitingForBackground
    }

    /// Authoritative lifecycle state combining the thread's own turn state with live subagent
    /// approvals and background waiting state.
    func effectiveLifecycleState(of thread: BrowserAskThread) -> BrowserAskLifecycleState {
        effectiveLifecycleState(of: thread, subagents: subagentSummary(for: thread.id))
    }

    func effectiveLifecycleStateSnapshot(of thread: BrowserAskThread) -> BrowserAskLifecycleState {
        effectiveLifecycleState(of: thread, subagents: subagentSummarySnapshot(for: thread.id))
    }

    func effectiveLifecycleState(
        of thread: BrowserAskThread, subagents summary: AskSubagentSummary
    ) -> BrowserAskLifecycleState {
        if thread.hostDeviceID != nil, thread.runningTurn?.isReconnecting == true { return .unreachable }
        if thread.pendingApproval != nil || thread.hasPendingPrompt || summary.hasChildPendingApproval
            || thread.leftToPerson != nil
        {
            return .needsInput
        }
        if thread.isRunning { return .working }
        if summary.isWaitingForBackground { return .waiting }
        return thread.lifecycleState
    }

    /// Moving a chat blocks settling it without changing its run or unread status.
    func settleBlocker(for id: UUID, status: BrowserAskLifecycleState) -> String? {
        transit(of: id)?.label ?? status.settleBlocker
    }

    func settleBlocker(for thread: BrowserAskThread) -> String? {
        settleBlocker(for: thread.id, status: effectiveLifecycleState(of: thread))
    }

    func canSettle(_ thread: BrowserAskThread) -> Bool {
        !thread.isSettled && settleBlocker(for: thread) == nil
    }

    /// The subagents of `threadID`, those that need the person first and then those at work.
    func subagents(of threadID: UUID) -> [AskSubagentItem] {
        subagentItems(from: childThreads(of: threadID), in: threadID)
    }

    /// The visible subagents of `threadID`, excluding any child belonging to or touching a locked Space.
    func visibleSubagents(of threadID: UUID) -> [AskSubagentItem] {
        guard visibleThread(threadID) != nil else { return [] }
        return subagentItems(from: childThreads(of: threadID).filter(isVisible), in: threadID)
    }

    private func subagentItems(from children: [BrowserAskThread], in threadID: UUID) -> [AskSubagentItem] {
        _ = backgroundWorkRevision
        let given = threadMetadata(threadID)?.delegatedTasks ?? []
        return children.map { child in
            let task = given.first { $0.childThreadID == child.id }
            let standing = standing(of: child)
            let last = child.turns.last
            let isActive = !standing.state.hasEnded
            return AskSubagentItem(
                childThreadID: child.id, taskID: child.delegatedTaskID,
                providerID: child.providerID ?? last?.providerID,
                title: child.title,
                summary: Self.cleanPlainSummary(
                    from: standing.summary,
                    fallback: isActive ? String(localized: "Working…") : "\(child.title) finished"),
                state: standing.state, startedAt: child.runningTurn?.startedAt ?? task?.startedAt ?? last?.startedAt,
                finishedAt: isActive ? nil : last?.finishedAt ?? child.updatedAt,
                macName: host(of: child).flatMap { $0.isLocal ? nil : $0.name }, isActive: isActive)
        }.sorted { lhs, rhs in
            let ranks = [lhs, rhs].map { $0.needsApproval ? 0 : $0.isActive ? 1 : 2 }
            if ranks[0] != ranks[1] { return ranks[0] < ranks[1] }
            let dates = [lhs, rhs].map { $0.startedAt ?? .distantPast }
            return dates[0] != dates[1] ? dates[0] < dates[1] : lhs.title < rhs.title
        }
    }

    /// `summary` as its chat stands now, which goes on after an answer or another message from the person.
    func latest(_ summary: BrowserAskStep.DelegatedSummary) -> BrowserAskStep.DelegatedSummary {
        guard let child = visibleThread(summary.childThreadID), !child.turns.isEmpty else { return summary }
        if let result = delegatedTask(summary.taskID)?.task.result, result.status == "cancelled",
            let last = child.turns.last, !last.state.isRunning, last.startedAt <= result.finishedAt
        {
            var latest = summary
            latest.status = result.status
            latest.summary = result.summary
            return latest
        }
        var latest = summary
        let standing = standing(of: child)
        latest.status = standing.state.id
        latest.summary = Self.cleanPlainSummary(from: standing.summary, fallback: "\(summary.title) finished")
        return latest
    }

    /// The model that answers in `chat`, or else its provider.
    func modelTitle(of chat: BrowserAskThread) -> String? {
        let last = chat.turns.last
        let provider = provider(chat.providerID ?? last?.providerID, for: chat.hostDeviceID)
        let model = provider?.models.first { $0.id == chat.modelID ?? last?.modelID }
        return model?.title ?? last?.modelTitle ?? provider?.title
    }

    /// The folder `chat` works in and the Mac it runs on, where that is another one.
    func place(of chat: BrowserAskThread) -> String? {
        let folder = chat.workspacePath.map { name(of: AskFolder(hostID: chat.hostDeviceID, path: $0)) }
        let host = chat.hostDeviceID == nil ? nil : host(of: chat).flatMap { $0.isLocal ? nil : $0.name }
        let names = [folder, host].compactMap(\.self)
        return names.isEmpty ? nil : names.joined(separator: " · ")
    }

    /// The chat an agent named `id`, which a paired device may keep under an ID of its own.
    func namedChat(_ id: UUID) -> BrowserAskThread? {
        let found = thread(id) ?? threads.first { $0.remoteSessionID == id }.flatMap { thread($0.id) }
        return found.flatMap { isVisible($0) ? $0 : nil }
    }

    // MARK: - Actions - Background Work

    func registerPendingWorkProvider(_ provider: PendingWorkProvider) {
        if let idx = orchestration.pendingWorkProviders.firstIndex(where: { $0.id == provider.id }) {
            orchestration.pendingWorkProviders[idx] = provider
        } else {
            orchestration.pendingWorkProviders.append(provider)
        }
        backgroundWorkRevision &+= 1
    }

    /// Takes note that a job of some chat came or went. One that ended without a wake may have been all that a subagent
    /// still waited for, so it is looked at again once a wake had the time to come.
    func notifyBackgroundWorkChanged() {
        backgroundWorkRevision &+= 1
        guard threads.contains(where: { $0.delegatedTasks.contains(where: \.isOpen) }) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            for parent in threads {
                for task in parent.delegatedTasks
                where task.isOpen && threadMetadata(task.childThreadID)?.turns.last?.state == .done {
                    sync(task, in: parent.id)
                }
            }
        }
    }

    /// The background jobs that chat `threadID` waits for, here or on its Mac.
    func awaitedBackgroundTasks(for threadID: UUID) -> [AskPendingBackgroundTask] {
        _ = backgroundWorkRevision
        access(keyPath: \.threads)
        return awaitedBackgroundTasksSnapshot(for: threadID)
    }

    private func awaitedBackgroundTasksSnapshot(for threadID: UUID) -> [AskPendingBackgroundTask] {
        var seen = Set<String>()
        let remote = threadMetadataSnapshot(threadID).flatMap {
            $0.hostDeviceID == nil ? nil : $0.remotePendingBackgroundTasks
        }
        let all = orchestration.pendingWorkProviders.flatMap { $0.tasks(threadID) } + (remote ?? [])
        return all.filter { seen.insert($0.id).inserted }
    }

    /// Cancels a single tracked background job, stopping its underlying watcher and disposing its pending wakes.
    func cancelBackgroundTask(id taskID: String, in threadID: UUID) {
        let title = awaitedBackgroundTasks(for: threadID).first { $0.id == taskID }?.title
        let isWatched = orchestration.pendingWorkProviders.map { $0.cancelTask(threadID, taskID) }.contains(true)
        let hadWake = disposeWakes(in: threadID) { $0.notification.taskIDs.contains(taskID) }.isEmpty == false
        guard isWatched || hadWake else { return }
        noteStopped([isWatched ? title : nil].compactMap(\.self), in: threadID)
        backgroundWorkRevision &+= 1
        syncDelegatedTask(of: threadID)
    }

    // MARK: - Actions - Wakes

    /// Wakes chat `threadID` once it is idle. What else came for it meanwhile goes along in the same turn. One that comes
    /// while a Space of the chat is locked waits with it until that opens. A chat that touches a private Space is never
    /// woken, since what came for it would be saved.
    @discardableResult
    func enqueueWake(
        _ notification: AskWakeNotification, prompt: String, in threadID: UUID,
        mode: AskWakeDeliveryMode = .immediate, generation: UInt64? = nil
    ) -> UUID? {
        guard generation == nil || generation == currentCancellationGeneration(for: threadID),
            let target = threadMetadata(threadID), !touchesPrivateSpace(target)
        else { return nil }
        let wake = AskWake(notification: notification, prompt: prompt)
        update(threadID, touch: false, content: false) {
            $0.wakes = $0.wakes.filter { $0.state == .pending } + [wake]
        }
        if mode == .coalesce { scheduleWakeFlush(in: threadID) } else { flushPendingWakes(in: threadID) }
        return wake.id
    }

    /// Gives every chat that Space `spaceID` kept shut what came for it meanwhile, as far as its other Spaces let it.
    func spaceUnlocked(_ spaceID: UUID) {
        let spaceOfTab = spaceIDForTab ?? { _ in nil }
        for chat in threads where chat.owesWake {
            let touched = chat.touchedSpaceIDs(spaceIDForTab: spaceOfTab)
            if touched.contains(spaceID) || self.spaceID(of: chat) == spaceID { flushPendingWakes(in: chat.id) }
        }
    }

    private func scheduleWakeFlush(in threadID: UUID) {
        guard orchestration.wakeFlushTasks[threadID] == nil else { return }
        let delay = wakeCoalesceDelay
        orchestration.wakeFlushTasks[threadID] = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            self?.flushPendingWakes(in: threadID)
        }
    }

    /// Gives chat `threadID` every result and wake that is there for it, in one turn. While it can't take one they
    /// stay with it, and what comes during the turn makes up the next.
    func flushPendingWakes(in threadID: UUID) {
        orchestration.wakeFlushTasks.removeValue(forKey: threadID)?.cancel()
        // A turn a restart cut short goes on first, and takes the wakes that came meanwhile when it ends.
        guard let target = threadMetadata(threadID), target.owesWake, !target.isRunning, !isSuspended,
            !pendingRestarts.contains(threadID), isVisible(target), sendBlocker(in: target) == nil
        else { return }
        hydrateInPlace(threadID, evict: false, waitForPendingWrite: true)
        guard let parent = threadMetadata(threadID), !parent.isCold else { return }
        // A crash may have come between a wake and the note that it was given, but the turn itself names its tasks.
        let told = Set(parent.turns.flatMap { $0.wakeNotification?.taskIDs ?? [] })
        let batch = 1 + (parent.delegatedTasks.map(\.delivery.generation).max() ?? 0)
        var results: [DelegatedTask] = []
        var others: [AskWake] = []
        update(threadID, touch: false, content: false) { chat in
            for index in chat.delegatedTasks.indices {
                let task = chat.delegatedTasks[index]
                #if os(macOS)
                    if task.hasPendingGitImport || orchestration.resultImportTasks[task.id] != nil {
                        continue
                    }
                #endif
                if told.contains(task.id.uuidString) {
                    chat.delegatedTasks[index].delivery.acknowledge(isFinished: !task.isOpen)
                } else if chat.delegatedTasks[index].delivery.claim(
                    isFinished: !task.isOpen, isParentIdle: true, batch: batch)
                {
                    results.append(task)
                }
            }
            for index in chat.wakes.indices where chat.wakes[index].state == .pending {
                others.append(chat.wakes[index])
                chat.wakes[index].state = .claimed
            }
        }
        let items = results.map(wake(for:)) + others
        guard !items.isEmpty else { return }
        let (turnID, claimed) = (UUID(), Set(results.map(\.id)))
        var (notification, prompt) = Self.coalesced(items)
        notification.wakeIDs = others.map(\.id)
        send(
            claimed.isEmpty ? prompt : prompt + stillRunningNote(for: parent), in: threadID, turnID: turnID,
            clearsPendingAttachments: false, wakeNotification: notification)
        let isGiven = threadMetadata(threadID)?.turns.last?.id == turnID
        update(threadID, touch: false, content: false) { chat in
            for index in chat.delegatedTasks.indices where claimed.contains(chat.delegatedTasks[index].id) {
                if isGiven {
                    chat.delegatedTasks[index].delivery.deliver()
                } else {
                    chat.delegatedTasks[index].delivery.release()
                }
            }
            for index in chat.wakes.indices where chat.wakes[index].state == .claimed {
                chat.wakes[index].state = isGiven ? .delivered : .pending
            }
        }
    }

    private func wake(for task: DelegatedTask) -> AskWake {
        let status = task.result?.status ?? ""
        // The divider says only this much; the agent reads the whole summary in its prompt.
        let line = Self.clipText("\(task.title) \(status == "done" ? "finished" : status)", maxLength: 140)
        return AskWake(
            notification: .init(
                source: .delegatedTask, outcome: status, summary: line, taskIDs: [task.id.uuidString]),
            prompt: "Delegated task \"\(task.title)\" [\(status)]: \(fullSummary(of: task))")
    }

    private func stillRunningNote(for parent: BrowserAskThread) -> String {
        let open = parent.delegatedTasks.filter(\.isOpen)
        guard !open.isEmpty else { return "" }
        let noun = open.count == 1 ? "sibling subagent" : "sibling subagents"
        let listed = open.prefix(3).map { "\"\($0.title)\" (\(Self.elapsedClock(since: $0.startedAt)))" }
            .joined(separator: ", ")
        let extra = open.count > 3 ? ", +\(open.count - 3) more" : ""
        return "\n\n[Still running: \(open.count) \(noun), \(listed)\(extra). "
            + "If you need all results before acting, you can end your turn and wait for the remaining wake.]"
    }

    @discardableResult
    private func disposeWakes(in threadID: UUID, where matches: (AskWake) -> Bool) -> [AskWake] {
        let gone = threadMetadata(threadID)?.wakes.filter { $0.state == .pending && matches($0) } ?? []
        guard !gone.isEmpty else { return [] }
        update(threadID, touch: false, content: false) { chat in
            for index in chat.wakes.indices where gone.contains(chat.wakes[index]) {
                chat.wakes[index].state = .disposed
            }
        }
        return gone
    }

    /// Turns away everything that would still wake chat `threadID`, and notes it so the next turn knows what won't
    /// report.
    func disposePendingWakes(in threadID: UUID) {
        orchestration.wakeFlushTasks.removeValue(forKey: threadID)?.cancel()
        var names = disposeWakes(in: threadID) { _ in true }.map(\.notification.summary)
        let owed = threadMetadata(threadID)?.delegatedTasks.filter { $0.delivery.state == .pending } ?? []
        names += owed.map(\.title)
        if !owed.isEmpty {
            update(threadID, touch: false, content: false) { chat in
                for index in chat.delegatedTasks.indices { chat.delegatedTasks[index].delivery.dispose() }
            }
        }
        let watched = awaitedBackgroundTasks(for: threadID)
        for provider in orchestration.pendingWorkProviders where provider.endsWithTurn { provider.cancelAll(threadID) }
        let kept = Set(awaitedBackgroundTasks(for: threadID).map(\.id))
        names += watched.filter { !kept.contains($0.id) }.map(\.title)
        guard !names.isEmpty else { return }
        backgroundWorkRevision &+= 1
        noteStopped(names, in: threadID)
    }

    private func noteStopped(_ names: [String], in threadID: UUID) {
        var seen = Set<String>()
        let names = names.filter { !$0.allSatisfy(\.isWhitespace) && seen.insert($0).inserted }
        orchestration.stoppedTasksNoteByThread[threadID] =
            names.isEmpty
            ? "Pending background wakeups were stopped and will not auto-report."
            : "Stopped tasks will not auto-report: \(names.joined(separator: ", "))."
    }

    func wakeDeliveryState(for wakeID: UUID) -> AskCompletionDeliveryState? {
        threads.lazy.flatMap(\.wakes).first { $0.id == wakeID }?.state
    }

    func stoppedTasksNote(for threadID: UUID) -> String? { orchestration.stoppedTasksNoteByThread[threadID] }

    private static func coalesced(_ items: [AskWake]) -> (notification: AskWakeNotification, prompt: String) {
        guard items.count > 1 else { return (items[0].notification, items[0].prompt) }
        let (sources, outcomes) = (Set(items.map(\.notification.source)), Set(items.map(\.notification.outcome)))
        let source = sources.count == 1 ? items[0].notification.source : .system
        var seen = Set<String>()
        return (
            .init(
                source: source, outcome: outcomes.count == 1 ? items[0].notification.outcome : "coalesced",
                summary: source == .delegatedTask
                    ? String(localized: "\(items.count) subagents finished")
                    : items.map(\.notification.summary).joined(separator: " | "),
                taskIDs: items.flatMap(\.notification.taskIDs).filter { seen.insert($0).inserted }),
            items.map(\.prompt).joined(separator: "\n")
        )
    }

    // MARK: - Actions - Parent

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
        guard let targetTurnID,
            threadMetadata(parentThreadID)?.turns.contains(where: { $0.steps.contains { $0.delegated == summary } })
                != true
        else { return }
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
        case .monitor: "waveform.path.ecg"
        case .download: "arrow.down.circle"
        case .scheduledTask: "clock"
        case .system: "bolt.fill"
        }
    }

    /// The Waiting bar's words for `count` tasks that are all of this source.
    func waitingTitle(count: Int) -> String {
        switch self {
        case .backgroundTask:
            count == 1 ? String(localized: "Waiting on 1 command") : String(localized: "Waiting on \(count) commands")
        case .monitor:
            count == 1 ? String(localized: "Waiting on 1 monitor") : String(localized: "Waiting on \(count) monitors")
        case .download:
            count == 1 ? String(localized: "Waiting on 1 download") : String(localized: "Waiting on \(count) downloads")
        case .scheduledTask:
            count == 1
                ? String(localized: "Waiting on 1 timer")
                : String(localized: "Waiting on \(count) timers")
        case .delegatedTask, .system:
            count == 1 ? String(localized: "Waiting on 1 task") : String(localized: "Waiting on \(count) tasks")
        }
    }
}
