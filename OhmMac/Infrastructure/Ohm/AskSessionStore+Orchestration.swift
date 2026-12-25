import Foundation
import OhmAgentRuntime
import OhmCore

/// Cross-provider, multi-Mac subagent delegation and thread orchestration backed by `AskSessionStore`.
extension AskSessionStore {
    // MARK: - Static Variables

    private nonisolated(unsafe) static let isoFormatter = ISO8601DateFormatter()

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
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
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
        var branch: String?
        if request.isolation == .worktree, host.isLocal, let repo = parent.workspacePath, !repo.isEmpty {
            guard Self.isAuthorizedWorktreeSource(repo, parentWorkspace: parent.workspacePath) else {
                throw AgentDelegationError.worktreeFailed("Source repository is not an authorized workspace.")
            }
            let parentGeneration = currentCancellationGeneration(for: parent.id)
            let created = try await AgentWorktreeManager.createWorktree(
                repoPath: repo, taskID: taskID, title: title)
            guard currentCancellationGeneration(for: parent.id) == parentGeneration else {
                await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repo, branch: created.branch)
                throw AgentDelegationError.unavailable
            }
            guard let authorizedPath = await OhmWorkspaceService().approveUserSelectedFolder(created.path) else {
                await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repo, branch: created.branch)
                throw AgentDelegationError.worktreeFailed("Created worktree path failed authorization.")
            }
            guard currentCancellationGeneration(for: parent.id) == parentGeneration else {
                await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repo, branch: created.branch)
                throw AgentDelegationError.unavailable
            }
            workspacePath = authorizedPath
            worktreePath = authorizedPath
            branch = created.branch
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
        child.delegatedBranch = branch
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
            worktreePath: worktreePath,
            parentGeneration: currentCancellationGeneration(for: parent.id))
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
            request.task + BrowserAskTurn.contextMarker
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

    private func waitForDelegatedTask(_ taskID: UUID, timeoutMs: Int) async {
        guard let initial = try? delegatedTaskStatus(taskID: taskID),
            initial.workState == "working"
        else { return }
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(timeoutMs))
            guard let self, let waiters = self.orchestration.tasks[taskID]?.waiters, !waiters.isEmpty else { return }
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

    // MARK: - Actions - Multi-Thread Orchestration

    /// Creates a git worktree for `threadID`, validates and authorizes it, runs setup, and only commits
    /// the workspace change and wake turn if setup succeeds.
    func handoffThreadToWorktree(_ threadID: UUID, branch: String) async throws -> (path: String, branch: String) {
        guard let current = thread(threadID), isVisible(current) else {
            throw AgentDelegationError.threadNotFound(threadID)
        }
        guard let repoPath = current.workspacePath, !repoPath.isEmpty else {
            throw AgentDelegationError.worktreeFailed("Thread has no workspace folder.")
        }
        let initialGeneration = currentCancellationGeneration(for: threadID)
        let created = try await AgentWorktreeManager.createWorktree(
            repoPath: repoPath,
            taskID: UUID(),
            title: branch)
        guard currentCancellationGeneration(for: threadID) == initialGeneration else {
            await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repoPath, branch: created.branch)
            throw AgentDelegationError.unavailable
        }
        guard let authorizedPath = await OhmWorkspaceService().approveUserSelectedFolder(created.path) else {
            await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repoPath, branch: created.branch)
            throw AgentDelegationError.worktreeFailed("Created worktree path failed authorization.")
        }
        guard currentCancellationGeneration(for: threadID) == initialGeneration else {
            await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repoPath, branch: created.branch)
            throw AgentDelegationError.unavailable
        }
        let setupResult = await OhmHooksEngine().runWorktreeSetupScript(in: authorizedPath, repoRoot: repoPath)
        guard currentCancellationGeneration(for: threadID) == initialGeneration else {
            await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repoPath, branch: created.branch)
            throw AgentDelegationError.unavailable
        }
        guard setupResult.succeeded else {
            await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repoPath, branch: created.branch)
            let detail = setupResult.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)
            throw AgentDelegationError.worktreeFailed(
                "Worktree setup script exited \(setupResult.exitCode)" + (detail.isEmpty ? "." : ": \(detail)"))
        }
        update(threadID, content: false) {
            $0.workspacePath = authorizedPath
            $0.delegatedWorktreePath = authorizedPath
            $0.delegatedBranch = created.branch
        }
        let notification = AskWakeNotification(
            source: .system,
            outcome: "handoff",
            summary: "Moved workspace to worktree \(created.branch).",
            taskIDs: [threadID.uuidString])
        let wakePrompt =
            "Handoff succeeded. You're in the new worktree at \(authorizedPath) on branch \(created.branch). "
            + "Continue from here."
        enqueueWake(notification, prompt: wakePrompt, in: threadID, mode: .immediate)
        return (path: authorizedPath, branch: created.branch)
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

    private static func canonicalWorkspacePath(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func isWorkspaceInside(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    private static func isAuthorizedWorktreeSource(_ repoPath: String, parentWorkspace: String?) -> Bool {
        guard !repoPath.contains("\0"), isFolder(repoPath) else { return false }
        let canonicalRepo = canonicalWorkspacePath(repoPath)
        if let parent = nonEmpty(parentWorkspace),
            isWorkspaceInside(canonicalRepo, root: canonicalWorkspacePath(parent))
        {
            return true
        }
        return UserDefaultsWorkspaceApprovalStore().approvedPaths().contains { approved in
            canonicalWorkspacePath(approved) == canonicalRepo
        }
    }

    private static func workspacesMatch(_ boundPath: String?, _ taskPath: String) -> Bool {
        guard let boundPath = nonEmpty(boundPath) else { return false }
        return isWorkspaceInside(canonicalWorkspacePath(taskPath), root: canonicalWorkspacePath(boundPath))
    }

    func deliverScheduledTask(_ task: OhmScheduledTask) async -> Bool {
        let expectedWorkspace = Self.nonEmpty(task.workspacePath)
        let bound = task.boundThreadID.flatMap { thread($0) }
        if task.boundThreadID != nil && bound == nil { return false }
        if let bound {
            guard isVisible(bound) else { return false }
            if let ownerSpaceID = task.ownerSpaceID, bound.spaceID != ownerSpaceID { return false }
            if let expectedWorkspace, !Self.workspacesMatch(bound.workspacePath, expectedWorkspace) { return false }
        }
        if task.freshSession {
            guard let spaceID = task.ownerSpaceID ?? bound?.spaceID, isSpaceLocked?(spaceID) != true else {
                return false
            }
            let workspacePath = expectedWorkspace ?? bound?.workspacePath
            if let workspacePath, !Self.isFolder(workspacePath) { return false }
            let fresh = startThread(
                in: spaceID,
                on: bound?.hostDeviceID,
                workspacePath: workspacePath,
                select: false,
                adoptsUnsavedComposer: false)
            if let bound {
                update(fresh.id, touch: false, content: false) {
                    $0.providerID = bound.providerID
                    $0.modelID = bound.modelID
                    $0.effortID = bound.effortID
                    $0.delegatedTrustCeiling = bound.delegatedTrustCeiling
                    $0.isFolderAgents = bound.isFolderAgents
                }
            }
            guard let target = thread(fresh.id), isVisible(target), sendBlocker(in: target) == nil else {
                deleteThread(fresh.id)
                return false
            }
            let notification = AskWakeNotification(
                source: .scheduledTask,
                outcome: "fired",
                summary: task.title,
                taskIDs: [task.id.uuidString])
            send(task.prompt, in: fresh.id, clearsPendingAttachments: false, wakeNotification: notification)
            return true
        }
        guard let target = bound else { return false }
        return deliverScheduledWake(
            taskID: task.id.uuidString,
            title: task.title,
            prompt: task.prompt,
            in: target.id,
            steerIfRunning: task.sendMode == .auto)
    }

    @discardableResult
    func deliverScheduledWake(
        taskID: String, title: String, prompt: String, in threadID: UUID, steerIfRunning: Bool
    ) -> Bool {
        guard let target = visibleThread(threadID), sendBlocker(in: target) == nil else { return false }
        let notification = AskWakeNotification(
            source: .scheduledTask,
            outcome: "fired",
            summary: title,
            taskIDs: [taskID])
        if steerIfRunning, target.isRunning {
            send(prompt, in: threadID, clearsPendingAttachments: false, wakeNotification: notification)
            return true
        }
        return enqueueWake(notification, prompt: prompt, in: threadID, mode: .queue) != nil
    }

    func orchestratorThreadList(_ request: AgentThreadListRequest) throws -> AgentThreadListResult {
        let macFilter = request.mac?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetHost = try (macFilter?.isEmpty == false ? resolveHost(named: macFilter) : nil)
        let needle = request.query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let hostNames = Dictionary(hosts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let formatter = Self.isoFormatter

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
            guard Self.isAuthorizedWorktreeSource(repo, parentWorkspace: caller.workspacePath) else {
                throw AgentDelegationError.worktreeFailed("Source repository is not an authorized workspace.")
            }
            let parentGeneration = currentCancellationGeneration(for: parentThreadID)
            let created = try await AgentWorktreeManager.createWorktree(
                repoPath: repo, taskID: UUID(), title: request.title ?? request.message)
            guard currentCancellationGeneration(for: parentThreadID) == parentGeneration else {
                await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repo, branch: created.branch)
                throw AgentDelegationError.unavailable
            }
            guard let authorizedPath = await OhmWorkspaceService().approveUserSelectedFolder(created.path) else {
                await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repo, branch: created.branch)
                throw AgentDelegationError.worktreeFailed("Created worktree path failed authorization.")
            }
            guard currentCancellationGeneration(for: parentThreadID) == parentGeneration else {
                await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repo, branch: created.branch)
                throw AgentDelegationError.unavailable
            }
            folder = authorizedPath
            worktreePath = authorizedPath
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

/// Thin `@MainActor`-forwarding adapter implementing `AgentOrchestrationHost` and `AgentThreadLifecycleHost`.
private final class StoreOrchestrationHost: AgentOrchestrationHost, AgentThreadLifecycleHost, @unchecked Sendable {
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

    func forkThread(sourceThreadID: UUID, title: String?) async throws -> String {
        try await MainActor.run {
            guard let store else { throw AgentDelegationError.unavailable }
            guard store.visibleThread(sourceThreadID) != nil else {
                throw AgentDelegationError.threadNotFound(sourceThreadID)
            }
            guard let forked = store.forkThread(sourceThreadID, title: title) else {
                throw AgentDelegationError.threadNotFound(sourceThreadID)
            }
            return forked.id.uuidString
        }
    }

    func mergeBackThread(sourceThreadID: UUID, targetThreadID: UUID, summary: String) async throws -> String {
        try await MainActor.run {
            guard let store else { throw AgentDelegationError.unavailable }
            guard store.visibleThread(sourceThreadID) != nil else {
                throw AgentDelegationError.threadNotFound(sourceThreadID)
            }
            guard store.visibleThread(targetThreadID) != nil else {
                throw AgentDelegationError.threadNotFound(targetThreadID)
            }
            guard store.mergeBackThread(sourceThreadID, into: targetThreadID, summary: summary) else {
                throw AgentDelegationError.invalidTarget(
                    "Could not merge threads; ensure they are distinct, share a workspace, and summary is non-empty.")
            }
            return targetThreadID.uuidString
        }
    }

    func handoffThreadToWorktree(branch: String) async throws -> (path: String, branch: String) {
        guard let store else { throw AgentDelegationError.unavailable }
        return try await store.handoffThreadToWorktree(parentThreadID, branch: branch)
    }

    func registerBackgroundTask(id: String, source: String, title: String) async {
        await MainActor.run {
            guard let store, store.visibleThread(parentThreadID) != nil else { return }
            let wakeSource = AskWakeSource(rawValue: source) ?? .backgroundTask
            store.registerBackgroundTask(
                AskPendingBackgroundTask(id: id, source: wakeSource, title: title), in: parentThreadID)
        }
    }

    func completeBackgroundTask(id: String, outcome: String, summary: String, wakePrompt: String?) async {
        await MainActor.run {
            guard let store else { return }
            store.completeBackgroundTask(
                id: id, in: parentThreadID, outcome: outcome, summary: summary, wakePrompt: wakePrompt,
                mode: .immediate)
        }
    }

    func unregisterBackgroundTask(id: String) async {
        await MainActor.run {
            store?.unregisterBackgroundTask(id: id, in: parentThreadID)
        }
    }

    func enqueueWake(
        source: String, outcome: String, summary: String, taskIDs: [String], prompt: String, mode: String
    ) async {
        await MainActor.run {
            guard let store else { return }
            let notification = AskWakeNotification(
                source: AskWakeSource(rawValue: source) ?? .system,
                outcome: outcome,
                summary: summary,
                taskIDs: taskIDs)
            let deliveryMode: AskWakeDeliveryMode =
                switch mode {
                case "coalesce": .coalesce
                case "queue": .queue
                default: .immediate
                }
            store.enqueueWake(notification, prompt: prompt, in: parentThreadID, mode: deliveryMode)
        }
    }

    func deliverScheduledWake(taskID: String, title: String, prompt: String, steerIfRunning: Bool) async {
        await MainActor.run {
            store?.deliverScheduledWake(
                taskID: taskID, title: title, prompt: prompt, in: parentThreadID, steerIfRunning: steerIfRunning)
        }
    }
}
