import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink

/// Cross-provider, multi-Mac subagent delegation and thread orchestration backed by `AskSessionStore`.
extension AskSessionStore {
    // MARK: - Static Variables

    private nonisolated(unsafe) static let isoFormatter = ISO8601DateFormatter()

    // MARK: - Actions - Host Factory

    func orchestrationHost(for threadID: UUID, turnID: UUID) -> any AgentOrchestrationHost {
        StoreOrchestrationHost(store: self, parentThreadID: threadID, parentTurnID: turnID)
    }

    // MARK: - Actions - Capabilities

    func orchestratorCapabilities(for parentThreadID: UUID, search: String?) -> AgentOrchestratorCapabilities {
        let parent = thread(parentThreadID)
        let selection = parent.map(self.selection(of:)) ?? defaultSelection(for: parent?.hostDeviceID)
        let needle = search?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        let macs = hosts.sorted { lhs, rhs in
            let lHere = lhs.id == parent?.hostDeviceID
            let rHere = rhs.id == parent?.hostDeviceID
            if lHere != rHere { return lHere }
            return lhs.isLocal && !rhs.isLocal
        }.map { host in
            let hostPrefix = needle.isEmpty ? "" : "\(host.name) ".lowercased()
            let list = providers(for: host.id).sorted { lhs, rhs in
                let lOwn = host.id == parent?.hostDeviceID && lhs.id == selection.providerID
                let rOwn = host.id == parent?.hostDeviceID && rhs.id == selection.providerID
                return lOwn && !rOwn
            }.compactMap { provider -> AgentOrchestratorProviderInfo? in
                let base = needle.isEmpty ? "" : "\(hostPrefix)\(provider.id) \(provider.title)".lowercased()
                let models = provider.models.compactMap { model -> AgentOrchestratorModelInfo? in
                    if !needle.isEmpty, !"\(base) \(model.id.lowercased()) \(model.title.lowercased())".contains(needle)
                    {
                        return nil
                    }
                    return .init(
                        id: model.id, label: model.title, isDefault: model.isDefault,
                        defaultEffort: model.defaultEffortID,
                        efforts: model.efforts.map { .init(id: $0.id, label: $0.title) })
                }
                if !needle.isEmpty, models.isEmpty, !base.contains(needle) { return nil }
                return .init(
                    id: provider.id, label: provider.title, isReady: provider.isReady, status: provider.status,
                    models: models)
            }
            return AgentOrchestratorMacInfo(
                deviceID: host.id?.uuidString, name: host.name, isLocal: host.isLocal,
                isReachable: host.isReachable, providers: list, load: host.load)
        }
        return .init(
            currentProvider: selection.providerID, currentModel: selection.modelID, currentEffort: selection.effortID,
            trustDial: dial(of: parentThreadID).rawValue, delegationDepth: parent?.delegatedDepth ?? 0,
            maxDelegationDepth: AgentDelegationLimits.maxDepth, macs: macs)
    }

    /// The models a chat can give a subagent, its own provider's first, so that it knows the names the person uses for
    /// them without an extra lookup.
    func subagentModels(for threadID: UUID) -> String? {
        guard let chat = threadMetadataSnapshot(threadID), chat.delegatedDepth == 0 else { return nil }
        let own = selection(of: chat)
        let ready = providers(for: chat.hostDeviceID).filter { $0.id == own.providerID || $0.isReady }
        let models = (ready.first { $0.id == own.providerID }?.models ?? []).prefix(12).map { model in
            let efforts = model.efforts.map(\.id).joined(separator: ", ")
            return "- \(model.title) (`\(model.id)`)\(efforts.isEmpty ? "" : ", effort \(efforts)")"
                + (model.id == own.modelID ? ", this chat's own" : "")
        }
        let others = ready.filter { $0.id != own.providerID && !$0.models.isEmpty }.map { provider in
            "- provider `\(provider.id)`: "
                + provider.models.prefix(8).map { "\($0.title) (`\($0.id)`)" }.joined(separator: ", ")
        }
        guard models.count > 1 || !others.isEmpty else { return nil }
        return
            "Models for `delegate_task` (omit `target.model` to inherit this chat's model, or pick one that fits the subtask):\n"
            + models.joined(separator: "\n")
            + (others.isEmpty
                ? "" : "\nOn other providers, with `target.provider` too:\n" + others.joined(separator: "\n"))
    }

    // MARK: - Actions - Target Resolution

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// The Mac an agent named, or the one the chat that calls runs on. None is ever picked for it.
    private func resolveHost(named rawMac: String?, for caller: BrowserAskThread? = nil) throws -> BrowserAskHost {
        let name = Self.nonEmpty(rawMac)
        let match = hosts.first { host in
            guard let name else { return host.id == caller?.hostDeviceID }
            if let id = host.id, id == UUID(uuidString: name) { return true }
            if host.isLocal, ["local", "this mac"].contains(name.lowercased()) { return true }
            return host.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
        guard let match, match.isReachable else {
            throw AgentDelegationError.macNotFoundOrUnreachable(name ?? "this Mac")
        }
        return match
    }

    /// The folder work for `caller` goes to on `mac`, another Mac: the one the agent named, or else the one there that
    /// is a checkout of the caller's own repository. Anything but exactly one is refused, and says why.
    private func workspace(on mac: BrowserAskHost, for caller: BrowserAskThread, named path: String?) async throws
        -> String?
    {
        guard let id = mac.id else { throw AgentDelegationError.invalidTarget("This chat runs on another Mac.") }
        guard !touchesPrivateSpace(caller) else { throw AgentDelegationError.privateOrLocked }
        let list: BrowserAskHostedChats
        do { list = try await remote.chats(on: id) } catch {
            throw AgentDelegationError.macNotFoundOrUnreachable(mac.name)
        }
        guard list.delegationVersion ?? 0 >= RemoteChatDelegation.version else {
            throw AgentDelegationError.invalidTarget("Update Ohm on \(mac.name) before giving it tasks.")
        }
        if let path = Self.nonEmpty(path) { return path }
        // A chat in no folder hands on work in no folder.
        guard let own = caller.workspacePath else { return nil }
        let advice =
            "Nothing was started. Leave out the Mac to work here, or call thread(action: \"launch\") with its folder there."
        guard let repository = await WorkspaceFolderFacts.facts(of: own).repository else {
            throw AgentDelegationError.invalidTarget(
                "This chat's folder has no Git origin to find it by on \(mac.name). \(advice)")
        }
        let matches = list.folders.filter {
            $0.repository == repository && $0.settings.isRemoved != true
                && !$0.path.contains("/.ohm/worktrees/")
        }
        guard DelegatedWorkspace().permits(matches: matches.count) else {
            throw AgentDelegationError.invalidTarget(
                matches.isEmpty
                    ? "No folder chats use on \(mac.name) is a checkout of this chat's repository. \(advice)"
                    : "Several folders on \(mac.name) are checkouts of this chat's repository: "
                        + "\(matches.map(\.path).joined(separator: ", ")). \(advice)")
        }
        return matches[0].path
    }

    private func resolveSelection(
        target: AgentOrchestrationTarget?, on host: BrowserAskHost, fallbackParent: BrowserAskThread?
    ) throws -> (providerID: String?, modelID: String?, effortID: String?) {
        let hostProviders = providers(for: host.id)
        let chosenProvider: BrowserAskProvider?
        if let requested = Self.nonEmpty(target?.provider) {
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
            let match = hostProviders.first(where: { $0.id == parentProvider && $0.isReady })
        {
            chosenProvider = match
        } else {
            chosenProvider = hostProviders.first(where: \.isReady) ?? hostProviders.first
        }

        let providerID = chosenProvider?.id ?? target?.provider ?? defaultSelection(for: host.id).providerID
        let requestedModel = Self.nonEmpty(target?.model)
        let matchedModel = requestedModel.flatMap { req in
            chosenProvider?.models.first {
                $0.id == req || $0.title.localizedCaseInsensitiveCompare(req) == .orderedSame
            }
        }
        // A subagent whose model nobody named works as the chat that gave it its part does.
        let own =
            fallbackParent.map(selection(of:)).flatMap {
                requestedModel == nil && $0.providerID == providerID ? $0 : nil
            }
        let modelID = matchedModel?.id ?? requestedModel ?? own?.modelID ?? chosenProvider?.defaultModel?.id
        let effortID =
            Self.nonEmpty(target?.effort) ?? matchedModel?.defaultEffortID ?? own?.effortID
            ?? chosenProvider?.defaultModel?.defaultEffortID
        return (providerID, modelID, effortID)
    }

    // MARK: - Actions - Subagent Delegation

    func delegateTask(
        _ request: AgentDelegateTaskRequest, from parentThreadID: UUID, turn parentTurnID: UUID
    ) async throws -> AgentDelegatedTaskStatus {
        guard let parent = thread(parentThreadID), isVisible(parent) else {
            throw AgentDelegationError.privateOrLocked
        }
        if parent.delegatedDepth >= AgentDelegationLimits.maxDepth {
            throw AgentDelegationError.depthExceeded(maxDepth: AgentDelegationLimits.maxDepth)
        }
        if parent.delegatedTasks.filter(\.isOpen).count >= AgentDelegationLimits.maxActiveSubagents {
            throw AgentDelegationError.tooManyActive(max: AgentDelegationLimits.maxActiveSubagents)
        }
        if request.readOnly && request.isolation == .worktree {
            throw AgentDelegationError.invalidTarget("A read-only subagent cannot use worktree isolation.")
        }
        let host = try resolveHost(named: request.target?.mac, for: parent)
        let sel = try resolveSelection(target: request.target, on: host, fallbackParent: parent)
        let isHere = host.id == parent.hostDeviceID
        let taskID = UUID()
        let title = Self.nonEmpty(request.title) ?? ChatTitle.local(for: request.task)
        if isHere, let named = Self.nonEmpty(request.target?.workspace), named != parent.workspacePath {
            throw AgentDelegationError.invalidTarget("A task on this Mac works in this chat's own folder.")
        }
        var workspacePath =
            isHere
            ? parent.workspacePath : try await workspace(on: host, for: parent, named: request.target?.workspace)
        var worktree: (path: String, branch: String)?
        if request.isolation == .worktree {
            guard let repo = workspacePath, !repo.isEmpty else {
                throw AgentDelegationError.worktreeFailed("This chat has no folder to make one of.")
            }
            if isHere {
                worktree = try await createAuthorizedWorktree(
                    repoPath: repo, taskID: taskID, title: title, for: parent.id,
                    parentWorkspace: parent.workspacePath, requireAuthorizedSource: true, runSetup: false)
                workspacePath = worktree?.path
            }
        }
        let origin =
            isHere
            ? nil
            : RemoteChatOrigin(
                deviceID: await deviceLink.bridge.identity().deviceID, threadID: parent.id, title: parent.title)
        // Those waited for another Mac, and the chat may have been stopped or deleted meanwhile.
        guard thread(parentThreadID)?.runningTurn?.id == parent.runningTurn?.id else {
            if let worktree, let repo = parent.workspacePath {
                await AgentWorktreeManager.removeWorktree(at: worktree.path, repoRoot: repo, branch: worktree.branch)
            }
            throw AgentDelegationError.unavailable
        }

        // Strict privilege bound: child never exceeds parent's trust dial, and readOnly caps it at .look.
        let parentDial = TrustDialMode.strictest(dial(of: parentThreadID), request.callerTrustDial)
        let effectiveDial = request.readOnly ? TrustDialMode.strictest(parentDial, .look) : parentDial
        let folderDial = workspacePath.flatMap { isHere ? entry(of: AskFolder(path: $0)).settings.dial : nil }
        var child = BrowserAskThread(
            id: UUID(), title: title, hostDeviceID: host.id, workspacePath: workspacePath,
            providerID: sel.providerID, modelID: sel.modelID, effortID: sel.effortID,
            spaceID: parent.spaceID, awaitsTitle: false)
        // One ID on every device.
        child.remoteSessionID = host.isLocal ? nil : child.id
        child.parentThreadID = parent.id
        child.delegatedFrom = origin
        child.delegatedTaskID = taskID
        child.delegatedRole = request.role
        child.delegatedDepth = parent.delegatedDepth + 1
        child.delegatedWorktreePath = worktree?.path
        child.delegatedBranch = worktree?.branch ?? (request.isolation == .worktree ? "origin/HEAD" : nil)
        child.delegatedTrustCeiling = folderDial.map { TrustDialMode.strictest(effectiveDial, $0) } ?? effectiveDial
        child.isFolderAgents = true

        threads.insert(child, at: 0)
        var task = DelegatedTask(
            id: taskID, childThreadID: child.id, parentTurnID: parentTurnID, title: title, providerID: sel.providerID,
            modelID: sel.modelID, hostDeviceID: host.id, macName: host.isLocal ? nil : host.name,
            worktreePath: worktree?.path)
        if request.mode == .wait { task.delivery.awaitInline() }
        update(parent.id, touch: false, content: false) { $0.delegatedTasks.append(task) }
        applyDelegatedSummary(
            task.step(status: "running", summary: request.role ?? String(localized: "Working…")),
            to: parentTurnID, in: parent.id)

        // Fresh context: child receives ONLY `task` plus delegation guardrail (no parent history).
        let childPrompt =
            request.task + BrowserAskTurn.contextMarker
            + "(You are a delegated subagent at depth \(child.delegatedDepth)/\(AgentDelegationLimits.maxDepth). "
            + "Focus strictly on this assigned objective and return compact evidence with exact URLs or file paths. "
            + "Do not ask the user questions directly, close any temporary browser tabs you open, and do the work "
            + "yourself unless explicitly asked to delegate.)"
        send(childPrompt, in: child.id, clearsPendingAttachments: false, startedBy: parent.id)

        if request.mode == .wait {
            await waitForDelegatedTask(
                taskID,
                timeoutMs: min(
                    max(1_000, request.timeoutMs ?? AgentDelegationLimits.defaultWaitMilliseconds),
                    AgentDelegationLimits.maxWaitMilliseconds))
        }
        // Only the turn that waited can read the answer. Without it, or without an answer yet, the result wakes the chat.
        let isHeard = !Task.isCancelled && thread(parentThreadID)?.runningTurn?.id == parent.runningTurn?.id
        var current = try delegatedTaskStatus(taskID: taskID, readBy: isHeard ? parent.id : nil)
        if let (_, open) = delegatedTask(taskID), open.delivery.wake == .settledOnly, open.holdsCompletion {
            changeTask(taskID, in: parent.id) { $0.delivery.wakeAlways() }
            flushPendingWakes(in: parent.id)
        }
        if current.workState != DelegatedTaskProgress.resultAvailable.rawValue {
            current.next =
                "Completion wakes this thread with the child's full final summary. If the rest depends on it, end your "
                + "turn now and never start the same work again. Do not poll task_status or call thread(action: \"read\") unless "
                + "you need earlier turns."
        }
        return current
    }

    /// How a task stands. Reading its result as the chat that gave it, `readerID`, takes the place of the wake.
    func delegatedTaskStatus(taskID: UUID, readBy readerID: UUID? = nil) throws -> AgentDelegatedTaskStatus {
        guard let (parentID, task) = delegatedTask(taskID) else { throw AgentDelegationError.taskNotFound(taskID) }
        let standing = threadMetadata(task.childThreadID).map(standing(of:))
        if !task.isOpen, readerID == parentID, task.delivery.state == .pending {
            changeTask(taskID, in: parentID) { $0.delivery.acknowledge(isFinished: true) }
        }
        let progress = task.isOpen ? delegatedTaskProgress(of: task.childThreadID) : .resultAvailable
        return .init(
            taskId: taskID.uuidString, childThreadId: task.childThreadID.uuidString,
            provider: task.providerID, model: task.modelID, mac: task.macName, workState: progress.rawValue,
            status: task.result?.status ?? standing?.state.id ?? "failed",
            summary: task.isOpen ? standing?.summary : fullSummary(of: task), worktreePath: task.worktreePath)
    }

    /// Cancels a task for the agent that gave it, unless a chat below it may by now do more than the agent's own.
    func cancelDelegatedTask(taskID: UUID) throws -> AgentDelegatedTaskCancelResult {
        guard let (parentID, task) = delegatedTask(taskID) else { throw AgentDelegationError.taskNotFound(taskID) }
        try assertStoppable(task.childThreadID, by: parentID)
        // The agent knows, so nothing wakes it for this.
        changeTask(taskID, in: parentID) { $0.delivery.dispose() }
        var seen: Set<UUID> = []
        let stopped = stopDelegatedTasks(from: task.childThreadID, seen: &seen)
        return .init(
            taskId: taskID.uuidString, childThreadId: task.childThreadID.uuidString, cancelledCount: stopped,
            status: delegatedTask(taskID)?.task.result?.status ?? "cancelled")
    }

    private func assertStoppable(_ childID: UUID, by parentID: UUID) throws {
        func reach(_ id: UUID) -> Int { TrustDialMode.allCases.firstIndex(of: dial(of: id)) ?? .max }
        let ceiling = reach(parentID)
        var (queue, seen) = ([childID], Set<UUID>())
        while let id = queue.popLast() {
            guard seen.insert(id).inserted, let chat = threadMetadata(id) else { continue }
            guard DelegatedTrust().permits(child: reach(id), parent: ceiling) else {
                throw AgentDelegationError.invalidTarget(
                    "\"\(chat.title)\" may now do more on its own than this chat, so only the person can stop it.")
            }
            queue += childThreads(of: id).map(\.id)
        }
    }

    /// Waits until a task is over or needs the person, for `timeoutMs` at most.
    private func waitForDelegatedTask(_ taskID: UUID, timeoutMs: Int) async {
        guard let (_, task) = delegatedTask(taskID), task.isOpen else { return }
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(timeoutMs))
            if !Task.isCancelled { self?.resumeWaiters(for: taskID) }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { orchestration.waiters[taskID, default: []].append($0) }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resumeWaiters(for: taskID) }
        }
        timeout.cancel()
    }

    /// Makes the worktree a task from another device works in, off what the repository's origin has.
    func createWorktree(for delegation: RemoteChatDelegation, in repoPath: String) async throws
        -> (path: String, branch: String)
    {
        try await createAuthorizedWorktree(
            repoPath: repoPath, taskID: delegation.delegatedTaskID, title: delegation.title,
            for: delegation.parentThreadID, parentWorkspace: nil, requireAuthorizedSource: true, runSetup: false,
            from: .origin)
    }

    // MARK: - Actions - Multi-Thread Orchestration

    /// Creates a git worktree, checks cancellation around every async step, authorizes the folder,
    /// optionally runs the setup script, and removes the worktree on any failure or cancellation.
    private func createAuthorizedWorktree(
        repoPath: String, taskID: UUID, title: String, for threadID: UUID,
        parentWorkspace: String?, requireAuthorizedSource: Bool, runSetup: Bool,
        from base: AgentWorktreeManager.Base = .head
    ) async throws -> (path: String, branch: String) {
        if requireAuthorizedSource, !Self.isAuthorizedWorktreeSource(repoPath, parentWorkspace: parentWorkspace) {
            throw AgentDelegationError.worktreeFailed("Source repository is not an authorized workspace.")
        }
        let initialGeneration = currentCancellationGeneration(for: threadID)
        func ensureActive() throws {
            guard currentCancellationGeneration(for: threadID) == initialGeneration else {
                throw AgentDelegationError.unavailable
            }
        }
        let created = try await AgentWorktreeManager.createWorktree(
            repoPath: repoPath, taskID: taskID, title: title, from: base)
        do {
            try ensureActive()
            guard let authorizedPath = await OhmWorkspaceService().approveUserSelectedFolder(created.path) else {
                throw AgentDelegationError.worktreeFailed("Created worktree path failed authorization.")
            }
            try ensureActive()
            if runSetup {
                let setup = await OhmHooksEngine().runWorktreeSetupScript(in: authorizedPath, repoRoot: repoPath)
                try ensureActive()
                guard setup.succeeded else {
                    let detail = setup.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)
                    throw AgentDelegationError.worktreeFailed(
                        "Worktree setup script exited \(setup.exitCode)" + (detail.isEmpty ? "." : ": \(detail)"))
                }
            }
            return (path: authorizedPath, branch: created.branch)
        } catch {
            await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repoPath, branch: created.branch)
            throw error
        }
    }

    func handoffThreadToWorktree(_ threadID: UUID, branch: String) async throws -> (path: String, branch: String) {
        guard let current = thread(threadID), isVisible(current) else {
            throw AgentDelegationError.threadNotFound(threadID)
        }
        guard let repoPath = current.workspacePath, !repoPath.isEmpty else {
            throw AgentDelegationError.worktreeFailed("Thread has no workspace folder.")
        }
        let created = try await createAuthorizedWorktree(
            repoPath: repoPath, taskID: UUID(), title: branch, for: threadID,
            parentWorkspace: nil, requireAuthorizedSource: false, runSetup: true)
        update(threadID, content: false) {
            $0.workspacePath = created.path
            $0.delegatedWorktreePath = created.path
            $0.delegatedBranch = created.branch
        }
        let wakePrompt =
            "Handoff succeeded. You're in the new worktree at \(created.path) on branch \(created.branch). "
            + "Continue from here."
        enqueueWake(
            .init(
                source: .system, outcome: "handoff",
                summary: "Moved workspace to worktree \(created.branch).", taskIDs: [threadID.uuidString]),
            prompt: wakePrompt, in: threadID, mode: .immediate)
        return created
    }

    private static func isAuthorizedWorktreeSource(_ repoPath: String, parentWorkspace: String?) -> Bool {
        guard !repoPath.contains("\0"), isFolder(repoPath) else { return false }
        let canonicalRepo = AgentWorktreeManager.canonicalPath(repoPath)
        if let parent = nonEmpty(parentWorkspace),
            AgentWorktreeManager.isInsideOrEqual(canonicalRepo, root: AgentWorktreeManager.canonicalPath(parent))
        {
            return true
        }
        return UserDefaultsWorkspaceApprovalStore().approvedPaths().contains {
            AgentWorktreeManager.canonicalPath($0) == canonicalRepo
        }
    }

    private static func workspacesMatch(_ boundPath: String?, _ taskPath: String) -> Bool {
        guard let boundPath = nonEmpty(boundPath) else { return false }
        return AgentWorktreeManager.isInsideOrEqual(
            AgentWorktreeManager.canonicalPath(taskPath), root: AgentWorktreeManager.canonicalPath(boundPath))
    }

    /// Check before starting a shell, then again before committing the wake after it returns.
    func checkScheduledWake(_ task: OhmScheduledTask, checkBusy: Bool = true) throws {
        if let space = task.ownerSpaceID, isSpaceLocked?(space) == true || isPrivateSpace?(space) == true {
            throw CocoaError(.fileReadNoPermission)
        }
        if task.gateCommand != nil, permissions.dial == .look { throw CocoaError(.fileReadNoPermission) }
        guard let id = task.boundThreadID else { return }
        guard let target = visibleThread(id) else {
            if task.freshSession, task.ownerSpaceID != nil { return }
            throw CocoaError(.fileReadNoPermission)
        }
        guard !touchesPrivateSpace(target),
            task.ownerSpaceID == nil || task.ownerSpaceID == target.spaceID,
            task.workspacePath.map({ Self.workspacesMatch(target.workspacePath, $0) }) ?? true
        else { throw CocoaError(.fileReadNoPermission) }
        if checkBusy && task.skipIfBusy && target.runningTurn != nil { throw OhmScheduledTaskGate.Skip.busy }
    }

    func deliverScheduledTask(_ task: OhmScheduledTask) async -> Bool {
        // Nobody may have opened Agents since Ohm started.
        if runsLocally, providers.isEmpty { await refreshProviders() }
        do { try checkScheduledWake(task) } catch { return false }
        let expectedWorkspace = Self.nonEmpty(task.workspacePath)
        let bound = task.boundThreadID.flatMap { thread($0) }
        let hasTaskModel = task.providerID != nil || task.modelID != nil
        guard task.freshSession else {
            guard let target = bound else { return false }
            if hasTaskModel {
                let resolvedProvider =
                    task.providerID ?? target.providerID ?? defaultSelection(for: target.hostDeviceID).providerID
                update(target.id, touch: false, content: false) {
                    $0.providerID = resolvedProvider
                    $0.modelID = task.modelID
                    $0.effortID = task.effortID
                }
            }
            let isMoving: Bool
            if let current = visibleThread(target.id), case .underway = moves[current.id] {
                isMoving = true
            } else {
                isMoving = false
            }
            if hasTaskModel, let updated = visibleThread(target.id),
                let host = host(of: updated), host.isReachable, !hasLockedAttachedPage(for: updated.id),
                !isMoving,
                blocker(in: updated) != nil
                    || updated.providerID.map({ !mayRun($0, on: updated.hostDeviceID) }) == true
            {
                // Start the turn so the chat fails visibly with the normal message instead of falling back silently.
                guard !updated.isRunning || task.sendMode == .auto else { return false }
                send(
                    task.prompt, in: updated.id, clearsPendingAttachments: false,
                    wakeNotification: .init(
                        source: .scheduledTask, outcome: "fired", summary: task.title, taskIDs: [task.id.uuidString]),
                    allowsProviderFallback: false)
                return true
            }
            return deliverScheduledWake(
                taskID: task.id.uuidString, title: task.title, prompt: task.prompt,
                in: target.id, steerIfRunning: task.sendMode == .auto, allowsProviderFallback: !hasTaskModel)
        }
        guard let spaceID = task.ownerSpaceID ?? bound?.spaceID, isSpaceLocked?(spaceID) != true else { return false }
        let workspacePath = expectedWorkspace ?? bound?.workspacePath
        if let workspacePath, !Self.isFolder(workspacePath) { return false }
        let fresh = startThread(
            in: spaceID, on: bound?.hostDeviceID, workspacePath: workspacePath,
            select: false, adoptsUnsavedComposer: false)
        if hasTaskModel {
            let resolvedProvider =
                task.providerID ?? bound?.providerID ?? defaultSelection(for: bound?.hostDeviceID).providerID
            update(fresh.id, touch: false, content: false) {
                $0.providerID = resolvedProvider
                $0.modelID = task.modelID
                $0.effortID = task.effortID
                if let bound {
                    $0.delegatedTrustCeiling = bound.delegatedTrustCeiling
                    $0.isFolderAgents = bound.isFolderAgents
                }
            }
        } else if let bound {
            update(fresh.id, touch: false, content: false) {
                $0.providerID = bound.providerID
                $0.modelID = bound.modelID
                $0.effortID = bound.effortID
                $0.delegatedTrustCeiling = bound.delegatedTrustCeiling
                $0.isFolderAgents = bound.isFolderAgents
            }
        }
        // One no agent can run fails as a chat, which says why on every device.
        guard let target = thread(fresh.id), isVisible(target) else {
            deleteThread(fresh.id)
            return false
        }
        send(
            task.prompt, in: fresh.id, clearsPendingAttachments: false,
            wakeNotification: .init(
                source: .scheduledTask, outcome: "fired", summary: task.title, taskIDs: [task.id.uuidString]),
            allowsProviderFallback: !hasTaskModel)
        return true
    }

    @discardableResult
    func deliverScheduledWake(
        taskID: String, title: String, prompt: String, in threadID: UUID, steerIfRunning: Bool,
        allowsProviderFallback: Bool = true
    ) -> Bool {
        guard let target = visibleThread(threadID), sendBlocker(in: target) == nil else { return false }
        let notification = AskWakeNotification(
            source: .scheduledTask, outcome: "fired", summary: title, taskIDs: [taskID])
        if steerIfRunning, target.isRunning {
            send(
                prompt, in: threadID, clearsPendingAttachments: false, wakeNotification: notification,
                allowsProviderFallback: allowsProviderFallback)
            return true
        }
        return enqueueWake(notification, prompt: prompt, in: threadID, mode: .queue) != nil
    }

    func orchestratorThreadList(_ request: AgentThreadListRequest) throws -> AgentThreadListResult {
        let targetHost = try Self.nonEmpty(request.mac).map { try resolveHost(named: $0) }
        let needle = request.query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let visible = visibleThreads
        guard !visible.isEmpty, request.limit > 0 else { return .init(threads: []) }
        let hostNames = Dictionary(hosts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let formatter = Self.isoFormatter

        var matched: [AgentThreadSummaryInfo] = []
        matched.reserveCapacity(min(request.limit, visible.count))
        for thread in visible {
            if !request.includeSubagents && thread.isDelegatedChild { continue }
            if let targetHost, thread.hostDeviceID != targetHost.id { continue }
            if !needle.isEmpty,
                !"\(thread.title) \(thread.workspaceName ?? "") \(thread.providerID ?? "")".lowercased()
                    .contains(needle)
            {
                continue
            }
            matched.append(
                .init(
                    id: thread.id.uuidString, title: thread.title, mac: hostNames[thread.hostDeviceID],
                    folder: thread.workspacePath, provider: thread.providerID, model: thread.modelID,
                    status: effectiveLifecycleState(of: thread).id, parentThreadId: thread.parentThreadID?.uuidString,
                    updatedAt: formatter.string(from: thread.updatedAt)))
            if matched.count == request.limit { break }
        }
        return .init(threads: matched)
    }

    func orchestratorThreadRead(threadID: UUID, maxTurns: Int?) throws -> AgentThreadReadResult {
        guard let target = visibleThread(threadID) else { throw AgentDelegationError.threadNotFound(threadID) }
        let hostName = hosts.first(where: { $0.id == target.hostDeviceID })?.name
        let turns = target.turns.suffix(max(1, min(maxTurns ?? 12, 50))).map {
            AgentThreadTurnInfo(
                id: $0.id.uuidString, prompt: $0.displayPrompt, reply: $0.reply, status: $0.state.title,
                provider: $0.providerID, model: $0.modelID)
        }
        return .init(
            id: target.id.uuidString, title: target.title, mac: hostName, folder: target.workspacePath,
            provider: target.providerID, model: target.modelID, status: effectiveLifecycleState(of: target).id,
            parentThreadId: target.parentThreadID?.uuidString, turns: turns)
    }

    func orchestratorThreadLaunch(
        _ request: AgentThreadLaunchRequest, from parentThreadID: UUID
    ) async throws -> AgentThreadLaunchResult {
        guard let caller = thread(parentThreadID), isVisible(caller) else {
            throw AgentDelegationError.privateOrLocked
        }
        let host = try resolveHost(named: request.target?.mac, for: caller)
        let sel = try resolveSelection(target: request.target, on: host, fallbackParent: nil)
        var folder = Self.nonEmpty(request.folder)
        if host.id == caller.hostDeviceID {
            folder = folder ?? caller.workspacePath
        } else if request.isolation == .worktree {
            throw AgentDelegationError.invalidTarget(
                "A chat on another Mac can't start in a new worktree. Use delegate_task, or leave out isolation.")
        } else if folder == nil {
            folder = try await workspace(on: host, for: caller, named: nil)
        }
        if host.isLocal, let chosen = folder, !Self.isFolder(chosen) {
            throw AgentDelegationError.invalidTarget("Folder '\(chosen)' does not exist on this Mac.")
        }
        var worktreePath: String?
        if request.isolation == .worktree, host.isLocal, let repo = folder {
            let created = try await createAuthorizedWorktree(
                repoPath: repo, taskID: UUID(), title: request.title ?? request.message, for: parentThreadID,
                parentWorkspace: caller.workspacePath, requireAuthorizedSource: true, runSetup: false)
            folder = created.path
            worktreePath = created.path
        }

        let title = Self.nonEmpty(request.title) ?? ChatTitle.local(for: request.message)
        var created = BrowserAskThread(
            id: UUID(), title: title, hostDeviceID: host.id, workspacePath: folder,
            providerID: sel.providerID, modelID: sel.modelID, effortID: sel.effortID,
            spaceID: caller.spaceID, awaitsTitle: request.title == nil)
        created.delegatedTrustCeiling = TrustDialMode.strictest(dial(of: parentThreadID), request.callerTrustDial)
        created.isFolderAgents = true
        threads.insert(created, at: 0)
        send(request.message, in: created.id, clearsPendingAttachments: false, startedBy: caller.id)
        return .init(
            threadId: created.id.uuidString, title: title, mac: host.isLocal ? nil : host.name,
            provider: sel.providerID, model: sel.modelID, folder: folder, worktreePath: worktreePath, status: "running")
    }

    func orchestratorThreadSend(_ request: AgentThreadSendRequest) throws -> AgentThreadSendResult {
        guard let target = visibleThread(request.threadId) else {
            throw AgentDelegationError.threadNotFound(request.threadId)
        }
        guard let trimmed = Self.nonEmpty(request.message) else {
            throw AgentDelegationError.invalidTarget("Message cannot be empty.")
        }
        let action: String
        switch request.mode {
        case .steer:
            send(trimmed, in: target.id, clearsPendingAttachments: false, startedBy: target.id)
            action = "steered"
        case .queue:
            _ = enqueue(trimmed, in: target.id)
            action = target.isRunning ? "queued" : "sent"
        case .auto:
            if target.isRunning {
                _ = enqueue(trimmed, in: target.id)
                action = "queued"
            } else {
                send(trimmed, in: target.id, clearsPendingAttachments: false, startedBy: target.id)
                action = "sent"
            }
        }
        return .init(
            threadId: target.id.uuidString, action: action,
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

    private func withStore<T: Sendable>(_ body: @MainActor @Sendable (AskSessionStore) throws -> T) async throws -> T {
        try await MainActor.run {
            guard let store else { throw AgentDelegationError.unavailable }
            return try body(store)
        }
    }

    private func notifyStore(_ body: @MainActor @Sendable (AskSessionStore) -> Void) async {
        await MainActor.run {
            guard let store else { return }
            body(store)
        }
    }

    func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
        guard let store else { throw AgentDelegationError.unavailable }
        if await store.runsLocally, await store.providers.isEmpty {
            await store.refreshProviders()
        }
        return try await withStore { [parentThreadID] in
            $0.orchestratorCapabilities(for: parentThreadID, search: search)
        }
    }

    func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskStatus {
        guard let store else { throw AgentDelegationError.unavailable }
        if await store.runsLocally, await store.providers.isEmpty {
            await store.refreshProviders()
        }
        return try await store.delegateTask(request, from: parentThreadID, turn: parentTurnID)
    }

    func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus {
        try await withStore { [parentThreadID] in try $0.delegatedTaskStatus(taskID: taskID, readBy: parentThreadID) }
    }

    func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult {
        try await withStore { try $0.cancelDelegatedTask(taskID: taskID) }
    }

    func threadList(_ request: AgentThreadListRequest) async throws -> AgentThreadListResult {
        try await withStore { try $0.orchestratorThreadList(request) }
    }

    func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult {
        try await withStore { try $0.orchestratorThreadRead(threadID: threadID, maxTurns: maxTurns) }
    }

    func threadLaunch(_ request: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult {
        guard let store else { throw AgentDelegationError.unavailable }
        return try await store.orchestratorThreadLaunch(request, from: parentThreadID)
    }

    func threadSend(_ request: AgentThreadSendRequest) async throws -> AgentThreadSendResult {
        try await withStore { try $0.orchestratorThreadSend(request) }
    }

    func forkThread(sourceThreadID: UUID, title: String?) async throws -> String {
        try await withStore { [parentThreadID] store in
            guard let source = store.visibleThread(sourceThreadID) else {
                throw AgentDelegationError.threadNotFound(sourceThreadID)
            }
            let currentDepth = max(source.delegatedDepth, store.thread(parentThreadID)?.delegatedDepth ?? 0)
            if currentDepth >= AgentDelegationLimits.maxDepth {
                throw AgentDelegationError.depthExceeded(maxDepth: AgentDelegationLimits.maxDepth)
            }
            guard let forked = store.forkThread(sourceThreadID, title: title) else {
                throw AgentDelegationError.threadNotFound(sourceThreadID)
            }
            store.update(forked.id, touch: false, content: false) {
                $0.delegatedDepth = currentDepth + 1
            }
            return forked.id.uuidString
        }
    }

    func mergeBackThread(sourceThreadID: UUID, targetThreadID: UUID, summary: String) async throws -> String {
        try await withStore { store in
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

    func enqueueWake(
        source: String, outcome: String, summary: String, taskIDs: [String], prompt: String, mode: String
    ) async {
        await notifyStore { [parentThreadID] store in
            let deliveryMode: AskWakeDeliveryMode =
                switch mode {
                case "coalesce": .coalesce
                case "queue": .queue
                default: .immediate
                }
            store.enqueueWake(
                .init(
                    source: AskWakeSource(rawValue: source) ?? .system,
                    outcome: outcome, summary: summary, taskIDs: taskIDs),
                prompt: prompt, in: parentThreadID, mode: deliveryMode)
        }
    }

    func deliverScheduledWake(taskID: String, title: String, prompt: String, steerIfRunning: Bool) async {
        await notifyStore { [parentThreadID] in
            $0.deliverScheduledWake(
                taskID: taskID, title: title, prompt: prompt, in: parentThreadID, steerIfRunning: steerIfRunning)
        }
    }
}
