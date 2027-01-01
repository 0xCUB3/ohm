import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink

/// Exact-commit Git sync state tracked by the coordinator for a remote delegated task.
struct DelegatedGitRecord: Sendable, Equatable {
    let taskID: UUID
    let hostDeviceID: UUID
    let localRepoPath: String
    let remoteWorktreePath: String
    let baseCommit: String
}

/// Cross-provider, multi-Mac subagent delegation and thread orchestration backed by `AskSessionStore`.
extension AskSessionStore {
    // MARK: - Static Variables

    private nonisolated(unsafe) static let isoFormatter = ISO8601DateFormatter()

    // MARK: - Actions - Host Factory

    func orchestrationHost(for threadID: UUID, turnID: UUID) -> any AgentOrchestrationHost {
        StoreOrchestrationHost(store: self, parentThreadID: threadID, parentTurnID: turnID)
    }

    /// The host for the agent of `run`, an `ohm exec` outside Ohm. Its tasks belong to a chat made with the first of
    /// them, once `mayStart` allows work in the run's folders.
    func orchestrationHost(
        for run: MCPAgentRun, in spaceID: UUID?, mayStart: @escaping @MainActor ([String]) async -> Bool
    ) -> any AgentOrchestrationHost {
        StoreOrchestrationHost(store: self, parentThreadID: run.id, parentTurnID: run.id) { [weak self] in
            guard let self else { throw AgentDelegationError.unavailable }
            try await startChat(for: run, in: spaceID, mayStart: mayStart)
        }
    }

    private func startChat(
        for run: MCPAgentRun, in spaceID: UUID?, mayStart: @MainActor ([String]) async -> Bool
    ) async throws {
        guard orchestration.runs[run.id] == nil else { return }
        var grant = AskRunGrant(
            skillFolders: run.skillFolders.compactMap { OhmWorkspaceService.skillFolder(at: $0)?.path })
        // Approvals go by where the folder really is.
        let folder = run.folder.flatMap { OhmWorkspaceService.validatedWorkspaceDirectory($0) }
            .map(AgentWorktreeManager.canonicalPath)
        if let asked = run.folder {
            guard let folder else {
                throw AgentDelegationError.invalidTarget("Subagents can't work in \(asked). Do the work yourself.")
            }
            guard await mayStart([folder] + grant.skillFolders) else {
                throw AgentDelegationError.invalidTarget(
                    "Nobody allowed subagents to work in \(folder). Do the work yourself.")
            }
            // The run may have ended while the person decided.
            try Task.checkCancellation()
            let approvals = UserDefaultsWorkspaceApprovalStore()
            if !approvals.isApproved(folder) || runFolders.contains(folder) {
                approvals.approve(folder)
                grant.approvedFolders = [folder]
            }
        }
        orchestration.runs[run.id] = grant
        guard threadMetadata(run.id) == nil else { return }
        var chat = BrowserAskThread(
            id: run.id, title: run.title, workspacePath: folder, providerID: run.providerID, modelID: run.modelID,
            effortID: run.effortID,
            turns: [
                BrowserAskTurn(
                    id: run.id, prompt: run.title, state: .done, providerID: run.providerID, modelID: run.modelID,
                    finishedAt: Date(), spaceID: spaceID)
            ], spaceID: spaceID)
        chat.delegatedTrustCeiling = run.trustDialMode
        chat.isFolderAgents = true
        threads.insert(chat, at: 0)
    }

    /// The folders that are approved only while some run goes on, which says nothing for another run.
    var runFolders: Set<String> { Set(orchestration.runs.values.flatMap(\.approvedFolders)) }

    /// Ends what is left of run `id`: the tasks nobody waits for any more, and all it was allowed.
    func runEnded(_ id: UUID) {
        let grant = orchestration.runs.removeValue(forKey: id)
        for folder in grant?.approvedFolders ?? [] where !runFolders.contains(folder) {
            UserDefaultsWorkspaceApprovalStore().remove(folder)
        }
        var seen: Set<UUID> = []
        for task in threadMetadata(id)?.delegatedTasks ?? [] where task.isOpen {
            _ = stopDelegatedTasks(from: task.childThreadID, seen: &seen)
        }
    }

    /// How run `id` stands with every task it gave, once `ohm exec` asks at its end.
    fileprivate func finishedRun(_ id: UUID) throws -> AgentDelegatedTaskStatus {
        runEnded(id)
        guard let chat = threadMetadata(id) else { throw AgentDelegationError.taskNotFound(id) }
        let tasks = try chat.delegatedTasks.map { try delegatedTaskStatus(taskID: $0.id) }
        var status = AgentDelegatedTaskStatus(
            taskId: id.uuidString, childThreadId: id.uuidString, provider: chat.providerID, model: chat.modelID,
            workState: DelegatedTaskProgress.resultAvailable.rawValue, status: "done")
        (status.usage, status.tasks) = (.total(tasks.map(\.usage)), tasks)
        return status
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

    // MARK: - Actions - Target Resolution

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Returns true when `rawMac` asks the coordinator to pick the least-loaded reachable Mac holding the same repo.
    private static func isAutoMac(_ rawMac: String?) -> Bool {
        nonEmpty(rawMac)?.lowercased() == "auto"
    }

    /// Matches a remote `ChatFolder` against `identity` using normalized origin fingerprint or root commit SHA.
    static func matchesRepository(_ folder: ChatFolder, identity: WorkspaceFolderFacts) -> Bool {
        guard folder.settings.isRemoved != true, !DelegatedRepoHost.isManagedWorktreePath(folder.path) else {
            return false
        }
        return WorkspaceFolderFacts(
            repositoryFingerprint: folder.repository, rootCommitSHA: folder.rootCommitSHA
        ).matchesRepository(identity)
    }

    /// Deterministic load rank for `mac: "auto"`: avoids overloaded hosts first, then prefers lower routing score.
    static func autoRouteSortKey(
        for host: BrowserAskHost, hasDelegatedGit: Bool
    ) -> (overloadedRank: Int, routingScore: Double, remoteBonus: Int, name: String) {
        let load = host.load
        let overloadedRank = (load?.isOverloaded == true) ? 1 : 0
        let score = load?.routingScore ?? (host.isLocal ? 0.5 : 0.75)
        let remoteBonus = (!host.isLocal && hasDelegatedGit) ? 0 : 1
        return (overloadedRank, score, remoteBonus, host.name.lowercased())
    }

    /// Resolves `mac: "auto"` to the least-loaded reachable Mac with a unique matching checkout (or local fallback).
    private func resolveAutoHost(
        for caller: BrowserAskThread,
        localIdentity: WorkspaceFolderFacts?,
        explicitWorkspace: String?,
        localLoadOverride: DeviceHostLoad? = nil
    ) async throws -> (host: BrowserAskHost, workspacePath: String?, list: BrowserAskHostedChats?) {
        guard !touchesPrivateSpace(caller) else { throw AgentDelegationError.privateOrLocked }
        struct Candidate {
            let host: BrowserAskHost
            let workspacePath: String?
            let list: BrowserAskHostedChats?
            let key: (overloadedRank: Int, routingScore: Double, remoteBonus: Int, name: String)
        }
        var candidates: [Candidate] = []
        for host in hosts where host.isReachable {
            if host.id == caller.hostDeviceID {
                var enrichedLocal = host
                if host.isLocal {
                    enrichedLocal.load = localLoadOverride ?? localHostLoad()
                }
                candidates.append(
                    Candidate(
                        host: enrichedLocal, workspacePath: caller.workspacePath, list: nil,
                        key: Self.autoRouteSortKey(for: enrichedLocal, hasDelegatedGit: true)))
                continue
            }
            guard let id = host.id, host.access != .tabsOnly else { continue }
            guard let list = try? await remote.chats(on: id),
                (list.delegationVersion ?? 0) >= RemoteChatDelegation.version
            else { continue }
            var enrichedHost = host
            enrichedHost.load = list.hostLoad ?? host.load
            let matchedPath: String?
            if let explicit = Self.nonEmpty(explicitWorkspace) {
                matchedPath = explicit
            } else if caller.workspacePath == nil {
                matchedPath = nil
            } else if let localIdentity {
                let matches = list.folders.filter { Self.matchesRepository($0, identity: localIdentity) }
                guard DelegatedWorkspace().permits(matches: matches.count) else { continue }
                matchedPath = matches[0].path
            } else {
                continue
            }
            let hasGit = (list.delegatedGitVersion ?? 0) >= DelegatedGitWire.version
            candidates.append(
                Candidate(
                    host: enrichedHost, workspacePath: matchedPath, list: list,
                    key: Self.autoRouteSortKey(for: enrichedHost, hasDelegatedGit: hasGit)))
        }
        guard
            let chosen = candidates.min(by: { lhs, rhs in
                if lhs.key.overloadedRank != rhs.key.overloadedRank {
                    return lhs.key.overloadedRank < rhs.key.overloadedRank
                }
                if abs(lhs.key.routingScore - rhs.key.routingScore) > 0.001 {
                    return lhs.key.routingScore < rhs.key.routingScore
                }
                if lhs.key.remoteBonus != rhs.key.remoteBonus {
                    return lhs.key.remoteBonus < rhs.key.remoteBonus
                }
                return lhs.key.name < rhs.key.name
            })
        else {
            throw AgentDelegationError.macNotFoundOrUnreachable("auto")
        }
        return (chosen.host, chosen.workspacePath, chosen.list)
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
    private func workspace(
        on mac: BrowserAskHost, for caller: BrowserAskThread, named path: String?,
        knownList: BrowserAskHostedChats? = nil, localIdentity: WorkspaceFolderFacts? = nil
    ) async throws -> String? {
        guard let id = mac.id else { throw AgentDelegationError.invalidTarget("This chat runs on another Mac.") }
        guard !touchesPrivateSpace(caller) else { throw AgentDelegationError.privateOrLocked }
        let list: BrowserAskHostedChats
        if let knownList {
            list = knownList
        } else {
            do { list = try await remote.chats(on: id) } catch {
                throw AgentDelegationError.macNotFoundOrUnreachable(mac.name)
            }
        }
        guard list.delegationVersion ?? 0 >= RemoteChatDelegation.version else {
            throw AgentDelegationError.invalidTarget("Update Ohm on \(mac.name) before giving it tasks.")
        }
        if let path = Self.nonEmpty(path) { return path }
        // A chat in no folder hands on work in no folder.
        guard let own = caller.workspacePath else { return nil }
        let advice =
            "Nothing was started. Leave out the Mac to work here, or call thread(action: \"launch\") with its folder there."
        let identity: WorkspaceFolderFacts
        if let localIdentity {
            identity = localIdentity
        } else {
            identity = await WorkspaceFolderFacts.identity(of: own)
        }
        guard identity.repositoryFingerprint != nil || identity.rootCommitSHA != nil else {
            throw AgentDelegationError.invalidTarget(
                "This chat's folder has no Git origin or root commit to find it by on \(mac.name). \(advice)")
        }
        let matches = list.folders.filter { Self.matchesRepository($0, identity: identity) }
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

    /// A child can delegate again. Count every branch, including work still starting and descendants
    /// whose immediate parent has already finished its reply.
    private func delegationCapacity(for parent: BrowserAskThread) -> (root: UUID, active: Int) {
        var root = parent
        var seen = Set<UUID>()
        while let id = root.parentThreadID, seen.insert(id).inserted, let next = threadMetadataSnapshot(id) {
            root = next
        }
        var pending = [root]
        seen.removeAll()
        var active = Set<UUID>()
        while let chat = pending.popLast() {
            guard seen.insert(chat.id).inserted else { continue }
            for task in chat.delegatedTasks where task.isOpen { active.insert(task.childThreadID) }
            for index in childThreadIndices(of: chat.id) {
                let child = threadSnapshot(at: index)
                // A paired Mac can report a running child without its local task record.
                if child.isRunning || child.remoteIsWorking || child.needsPersonsInput { active.insert(child.id) }
                pending.append(child)
            }
        }
        return (root.id, active.count + orchestration.reservedDelegationsByRoot[root.id, default: 0])
    }

    /// Gives `request` to a chat of its own. Unless it `wakesParent`, the agent that gave it asks for the result itself.
    func delegateTask(
        _ request: AgentDelegateTaskRequest, from parentThreadID: UUID, turn parentTurnID: UUID,
        wakesParent: Bool = true
    ) async throws -> AgentDelegatedTaskStatus {
        guard let parent = thread(parentThreadID), isVisible(parent) else {
            throw AgentDelegationError.privateOrLocked
        }
        if parent.delegatedDepth >= AgentDelegationLimits.maxDepth {
            throw AgentDelegationError.depthExceeded(maxDepth: AgentDelegationLimits.maxDepth)
        }
        let (rootID, activeCount) = delegationCapacity(for: parent)
        if activeCount >= AgentDelegationLimits.maxActiveSubagents {
            throw AgentDelegationError.tooManyActive(max: AgentDelegationLimits.maxActiveSubagents)
        }
        let localLoadBeforeReservation = parent.hostDeviceID == nil ? localHostLoad() : nil
        orchestration.reservedDelegationsByRoot[rootID, default: 0] += 1
        var holdsCapacitySlot = true
        let mayRunLocally =
            parent.hostDeviceID == nil
            && (Self.nonEmpty(request.target?.mac) == nil || Self.isAutoMac(request.target?.mac))
        var holdsLocalLoadSlot = mayRunLocally
        if holdsLocalLoadSlot {
            orchestration.reservedLocalDelegations += 1
        }
        func releaseCapacitySlot() {
            guard holdsCapacitySlot else { return }
            holdsCapacitySlot = false
            let remaining = orchestration.reservedDelegationsByRoot[rootID, default: 1] - 1
            if remaining <= 0 {
                orchestration.reservedDelegationsByRoot.removeValue(forKey: rootID)
            } else {
                orchestration.reservedDelegationsByRoot[rootID] = remaining
            }
        }
        func releaseLocalLoadSlot() {
            guard holdsLocalLoadSlot else { return }
            holdsLocalLoadSlot = false
            orchestration.reservedLocalDelegations = max(0, orchestration.reservedLocalDelegations - 1)
        }
        defer {
            releaseCapacitySlot()
            releaseLocalLoadSlot()
        }

        let localIdentity: WorkspaceFolderFacts? =
            if let own = parent.workspacePath, parent.hostDeviceID == nil,
                request.target?.mac != nil
            {
                await WorkspaceFolderFacts.identity(of: own)
            } else { nil }
        let host: BrowserAskHost
        let preResolvedWorkspace: String?
        let preResolvedList: BrowserAskHostedChats?
        if Self.isAutoMac(request.target?.mac) {
            let resolved = try await resolveAutoHost(
                for: parent, localIdentity: localIdentity, explicitWorkspace: request.target?.workspace,
                localLoadOverride: localLoadBeforeReservation)
            (host, preResolvedWorkspace, preResolvedList) = resolved
        } else {
            host = try resolveHost(named: request.target?.mac, for: parent)
            preResolvedWorkspace = nil
            preResolvedList = nil
        }
        let sel = try resolveSelection(target: request.target, on: host, fallbackParent: parent)
        let isHere = host.id == parent.hostDeviceID
        if host.isLocal {
            let load = localHostLoad()
            let otherTurns = load.activeTurns - (holdsLocalLoadSlot ? 1 : 0)
            if load.memoryPressure != .normal, otherTurns >= load.maxConcurrentTurns {
                throw AgentDelegationError.invalidTarget(
                    "This Mac is low on memory. Wait for a turn to finish or use another Mac.")
            }
            if !holdsLocalLoadSlot {
                orchestration.reservedLocalDelegations += 1
                holdsLocalLoadSlot = true
            }
        } else {
            releaseLocalLoadSlot()
        }
        let taskID = UUID()
        let title = Self.nonEmpty(request.title) ?? ChatTitle.local(for: request.task)
        if isHere, let named = Self.nonEmpty(request.target?.workspace), named != parent.workspacePath {
            throw AgentDelegationError.invalidTarget("A task on this Mac works in this chat's own folder.")
        }
        var workspacePath: String?
        var remoteList = preResolvedList
        if isHere {
            workspacePath = parent.workspacePath
        } else if let preResolvedWorkspace {
            workspacePath = preResolvedWorkspace
        } else {
            if let id = host.id, remoteList == nil {
                remoteList = try? await remote.chats(on: id)
            }
            workspacePath = try await workspace(
                on: host, for: parent, named: request.target?.workspace,
                knownList: remoteList, localIdentity: localIdentity)
        }
        var worktree: (path: String, branch: String, addedApproval: Bool)?
        var gitRecord: DelegatedGitRecord?
        if request.isolation == .worktree {
            guard let repo = workspacePath, !repo.isEmpty else {
                throw AgentDelegationError.worktreeFailed("This chat has no folder to make one of.")
            }
            if isHere {
                worktree = try await createAuthorizedWorktreeWithApprovalTracking(
                    repoPath: repo, taskID: taskID, title: title, for: parent.id,
                    parentWorkspace: parent.workspacePath, requireAuthorizedSource: true, runSetup: false)
                workspacePath = worktree?.path
                if worktree?.addedApproval == true, let workspacePath {
                    orchestration.runs[rootID]?.approvedFolders.append(workspacePath)
                }
            } else if let hostID = host.id,
                (remoteList?.delegatedGitVersion ?? 0) >= DelegatedGitWire.version,
                let localRepo = parent.workspacePath, parent.hostDeviceID == nil,
                let identity = localIdentity,
                identity.repositoryFingerprint != nil || identity.rootCommitSHA != nil,
                let headCommit = try? await DelegatedGitTransfer.headCommit(in: localRepo)
            {
                let explicitWorkspace = Self.nonEmpty(request.target?.workspace)
                let shouldAttemptCrossRepoSync: Bool
                if let explicitWorkspace,
                    let matchedRemoteFolder = remoteList?.folders.first(where: {
                        Self.normalizedFolderKey($0.path) == Self.normalizedFolderKey(explicitWorkspace)
                    })
                {
                    shouldAttemptCrossRepoSync = Self.matchesRepository(matchedRemoteFolder, identity: identity)
                } else {
                    shouldAttemptCrossRepoSync = true
                }
                if shouldAttemptCrossRepoSync {
                    let wireIdentity = DelegatedRepoIdentity(
                        repositoryFingerprint: identity.repositoryFingerprint,
                        rootCommitSHA: identity.rootCommitSHA)
                    let synced = try await deviceLink.bridge.syncDelegatedBase(
                        taskID: taskID,
                        identity: wireIdentity,
                        baseCommit: headCommit,
                        workspacePath: explicitWorkspace,
                        createWorktree: true,
                        branch: nil,
                        bundleProvider: { knownCommits in
                            try await DelegatedGitTransfer.exportIncrementalBundle(
                                head: headCommit, excluding: knownCommits, in: localRepo,
                                maxBytes: DelegatedGitWire.maxBundleBytes)
                        },
                        on: hostID)
                    if synced.status == .noMatch, explicitWorkspace != nil {
                        // Explicit workspace belongs to a different repository: keep destination-only behavior.
                    } else {
                        guard synced.status == .ready, let preparedPath = synced.workspacePath else {
                            throw AgentDelegationError.worktreeFailed(
                                synced.message ?? "Could not prepare exact-commit worktree on \(host.name).")
                        }
                        worktree = (path: preparedPath, branch: synced.branch ?? "HEAD", addedApproval: false)
                        workspacePath = preparedPath
                        gitRecord = DelegatedGitRecord(
                            taskID: taskID, hostDeviceID: hostID, localRepoPath: localRepo,
                            remoteWorktreePath: preparedPath, baseCommit: headCommit)
                    }
                }
            }
        }
        let origin =
            isHere
            ? nil
            : RemoteChatOrigin(
                deviceID: await deviceLink.bridge.identity().deviceID, threadID: parent.id, title: parent.title)
        // Those waited for another Mac, and the chat may have been stopped or deleted meanwhile, or its run ended.
        guard thread(parentThreadID)?.runningTurn?.id == parent.runningTurn?.id,
            wakesParent || orchestration.runs[parentThreadID] != nil
        else {
            if isHere, let worktree, let repo = parent.workspacePath {
                if worktree.addedApproval { await OhmWorkspaceService().revokeTemporaryFolder(worktree.path) }
                await AgentWorktreeManager.removeWorktree(at: worktree.path, repoRoot: repo, branch: worktree.branch)
            }
            throw AgentDelegationError.unavailable
        }
        if let gitRecord {
            orchestration.delegatedGitRecords[taskID] = gitRecord
        }

        // It may do what this chat may, no more and no less. One that may only look fails at its first `find`.
        let effectiveDial = TrustDialMode.strictest(dial(of: parentThreadID), request.callerTrustDial)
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
        if let gitRecord {
            task.baseCommit = gitRecord.baseCommit
            task.localRepoPath = gitRecord.localRepoPath
            task.remoteWorktreePath = gitRecord.remoteWorktreePath
        }
        if !wakesParent { task.delivery.dispose() } else if request.mode == .wait { task.delivery.awaitInline() }
        update(parent.id, touch: false, content: false) { $0.delegatedTasks.append(task) }
        releaseCapacitySlot()
        releaseLocalLoadSlot()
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
                !wakesParent
                ? "Nothing wakes you for the result. Call task_status until workState is result_available; each call waits "
                    + "for it a while. Ending your turn stops the task."
                : "Completion wakes this thread with the child's full final summary. If the rest depends on it, end your "
                    + "turn now and never start the same work again. Do not poll task_status or call thread(action: \"read\") unless "
                    + "you need earlier turns."
        }
        return current
    }

    /// How a task stands. Reading its result as the chat that gave it, `readerID`, takes the place of the wake.
    func delegatedTaskStatus(taskID: UUID, readBy readerID: UUID? = nil) throws -> AgentDelegatedTaskStatus {
        guard let (parentID, task) = delegatedTask(taskID) else { throw AgentDelegationError.taskNotFound(taskID) }
        let standing = threadMetadata(task.childThreadID).map(standing(of:))
        let isImporting = task.hasPendingGitImport || orchestration.resultImportTasks[taskID] != nil
        if !task.isOpen, !isImporting, readerID == parentID, task.delivery.state == .pending {
            changeTask(taskID, in: parentID) { $0.delivery.acknowledge(isFinished: true) }
        }
        let progress: DelegatedTaskProgress =
            if isImporting {
                .working
            } else if task.isOpen {
                delegatedTaskProgress(of: task.childThreadID)
            } else {
                .resultAvailable
            }
        let status =
            if isImporting {
                "running"
            } else {
                task.result?.status ?? standing?.state.id ?? "failed"
            }
        let summary =
            if isImporting {
                String(localized: "Importing Git result…")
            } else if task.isOpen {
                standing?.summary
            } else {
                fullSummary(of: task)
            }
        var answer = AgentDelegatedTaskStatus(
            taskId: taskID.uuidString, childThreadId: task.childThreadID.uuidString,
            provider: task.providerID, model: task.modelID, mac: task.macName, workState: progress.rawValue,
            status: status, summary: summary, worktreePath: task.worktreePath)
        answer.usage = usage(of: task)
        return answer
    }

    /// Cancels a task for the agent that gave it, unless a chat below it may by now do more than the agent's own.
    func cancelDelegatedTask(taskID: UUID) throws -> AgentDelegatedTaskCancelResult {
        guard let (parentID, task) = delegatedTask(taskID) else { throw AgentDelegationError.taskNotFound(taskID) }
        try assertStoppable(task.childThreadID, by: parentID)
        orchestration.resultImportTokens.removeValue(forKey: taskID)
        orchestration.resultImportTasks.removeValue(forKey: taskID)?.cancel()
        // The agent knows, so nothing wakes it for this.
        changeTask(taskID, in: parentID) {
            $0.gitImportPending = false
            $0.delivery.dispose()
        }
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
    fileprivate func waitForDelegatedTask(
        _ taskID: UUID, timeoutMs: Int = AgentDelegationLimits.defaultWaitMilliseconds
    ) async {
        guard let (_, task) = delegatedTask(taskID), task.isOpen else { return }
        _ = await Duration.milliseconds(timeoutMs).awaitAnswer { (finish: @escaping @MainActor (Bool?) -> Void) in
            orchestration.waiters[taskID, default: []].append { finish(true) }
        }
    }

    /// Fetches and imports commits created by a completed remote delegated task into
    /// `refs/ohm/results/<taskID>` before finishing the task and waking the parent thread.
    /// Returns true when an async import has been launched and will call `finishDelegatedTask`.
    func startRemoteResultImportIfNeeded(
        task: DelegatedTask,
        in parentID: UUID,
        child: BrowserAskThread?,
        pendingResult: DelegatedTask.Result
    ) -> Bool {
        guard pendingResult.status == "done" else { return false }
        let record: DelegatedGitRecord?
        if let active = orchestration.delegatedGitRecords[task.id] {
            record = active
        } else if let hostID = task.hostDeviceID,
            let baseCommit = task.baseCommit,
            let localRepoPath = task.localRepoPath,
            let remoteWorktreePath = child?.workspacePath ?? task.remoteWorktreePath
        {
            record = DelegatedGitRecord(
                taskID: task.id, hostDeviceID: hostID, localRepoPath: localRepoPath,
                remoteWorktreePath: remoteWorktreePath, baseCommit: baseCommit)
            orchestration.delegatedGitRecords[task.id] = record
        } else {
            record = nil
        }
        guard let record else { return false }
        guard orchestration.resultImportTasks[task.id] == nil else { return true }
        let remotePath = child?.workspacePath ?? record.remoteWorktreePath
        let hostID = record.hostDeviceID
        let bridge = deviceLink.bridge
        let importToken = UUID()
        orchestration.resultImportTokens[task.id] = importToken
        changeTask(task.id, in: parentID) {
            $0.gitImportPending = true
            $0.baseCommit = record.baseCommit
            $0.localRepoPath = record.localRepoPath
            $0.remoteWorktreePath = remotePath
        }
        let importTask = Task { @MainActor [weak self] in
            var note: String?
            var importedRef: String?
            do {
                let (export, bundle) = try await bridge.fetchDelegatedResult(
                    taskID: task.id, baseCommit: record.baseCommit, workspacePath: remotePath, on: hostID)
                guard !Task.isCancelled, let self,
                    self.orchestration.resultImportTokens[task.id] == importToken,
                    let (_, openTask) = self.delegatedTask(task.id), openTask.isOpen
                else { return }
                switch export.status {
                case .exported:
                    if let bundle, !bundle.isEmpty, let headCommit = export.headCommit,
                        GitName.isCommitSHA(headCommit)
                    {
                        guard !Task.isCancelled,
                            self.orchestration.resultImportTokens[task.id] == importToken,
                            let (_, stillOpen) = self.delegatedTask(task.id), stillOpen.isOpen
                        else { return }
                        let ref = DelegatedGitWire.resultRef(for: task.id)
                        let importedSHA = try await DelegatedGitTransfer.importBundle(
                            bundle, expectedHead: headCommit, intoRef: ref, in: record.localRepoPath)
                        let stat = export.diffStat.map { " (\($0))" } ?? ""
                        importedRef = ref
                        note = "[Result Git ref: \(ref) @ \(importedSHA)\(stat)]"
                    }
                case .noChanges:
                    break
                case .refused:
                    let reason = export.message ?? "Result export refused."
                    note = "[Result Git import skipped: \(reason)]"
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                note = "[Result Git import failed: \(error.localizedDescription)]"
            }
            guard let self, !Task.isCancelled,
                self.orchestration.resultImportTokens[task.id] == importToken
            else { return }
            self.orchestration.resultImportTokens.removeValue(forKey: task.id)
            self.orchestration.resultImportTasks.removeValue(forKey: task.id)
            self.orchestration.delegatedGitRecords.removeValue(forKey: task.id)
            guard let (_, currentTask) = self.delegatedTask(task.id), currentTask.isOpen else { return }
            if let note {
                self.orchestration.delegatedResultNotes[task.id] = note
            }
            self.changeTask(task.id, in: parentID) {
                $0.gitImportPending = false
                if let importedRef { $0.resultRef = importedRef }
                if let note { $0.resultDeliveryNote = note }
            }
            guard let (_, updatedTask) = self.delegatedTask(task.id), updatedTask.isOpen else { return }
            self.finishDelegatedTask(updatedTask, in: parentID, with: pendingResult)
        }
        orchestration.resultImportTasks[task.id] = importTask
        return true
    }

    /// Makes the worktree a task from another device works in, off what the repository's origin has.
    /// Never falls back to `origin/HEAD` when `delegation.baseCommit` is present.
    func createWorktree(for delegation: RemoteChatDelegation, in repoPath: String) async throws
        -> (path: String, branch: String)
    {
        guard delegation.baseCommit == nil else {
            throw AgentDelegationError.worktreeFailed(
                "Cannot fall back to origin/HEAD for a synchronized base commit.")
        }
        return try await createAuthorizedWorktree(
            repoPath: repoPath, taskID: delegation.delegatedTaskID, title: delegation.title,
            for: delegation.parentThreadID, parentWorkspace: nil, requireAuthorizedSource: true, runSetup: false,
            from: .origin)
    }

    // MARK: - Actions - Multi-Thread Orchestration

    private static func normalizedFolderKey(_ path: String) -> String {
        AgentWorktreeManager.canonicalPath(path.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Creates a git worktree, checks cancellation around every async step, authorizes the folder,
    /// optionally runs the setup script, and removes the worktree on any failure or cancellation.
    private func createAuthorizedWorktree(
        repoPath: String, taskID: UUID, title: String, for threadID: UUID,
        parentWorkspace: String?, requireAuthorizedSource: Bool, runSetup: Bool,
        from base: AgentWorktreeManager.Base = .head
    ) async throws -> (path: String, branch: String) {
        let created = try await createAuthorizedWorktreeWithApprovalTracking(
            repoPath: repoPath, taskID: taskID, title: title, for: threadID,
            parentWorkspace: parentWorkspace, requireAuthorizedSource: requireAuthorizedSource,
            runSetup: runSetup, from: base)
        return (path: created.path, branch: created.branch)
    }

    private func createAuthorizedWorktreeWithApprovalTracking(
        repoPath: String, taskID: UUID, title: String, for threadID: UUID,
        parentWorkspace: String?, requireAuthorizedSource: Bool, runSetup: Bool,
        from base: AgentWorktreeManager.Base = .head
    ) async throws -> (path: String, branch: String, addedApproval: Bool) {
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
        var addedApproval = false
        do {
            try ensureActive()
            guard let approved = await OhmWorkspaceService().approveTemporaryFolder(created.path) else {
                throw AgentDelegationError.worktreeFailed("Created worktree path failed authorization.")
            }
            addedApproval = approved.addedApproval
            try ensureActive()
            if runSetup {
                let setup = await OhmHooksEngine().runWorktreeSetupScript(in: approved.canonical, repoRoot: repoPath)
                try ensureActive()
                guard setup.succeeded else {
                    let detail = setup.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)
                    throw AgentDelegationError.worktreeFailed(
                        "Worktree setup script exited \(setup.exitCode)" + (detail.isEmpty ? "." : ": \(detail)"))
                }
            }
            return (path: approved.canonical, branch: created.branch, addedApproval: addedApproval)
        } catch {
            if addedApproval {
                await OhmWorkspaceService().revokeTemporaryFolder(created.path)
            }
            await AgentWorktreeManager.removeWorktree(at: created.path, repoRoot: repoPath, branch: created.branch)
            throw error
        }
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
                let wakePrompt = Self.scheduledPrompt(
                    task.prompt, notifyOnlyIfActionNeeded: task.notifyOnlyIfActionNeeded)
                send(
                    wakePrompt, in: updated.id, clearsPendingAttachments: false,
                    wakeNotification: .init(
                        source: .scheduledTask, outcome: "fired", summary: task.title, taskIDs: [task.id.uuidString],
                        notifyOnlyIfActionNeeded: task.notifyOnlyIfActionNeeded),
                    allowsProviderFallback: false)
                return true
            }
            return deliverScheduledWake(
                taskID: task.id.uuidString, title: task.title, prompt: task.prompt,
                in: target.id, steerIfRunning: task.sendMode == .auto, allowsProviderFallback: !hasTaskModel,
                notifyOnlyIfActionNeeded: task.notifyOnlyIfActionNeeded)
        }
        guard let spaceID = task.ownerSpaceID ?? bound?.spaceID, isSpaceLocked?(spaceID) != true else { return false }
        let workspacePath = expectedWorkspace ?? bound?.workspacePath
        if let workspacePath, !Self.isFolder(workspacePath) { return false }
        let fresh = startThread(
            in: spaceID, on: bound?.hostDeviceID, workspacePath: workspacePath,
            select: false, adoptsUnsavedComposer: false)
        if hasTaskModel || bound != nil {
            let pid =
                hasTaskModel
                ? (task.providerID ?? bound?.providerID ?? defaultSelection(for: bound?.hostDeviceID).providerID)
                : bound?.providerID
            update(fresh.id, touch: false, content: false) {
                ($0.providerID, $0.modelID, $0.effortID) =
                    hasTaskModel ? (pid, task.modelID, task.effortID) : (pid, bound?.modelID, bound?.effortID)
                if let bound {
                    $0.delegatedTrustCeiling = bound.delegatedTrustCeiling
                    $0.isFolderAgents = bound.isFolderAgents
                }
            }
        }
        // One no agent can run fails as a chat, which says why on every device.
        guard let target = thread(fresh.id), isVisible(target) else {
            deleteThread(fresh.id)
            return false
        }
        let wakePrompt = Self.scheduledPrompt(task.prompt, notifyOnlyIfActionNeeded: task.notifyOnlyIfActionNeeded)
        send(
            wakePrompt, in: fresh.id, clearsPendingAttachments: false,
            wakeNotification: .init(
                source: .scheduledTask, outcome: "fired", summary: task.title, taskIDs: [task.id.uuidString],
                notifyOnlyIfActionNeeded: task.notifyOnlyIfActionNeeded),
            allowsProviderFallback: !hasTaskModel)
        return true
    }

    @discardableResult
    func deliverScheduledWake(
        taskID: String, title: String, prompt: String, in threadID: UUID, steerIfRunning: Bool,
        allowsProviderFallback: Bool = true, notifyOnlyIfActionNeeded: Bool = false
    ) -> Bool {
        guard let target = visibleThread(threadID), sendBlocker(in: target) == nil else { return false }
        let notification = AskWakeNotification(
            source: .scheduledTask, outcome: "fired", summary: title, taskIDs: [taskID],
            notifyOnlyIfActionNeeded: notifyOnlyIfActionNeeded)
        let wakePrompt = Self.scheduledPrompt(prompt, notifyOnlyIfActionNeeded: notifyOnlyIfActionNeeded)
        if steerIfRunning || !target.isRunning {
            send(
                wakePrompt, in: threadID, clearsPendingAttachments: false, wakeNotification: notification,
                allowsProviderFallback: allowsProviderFallback)
            return true
        }
        return enqueueWake(notification, prompt: wakePrompt, in: threadID, mode: .queue) != nil
    }

    private static func scheduledPrompt(_ prompt: String, notifyOnlyIfActionNeeded: Bool) -> String {
        guard notifyOnlyIfActionNeeded, !prompt.contains(OhmScheduledTask.quietCheckInstruction) else { return prompt }
        let separator = prompt.contains(BrowserAskTurn.contextMarker) ? "\n\n" : BrowserAskTurn.contextMarker
        return prompt + separator + OhmScheduledTask.quietCheckInstruction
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

/// Thin `@MainActor`-forwarding adapter implementing `AgentOrchestrationHost`.
private final class StoreOrchestrationHost: AgentOrchestrationHost, @unchecked Sendable {
    private weak var store: AskSessionStore?
    private let parentThreadID: UUID
    private let parentTurnID: UUID
    /// Makes the chat of a run outside Ohm, which no result can wake. Nil for one of Ohm's own chats.
    private let startChat: (@MainActor () async throws -> Void)?
    /// Tasks given at once share one chat, and one question to the person.
    @MainActor private var starting: Task<Void, any Error>?

    init(
        store: AskSessionStore, parentThreadID: UUID, parentTurnID: UUID,
        startChat: (@MainActor () async throws -> Void)? = nil
    ) {
        self.store = store
        self.parentThreadID = parentThreadID
        self.parentTurnID = parentTurnID
        self.startChat = startChat
    }

    @MainActor private func prepareChat() async throws {
        guard let startChat else { return }
        let start = starting ?? Task { try await startChat() }
        starting = start
        defer { starting = nil }
        // A run that ends while the person decides takes its question along, and starts nothing.
        try await withTaskCancellationHandler {
            try await start.value
        } onCancel: {
            start.cancel()
        }
        try Task.checkCancellation()
    }

    @MainActor var canDelegate: Bool {
        guard let store, let parent = store.visibleThreadMetadata(parentThreadID) else { return false }
        return parent.delegatedDepth < AgentDelegationLimits.maxDepth && !store.touchesPrivateSpace(parent)
    }

    private func withStore<T: Sendable>(_ body: @MainActor @Sendable (AskSessionStore) throws -> T) async throws -> T {
        try await MainActor.run {
            guard let store else { throw AgentDelegationError.unavailable }
            return try body(store)
        }
    }

    func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
        return try await withStore { [parentThreadID] in
            $0.orchestratorCapabilities(for: parentThreadID, search: search)
        }
    }

    func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskStatus {
        guard let store else { throw AgentDelegationError.unavailable }
        try await prepareChat()
        return try await store.delegateTask(
            request, from: parentThreadID, turn: parentTurnID, wakesParent: startChat == nil)
    }

    func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus {
        if startChat != nil {
            if taskID == parentThreadID { return try await withStore { try $0.finishedRun(taskID) } }
            await store?.waitForDelegatedTask(taskID)
        }
        return try await withStore { [parentThreadID] in
            try $0.delegatedTaskStatus(taskID: taskID, readBy: parentThreadID)
        }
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
}
