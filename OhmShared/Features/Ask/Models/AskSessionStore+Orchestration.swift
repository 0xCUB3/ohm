import Foundation
import OhmCore

#if os(macOS)
    import OhmAgentRuntime
#endif

#if os(macOS)
    /// Cross-provider, multi-Mac subagent delegation and thread orchestration backed by `AskSessionStore`.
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

        // MARK: - Actions - Host Factory

        /// Builds an `AgentOrchestrationHost` scoped to `threadID` / `turnID`.
        func orchestrationHost(for threadID: UUID, turnID: UUID) -> any AgentOrchestrationHost {
            StoreOrchestrationHost(store: self, parentThreadID: threadID, parentTurnID: turnID)
        }

        // MARK: - Actions - Capabilities

        func orchestratorCapabilities(
            for parentThreadID: UUID,
            search: String?
        ) -> AgentOrchestratorCapabilities {
            let parent = thread(parentThreadID)
            let selection = parent.map(self.selection(of:)) ?? defaultSelection(for: parent?.hostDeviceID)
            let dial = dial(of: parentThreadID)
            let needle = search?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

            let macs: [AgentOrchestratorMacInfo] = hosts.map { host in
                let list = providers(for: host.id).compactMap { provider -> AgentOrchestratorProviderInfo? in
                    let models = provider.models.compactMap { model -> AgentOrchestratorModelInfo? in
                        if !needle.isEmpty {
                            let haystack = "\(host.name) \(provider.id) \(provider.title) \(model.id) \(model.title)"
                                .lowercased()
                            guard haystack.contains(needle) else { return nil }
                        }
                        return AgentOrchestratorModelInfo(
                            id: model.id,
                            label: model.title,
                            isDefault: model.isDefault,
                            defaultEffort: model.defaultEffortID,
                            efforts: model.efforts.map { AgentOrchestratorEffortInfo(id: $0.id, label: $0.title) })
                    }
                    if !needle.isEmpty, models.isEmpty {
                        let providerHaystack = "\(host.name) \(provider.id) \(provider.title)".lowercased()
                        guard providerHaystack.contains(needle) else { return nil }
                    }
                    return AgentOrchestratorProviderInfo(
                        id: provider.id,
                        label: provider.title,
                        isReady: provider.isReady,
                        status: provider.status,
                        models: models)
                }
                return AgentOrchestratorMacInfo(
                    deviceID: host.id?.uuidString,
                    name: host.name,
                    isLocal: host.isLocal,
                    isReachable: host.isReachable,
                    providers: list)
            }

            return AgentOrchestratorCapabilities(
                currentProvider: selection.providerID,
                currentModel: selection.modelID,
                currentEffort: selection.effortID,
                trustDial: dial.rawValue,
                delegationDepth: parent?.delegatedDepth ?? 0,
                maxDelegationDepth: AgentDelegationLimits.maxDepth,
                macs: macs)
        }

        // MARK: - Actions - Target Resolution

        private static func nonEmpty(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }

        private func resolveHost(named rawMac: String?) throws -> BrowserAskHost {
            guard let trimmed = rawMac?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                guard let localHost = hosts.first(where: \.isLocal) ?? hosts.first else {
                    throw AgentDelegationError.macNotFoundOrUnreachable("local")
                }
                return localHost
            }
            let targetUUID = UUID(uuidString: trimmed)
            let match = hosts.first { host in
                if let targetUUID, host.id == targetUUID { return true }
                if host.isLocal, trimmed.lowercased() == "local" || trimmed.lowercased() == "this mac" { return true }
                return host.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
            }
            guard let match, match.isReachable else {
                throw AgentDelegationError.macNotFoundOrUnreachable(trimmed)
            }
            return match
        }

        private func resolveSelection(
            target: AgentOrchestrationTarget?,
            on host: BrowserAskHost,
            fallbackParent: BrowserAskThread?
        ) throws -> (providerID: String?, modelID: String?, effortID: String?) {
            let hostProviders = providers(for: host.id)
            let chosenProvider: BrowserAskProvider?
            if let requested = target?.provider?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
                let lower = requested.lowercased()
                chosenProvider = hostProviders.first {
                    $0.id.lowercased() == lower || $0.title.localizedCaseInsensitiveCompare(requested) == .orderedSame
                }
                if let chosenProvider {
                    guard chosenProvider.isReady else {
                        throw AgentDelegationError.providerUnavailable(chosenProvider.title)
                    }
                } else if !hostProviders.isEmpty {
                    throw AgentDelegationError.providerUnavailable(requested)
                }
            } else if let parentProvider = fallbackParent?.providerID,
                host.id == fallbackParent?.hostDeviceID,
                let match = hostProviders.first(where: { $0.id == parentProvider && $0.isReady })
            {
                chosenProvider = match
            } else {
                chosenProvider = hostProviders.first(where: \.isReady) ?? hostProviders.first
            }

            let providerID = chosenProvider?.id ?? target?.provider ?? defaultSelection(for: host.id).providerID
            let requestedModel = target?.model?.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedModel = requestedModel.flatMap { req in
                chosenProvider?.models.first {
                    $0.id == req || $0.title.localizedCaseInsensitiveCompare(req) == .orderedSame
                }
            }
            let modelID =
                matchedModel?.id
                ?? (requestedModel?.isEmpty == false ? requestedModel : nil)
                ?? chosenProvider?.defaultModel?.id
                ?? (chosenProvider?.id == fallbackParent?.providerID ? fallbackParent?.modelID : nil)
            let effortID =
                Self.nonEmpty(target?.effort)
                ?? matchedModel?.defaultEffortID
                ?? chosenProvider?.defaultModel?.defaultEffortID
            return (providerID, modelID, effortID)
        }

        // MARK: - Actions - Subagent Delegation

        func delegateTask(
            _ request: AgentDelegateTaskRequest,
            from parentThreadID: UUID,
            turn parentTurnID: UUID
        ) async throws -> AgentDelegatedTaskResult {
            guard let parent = thread(parentThreadID), isVisible(parent) else {
                throw AgentDelegationError.privateOrLocked
            }
            if parent.delegatedDepth >= AgentDelegationLimits.maxDepth {
                throw AgentDelegationError.depthExceeded(maxDepth: AgentDelegationLimits.maxDepth)
            }
            let host = try resolveHost(named: request.target?.mac)
            let sel = try resolveSelection(target: request.target, on: host, fallbackParent: parent)

            let taskID = UUID()
            let title = Self.nonEmpty(request.title) ?? ChatTitle.local(for: request.task)

            var workspacePath = host.id == parent.hostDeviceID ? parent.workspacePath : nil
            var worktreePath: String?
            if request.isolation == .worktree, host.isLocal, let repo = parent.workspacePath, !repo.isEmpty {
                let created = try await AgentWorktreeManager.createWorktree(
                    repoPath: repo, taskID: taskID, title: title)
                workspacePath = created.path
                worktreePath = created.path
            }

            // Strict privilege bound: child never exceeds parent's trust dial.
            let parentDial = TrustDialMode.strictest(dial(of: parentThreadID), request.callerTrustDial)
            let folderDial = workspacePath.flatMap { host.isLocal ? entry(of: AskFolder(path: $0)).settings.dial : nil }
            let childCeiling = folderDial.map { TrustDialMode.strictest(parentDial, $0) } ?? parentDial

            var child = BrowserAskThread(
                id: UUID(),
                title: title,
                hostDeviceID: host.id,
                workspacePath: workspacePath,
                providerID: sel.providerID,
                modelID: sel.modelID,
                effortID: sel.effortID,
                spaceID: parent.spaceID,
                awaitsTitle: false)
            child.parentThreadID = parent.id
            child.delegatedTaskID = taskID
            child.delegatedRole = request.role
            child.delegatedDepth = parent.delegatedDepth + 1
            child.delegatedWorktreePath = worktreePath
            child.delegatedTrustCeiling = childCeiling
            child.isFolderAgents = true

            threads.insert(child, at: 0)
            orchestration.tasks[taskID] = DelegatedTaskRecord(
                taskID: taskID,
                parentThreadID: parent.id,
                parentTurnID: parentTurnID,
                childThreadID: child.id,
                title: title,
                providerID: sel.providerID,
                modelID: sel.modelID,
                macName: host.isLocal ? nil : host.name,
                worktreePath: worktreePath)
            orchestration.taskIDByChildThread[child.id] = taskID

            let summaryStep = BrowserAskStep.DelegatedSummary(
                taskID: taskID,
                childThreadID: child.id,
                providerID: sel.providerID,
                title: title,
                summary: request.role ?? String(localized: "Working…"),
                status: "running",
                macName: host.isLocal ? nil : host.name)
            applyDelegatedSummary(summaryStep, to: parentTurnID, in: parent.id)

            // Fresh context: child receives ONLY `task` plus delegation guardrail (no parent history).
            let childPrompt =
                "\(request.task)\n\n"
                + "(You are a delegated subagent at depth \(child.delegatedDepth)/\(AgentDelegationLimits.maxDepth). "
                + "Do the work yourself unless explicitly asked to delegate.)"
            send(childPrompt, in: child.id, clearsPendingAttachments: false)

            if request.mode == .wait {
                let clampedMs = min(
                    max(1_000, request.timeoutMs ?? AgentDelegationLimits.defaultWaitMilliseconds),
                    AgentDelegationLimits.maxWaitMilliseconds)
                await waitForDelegatedTask(taskID, timeoutMs: clampedMs)
                let status = try delegatedTaskStatus(taskID: taskID)
                return AgentDelegatedTaskResult(
                    taskId: status.taskId,
                    childThreadId: status.childThreadId,
                    provider: status.provider,
                    model: status.model,
                    mac: status.mac,
                    status: status.status,
                    workState: status.workState,
                    summary: status.summary,
                    worktreePath: status.worktreePath,
                    next: status.workState == "working"
                        ? "Still running. Completion wakes this thread. Do not poll."
                        : nil)
            }

            return AgentDelegatedTaskResult(
                taskId: taskID.uuidString,
                childThreadId: child.id.uuidString,
                provider: sel.providerID,
                model: sel.modelID,
                mac: host.isLocal ? nil : host.name,
                status: "running",
                workState: "working",
                worktreePath: worktreePath,
                next: "Completion wakes this thread. Do not poll.")
        }

        func delegatedTaskStatus(taskID: UUID) throws -> AgentDelegatedTaskStatus {
            guard let record = orchestration.tasks[taskID] else {
                throw AgentDelegationError.taskNotFound(taskID)
            }
            guard let child = thread(record.childThreadID) else {
                return AgentDelegatedTaskStatus(
                    taskId: taskID.uuidString,
                    childThreadId: record.childThreadID.uuidString,
                    provider: record.providerID,
                    model: record.modelID,
                    mac: record.macName,
                    workState: "result_available",
                    status: record.wasCancelled ? "cancelled" : "failed",
                    summary: "Child thread is no longer available.",
                    worktreePath: record.worktreePath)
            }
            let (workState, status, summary) = Self.delegatedProjection(for: child, wasCancelled: record.wasCancelled)
            return AgentDelegatedTaskStatus(
                taskId: taskID.uuidString,
                childThreadId: child.id.uuidString,
                provider: record.providerID,
                model: record.modelID,
                mac: record.macName,
                workState: workState,
                status: status,
                summary: summary,
                worktreePath: record.worktreePath)
        }

        func cancelDelegatedTask(taskID: UUID) throws -> AgentDelegatedTaskCancelResult {
            guard let record = orchestration.tasks[taskID] else {
                throw AgentDelegationError.taskNotFound(taskID)
            }
            var queue: [UUID] = [record.childThreadID]
            var seen: Set<UUID> = []
            var cancelledCount = 0
            while let currentID = queue.first {
                queue.removeFirst()
                guard seen.insert(currentID).inserted else { continue }
                for descendant in threads where descendant.parentThreadID == currentID {
                    queue.append(descendant.id)
                }
                if let mappedTaskID = orchestration.taskIDByChildThread[currentID] {
                    orchestration.tasks[mappedTaskID]?.wasCancelled = true
                }
                if let current = thread(currentID), current.isRunning {
                    stop(currentID)
                    cancelledCount += 1
                } else if let mappedTaskID = orchestration.taskIDByChildThread[currentID],
                    orchestration.tasks[mappedTaskID]?.didNotifyTerminal == false
                {
                    notifyParentOfDelegatedChange(childThreadID: currentID, forceTerminalStatus: "cancelled")
                }
            }
            return AgentDelegatedTaskCancelResult(
                taskId: taskID.uuidString,
                childThreadId: record.childThreadID.uuidString,
                cancelledCount: max(cancelledCount, 1),
                status: "cancelled")
        }

        // MARK: - Actions - Reactive Parent Notification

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

        private func waitForDelegatedTask(_ taskID: UUID, timeoutMs: Int) async {
            guard let initial = try? delegatedTaskStatus(taskID: taskID),
                initial.workState == "working"
            else { return }
            let timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(timeoutMs))
                guard let self, let waiters = self.orchestration.tasks[taskID]?.waiters, !waiters.isEmpty else {
                    return
                }
                self.orchestration.tasks[taskID]?.waiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
            defer { timeoutTask.cancel() }
            await withCheckedContinuation { continuation in
                guard let current = try? delegatedTaskStatus(taskID: taskID), current.workState == "working" else {
                    continuation.resume()
                    return
                }
                orchestration.tasks[taskID]?.waiters.append(continuation)
            }
        }

        private func applyDelegatedSummary(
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

        private static func delegatedProjection(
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

        // MARK: - Actions - Multi-Thread Orchestration

        func orchestratorThreadList(_ request: AgentThreadListRequest) throws -> AgentThreadListResult {
            let macFilter = request.mac?.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetHost = try (macFilter?.isEmpty == false ? resolveHost(named: macFilter) : nil)
            let needle = request.query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let hostNames = Dictionary(hosts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let formatter = ISO8601DateFormatter()

            let matched = visibleThreads.filter { thread in
                if !request.includeSubagents && thread.isDelegatedChild { return false }
                if let targetHost, thread.hostDeviceID != targetHost.id { return false }
                if !needle.isEmpty {
                    let text = "\(thread.title) \(thread.workspaceName ?? "") \(thread.providerID ?? "")"
                        .lowercased()
                    guard text.contains(needle) else { return false }
                }
                return true
            }
            .prefix(request.limit)
            .map { thread in
                AgentThreadSummaryInfo(
                    id: thread.id.uuidString,
                    title: thread.title,
                    mac: hostNames[thread.hostDeviceID],
                    folder: thread.workspacePath,
                    provider: thread.providerID,
                    model: thread.modelID,
                    status: thread.lifecycleState.id,
                    parentThreadId: thread.parentThreadID?.uuidString,
                    updatedAt: formatter.string(from: thread.updatedAt))
            }
            return AgentThreadListResult(threads: Array(matched))
        }

        func orchestratorThreadRead(threadID: UUID, maxTurns: Int?) throws -> AgentThreadReadResult {
            guard let target = visibleThread(threadID) else {
                throw AgentDelegationError.threadNotFound(threadID)
            }
            let hostName = hosts.first(where: { $0.id == target.hostDeviceID })?.name
            let cap = max(1, min(maxTurns ?? 12, 50))
            let turns = target.turns.suffix(cap).map { turn in
                AgentThreadTurnInfo(
                    id: turn.id.uuidString,
                    prompt: turn.displayPrompt,
                    reply: turn.reply,
                    status: turn.state.title,
                    provider: turn.providerID,
                    model: turn.modelID)
            }
            return AgentThreadReadResult(
                id: target.id.uuidString,
                title: target.title,
                mac: hostName,
                folder: target.workspacePath,
                provider: target.providerID,
                model: target.modelID,
                status: target.lifecycleState.id,
                parentThreadId: target.parentThreadID?.uuidString,
                turns: turns)
        }

        func orchestratorThreadLaunch(
            _ request: AgentThreadLaunchRequest,
            from parentThreadID: UUID
        ) async throws -> AgentThreadLaunchResult {
            guard let caller = thread(parentThreadID), isVisible(caller) else {
                throw AgentDelegationError.privateOrLocked
            }
            let host = try resolveHost(named: request.target?.mac)
            let sel = try resolveSelection(target: request.target, on: host, fallbackParent: nil)
            var folder = Self.nonEmpty(request.folder) ?? (host.id == caller.hostDeviceID ? caller.workspacePath : nil)
            if host.isLocal, let chosen = folder, !Self.isFolder(chosen) {
                throw AgentDelegationError.invalidTarget("Folder '\(chosen)' does not exist on this Mac.")
            }
            var worktreePath: String?
            if request.isolation == .worktree, host.isLocal, let repo = folder {
                let created = try await AgentWorktreeManager.createWorktree(
                    repoPath: repo, taskID: UUID(), title: request.title ?? request.message)
                folder = created.path
                worktreePath = created.path
            }

            let title = Self.nonEmpty(request.title) ?? ChatTitle.local(for: request.message)
            let callerDial = TrustDialMode.strictest(dial(of: parentThreadID), request.callerTrustDial)

            var created = BrowserAskThread(
                id: UUID(),
                title: title,
                hostDeviceID: host.id,
                workspacePath: folder,
                providerID: sel.providerID,
                modelID: sel.modelID,
                effortID: sel.effortID,
                spaceID: caller.spaceID,
                awaitsTitle: request.title == nil)
            created.delegatedTrustCeiling = callerDial
            created.isFolderAgents = true
            threads.insert(created, at: 0)
            send(request.message, in: created.id, clearsPendingAttachments: false)
            return AgentThreadLaunchResult(
                threadId: created.id.uuidString,
                title: title,
                mac: host.isLocal ? nil : host.name,
                provider: sel.providerID,
                model: sel.modelID,
                folder: folder,
                worktreePath: worktreePath,
                status: "running")
        }

        func orchestratorThreadSend(_ request: AgentThreadSendRequest) throws -> AgentThreadSendResult {
            guard let target = visibleThread(request.threadId) else {
                throw AgentDelegationError.threadNotFound(request.threadId)
            }
            let trimmed = request.message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw AgentDelegationError.invalidTarget("Message cannot be empty.")
            }
            let action: String
            switch request.mode {
            case .steer:
                send(trimmed, in: target.id, clearsPendingAttachments: false)
                action = "steered"
            case .queue:
                _ = enqueue(trimmed, in: target.id)
                action = target.isRunning ? "queued" : "sent"
            case .auto:
                if target.isRunning {
                    _ = enqueue(trimmed, in: target.id)
                    action = "queued"
                } else {
                    send(trimmed, in: target.id, clearsPendingAttachments: false)
                    action = "sent"
                }
            }
            return AgentThreadSendResult(
                threadId: target.id.uuidString,
                action: action,
                status: thread(target.id)?.lifecycleState.id ?? "working")
        }
    }

    /// Thin `@MainActor`-forwarding adapter implementing `AgentOrchestrationHost` for a single turn.
    private final class StoreOrchestrationHost: AgentOrchestrationHost, @unchecked Sendable {
        private weak var store: AskSessionStore?
        private let parentThreadID: UUID
        private let parentTurnID: UUID

        init(store: AskSessionStore, parentThreadID: UUID, parentTurnID: UUID) {
            self.store = store
            self.parentThreadID = parentThreadID
            self.parentTurnID = parentTurnID
        }

        func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
            try await MainActor.run {
                guard let store else { throw AgentDelegationError.unavailable }
                return store.orchestratorCapabilities(for: parentThreadID, search: search)
            }
        }

        func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskResult {
            guard let store else { throw AgentDelegationError.unavailable }
            return try await store.delegateTask(request, from: parentThreadID, turn: parentTurnID)
        }

        func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus {
            try await MainActor.run {
                guard let store else { throw AgentDelegationError.unavailable }
                return try store.delegatedTaskStatus(taskID: taskID)
            }
        }

        func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult {
            try await MainActor.run {
                guard let store else { throw AgentDelegationError.unavailable }
                return try store.cancelDelegatedTask(taskID: taskID)
            }
        }

        func threadList(_ request: AgentThreadListRequest) async throws -> AgentThreadListResult {
            try await MainActor.run {
                guard let store else { throw AgentDelegationError.unavailable }
                return try store.orchestratorThreadList(request)
            }
        }

        func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult {
            try await MainActor.run {
                guard let store else { throw AgentDelegationError.unavailable }
                return try store.orchestratorThreadRead(threadID: threadID, maxTurns: maxTurns)
            }
        }

        func threadLaunch(_ request: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult {
            guard let store else { throw AgentDelegationError.unavailable }
            return try await store.orchestratorThreadLaunch(request, from: parentThreadID)
        }

        func threadSend(_ request: AgentThreadSendRequest) async throws -> AgentThreadSendResult {
            try await MainActor.run {
                guard let store else { throw AgentDelegationError.unavailable }
                return try store.orchestratorThreadSend(request)
            }
        }
    }
#else
    extension AskSessionStore {
        struct OrchestrationState {}

        func notifyParentOfDelegatedChange(
            childThreadID _: UUID,
            pausedForApproval _: Bool = false,
            forceTerminalStatus _: String? = nil
        ) {}
    }
#endif
