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
    private static let maxTrackedFailedRuns = 32

    // MARK: - Actions - Host Factory

    func orchestrationHost(for threadID: UUID, turnID: UUID) -> any AgentOrchestrationHost {
        StoreOrchestrationHost(store: self, parentThreadID: threadID, parentTurnID: turnID)
    }

    /// The host for the agent of `run`, an `ohm exec` outside Ohm. Its tasks belong to a chat made with the first of
    /// them, once `mayStart` allows work in the run's folders.
    func orchestrationHost(
        for run: MCPAgentRun, in spaceID: UUID?, mayStart: @escaping @MainActor ([String]) async -> Bool
    ) -> any AgentOrchestrationHost {
        StoreOrchestrationHost(store: self, parentThreadID: run.id, parentTurnID: run.id, run: run) { [weak self] in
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
        // What a chat may work in goes by where the folder really is.
        let folder = run.folder.flatMap { OhmWorkspaceService.validatedWorkspaceDirectory($0) }
            .map(AgentWorktreeManager.canonicalPath)
        if let asked = run.folder {
            guard let folder else {
                throw AgentDelegationError.invalidTarget(
                    OhmWorkspaceService.workspaceIneligibilityReason(for: asked)
                        ?? "Subagents can't work in \(asked). Do the work yourself.")
            }
            guard await mayStart([folder] + grant.skillFolders) else {
                throw AgentDelegationError.invalidTarget(
                    "Nobody allowed subagents to work in \(folder). Do the work yourself.")
            }
            // The run may have ended while the person decided.
            try Task.checkCancellation()
            grant.folders = [folder]
        }
        orchestration.runs[run.id] = grant
        guard threadMetadata(run.id) == nil else { return }
        threads.insert(Self.runChat(for: run, folder: folder, in: spaceID), at: 0)
    }

    private static func runChat(for run: MCPAgentRun, folder: String?, in spaceID: UUID?) -> BrowserAskThread {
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
        return chat
    }

    /// Ends what is left of run `id`: the tasks nobody waits for any more, and all it was allowed. None of its agents
    /// runs on this Mac once the task is done, also those kept for a next message.
    @discardableResult
    func runEnded(_ id: UUID) -> Task<Void, Never> {
        orchestration.runs[id] = nil
        var seen: Set<UUID> = []
        var left = tasks(of: id) { $0 == id }
        for task in left where task.isOpen {
            stopDelegatedTasks(from: task.childThreadID, onlyOpen: true, seen: &seen)
        }
        var ends: [Task<Void, Never>] = []
        while let task = left.popLast() {
            left += tasks(givenBy: task)
            if task.hostDeviceID == nil { ends.append(Task { await local?.endIdleAgent(of: task.childThreadID) }) }
        }
        return Task { for end in ends { await end.value } }
    }

    fileprivate func recordFailedRunDispatch(for runID: UUID, request: AgentDelegateTaskRequest, error: any Error) {
        let entry = AgentDelegatedTaskStatus(
            taskId: "", childThreadId: "", title: Self.nonEmpty(request.title),
            provider: Self.nonEmpty(request.target?.provider), model: Self.nonEmpty(request.target?.model),
            effort: Self.nonEmpty(request.target?.effort),
            mac: Self.nonEmpty(request.target?.mac), workState: DelegatedTaskProgress.resultAvailable.rawValue,
            status: "failed", summary: (error as? LocalizedError)?.errorDescription ?? String(describing: error),
            usage: .zero)
        if let index = orchestration.failedRunDispatches.firstIndex(where: { $0.runID == runID }) {
            orchestration.failedRunDispatches[index].tasks.append(entry)
        } else {
            orchestration.failedRunDispatches.append((runID, [entry]))
            if orchestration.failedRunDispatches.count > Self.maxTrackedFailedRuns {
                orchestration.failedRunDispatches.removeFirst()
            }
        }
    }

    /// How run `id` stands with every task it gave, once `ohm exec` asks at its end.
    fileprivate func finishedRun(_ id: UUID) async throws -> AgentDelegatedTaskStatus {
        await runEnded(id).value
        // One that gave nothing away has no chat.
        let chat = threadMetadata(id)
        let started = try tasks(of: id) { $0 == id }.map { try delegatedTaskStatus(taskID: $0.id) }
        let failed =
            orchestration.failedRunDispatches.firstIndex(where: { $0.runID == id })
            .map { orchestration.failedRunDispatches.remove(at: $0).tasks } ?? []
        let all = started + failed
        var status = AgentDelegatedTaskStatus(
            taskId: id.uuidString, childThreadId: id.uuidString, provider: chat?.providerID, model: chat?.modelID,
            workState: DelegatedTaskProgress.resultAvailable.rawValue, status: "done")
        (status.usage, status.tasks) = (.total(all.map(\.usage)), all)
        return status
    }

    // MARK: - Actions - Capabilities

    func orchestratorCapabilities(
        for parentThreadID: UUID, search: String?, run: MCPAgentRun? = nil
    ) -> AgentOrchestratorCapabilities {
        let runFolder = run?.folder.flatMap { OhmWorkspaceService.validatedWorkspaceDirectory($0) }
            .map(AgentWorktreeManager.canonicalPath)
        let parent = thread(parentThreadID) ?? run.map { Self.runChat(for: $0, folder: runFolder, in: nil) }
        let selection =
            parent.map { resolvedSelection(of: $0, allowsProviderFallback: run == nil) }
            ?? defaultSelection(for: parent?.hostDeviceID)
        let needle = search?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let blockedReason: String? =
            run?.folder.flatMap { OhmWorkspaceService.workspaceIneligibilityReason(for: $0) }
            ?? (parent.flatMap {
                $0.delegatedDepth >= AgentDelegationLimits.maxDepth
                    ? AgentDelegationError.depthExceeded(maxDepth: AgentDelegationLimits.maxDepth).errorDescription
                    : nil
            })
            ?? parent?.workspacePath.flatMap { OhmWorkspaceService.workspaceIneligibilityReason(for: $0) }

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
            trustDial: (parent.map(dial(of:)) ?? trust.dial).rawValue, delegationDepth: parent?.delegatedDepth ?? 0,
            maxDelegationDepth: AgentDelegationLimits.maxDepth, macs: macs, delegationBlockedReason: blockedReason)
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
        return (root.id, active.count + orchestration.reservations.values.count { $0.root == root.id })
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
        let taskID = UUID()
        let mayRunLocally =
            parent.hostDeviceID == nil
            && (Self.nonEmpty(request.target?.mac) == nil || Self.isAutoMac(request.target?.mac))
        orchestration.reservations[taskID] = (rootID, mayRunLocally)
        defer { orchestration.reservations[taskID] = nil }

        let localIdentity: WorkspaceFolderFacts? =
            if let own = parent.workspacePath, parent.hostDeviceID == nil,
                request.target?.mac != nil
            {
                await WorkspaceFolderFacts.identity(of: own)
            } else { nil }
        var (workspacePath, remoteList): (String?, BrowserAskHostedChats?) = (nil, nil)
        let host: BrowserAskHost
        if Self.isAutoMac(request.target?.mac) {
            (host, workspacePath, remoteList) = try await resolveAutoHost(
                for: parent, localIdentity: localIdentity, explicitWorkspace: request.target?.workspace,
                localLoadOverride: localLoadBeforeReservation)
        } else {
            host = try resolveHost(named: request.target?.mac, for: parent)
        }
        let sel = try resolveSelection(target: request.target, on: host, fallbackParent: parent)
        let isHere = host.id == parent.hostDeviceID
        if host.isLocal {
            let load = localHostLoad()
            let otherTurns = load.activeTurns - (mayRunLocally ? 1 : 0)
            if load.memoryPressure != .normal, otherTurns >= load.maxConcurrentTurns {
                throw AgentDelegationError.invalidTarget(
                    "This Mac is low on memory. Wait for a turn to finish or use another Mac.")
            }
        }
        orchestration.reservations[taskID]?.isLocal = host.isLocal
        let title = Self.nonEmpty(request.title) ?? ChatTitle.local(for: request.task)
        if isHere, let named = Self.nonEmpty(request.target?.workspace), named != parent.workspacePath {
            throw AgentDelegationError.invalidTarget("A task on this Mac works in this chat's own folder.")
        }
        if isHere {
            workspacePath = parent.workspacePath
        } else if workspacePath == nil {
            if let id = host.id, remoteList == nil { remoteList = try? await remote.chats(on: id) }
            workspacePath = try await workspace(
                on: host, for: parent, named: request.target?.workspace,
                knownList: remoteList, localIdentity: localIdentity)
        }
        var worktree: (path: String, branch: String)?
        var gitRecord: DelegatedGitRecord?
        if request.isolation == .worktree {
            guard let repo = workspacePath, !repo.isEmpty else {
                throw AgentDelegationError.worktreeFailed("This chat has no folder to make one of.")
            }
            if isHere {
                worktree = try await createAuthorizedWorktree(
                    repoPath: repo, taskID: taskID, title: title, for: parent.id,
                    parentWorkspace: parent.workspacePath, run: run(of: parent.id))
                workspacePath = worktree?.path
            } else if let hostID = host.id,
                (remoteList?.delegatedGitVersion ?? 0) >= DelegatedGitWire.version,
                let localRepo = parent.workspacePath, parent.hostDeviceID == nil,
                let identity = localIdentity,
                identity.repositoryFingerprint != nil || identity.rootCommitSHA != nil,
                let headCommit = try? await DelegatedGitTransfer.headCommit(in: localRepo)
            {
                let explicitWorkspace = Self.nonEmpty(request.target?.workspace)
                let named = explicitWorkspace.flatMap { path in
                    remoteList?.folders.first { Self.normalizedFolderKey($0.path) == Self.normalizedFolderKey(path) }
                }
                if named.map({ Self.matchesRepository($0, identity: identity) }) ?? true {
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
                        worktree = (path: preparedPath, branch: synced.branch ?? "HEAD")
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
            if isHere, let worktree, let repo = parent.workspacePath { await Self.discard(worktree, of: repo) }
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
            modelID: sel.modelID, effortID: sel.effortID, hostDeviceID: host.id,
            macName: host.isLocal ? nil : host.name,
            worktreePath: worktree?.path)
        if let gitRecord {
            task.baseCommit = gitRecord.baseCommit
            task.localRepoPath = gitRecord.localRepoPath
            task.remoteWorktreePath = gitRecord.remoteWorktreePath
        }
        if !wakesParent { task.delivery.dispose() } else if request.mode == .wait { task.delivery.awaitInline() }
        update(parent.id, touch: false, content: false) { $0.delegatedTasks.append(task) }
        orchestration.reservations[taskID] = nil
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
        let (progress, status, summary): (DelegatedTaskProgress, String?, String?) =
            if isImporting {
                (.working, "running", String(localized: "Importing Git result…"))
            } else if task.isOpen {
                (delegatedTaskProgress(of: task.childThreadID), standing?.state.id, standing?.summary)
            } else {
                (.resultAvailable, task.result?.status, fullSummary(of: task))
            }
        var answer = AgentDelegatedTaskStatus(
            taskId: taskID.uuidString, childThreadId: task.childThreadID.uuidString, title: task.title,
            provider: task.providerID, model: task.modelID,
            effort: threadMetadata(task.childThreadID)?.effortID ?? task.effortID, mac: task.macName,
            workState: progress.rawValue, status: status ?? "failed", summary: summary,
            worktreePath: task.worktreePath)
        answer.usage = usage(of: task)
        return answer
    }

    /// Non-destructive snapshot of every delegated task already launched from `parentThreadID` (plus any failed
    /// `ohm exec` dispatch attempts when `includeFailedRunDispatches` is true), so callers can inspect live tasks
    /// before retrying without waiting or ending the run.
    func delegatedTaskStatuses(
        for parentThreadID: UUID, includeFailedRunDispatches: Bool = false
    ) throws -> [AgentDelegatedTaskStatus] {
        let started = try tasks(of: parentThreadID) { _ in true }.map {
            try delegatedTaskStatus(taskID: $0.id, readBy: nil)
        }
        guard includeFailedRunDispatches else { return started }
        return started + (orchestration.failedRunDispatches.first { $0.runID == parentThreadID }?.tasks ?? [])
    }

    /// Cancels a task for the agent that gave it, unless a chat below it may by now do more than the agent's own.
    func cancelDelegatedTask(taskID: UUID) throws -> AgentDelegatedTaskCancelResult {
        guard let (parentID, task) = delegatedTask(taskID) else { throw AgentDelegationError.taskNotFound(taskID) }
        try assertStoppable(task.childThreadID, by: parentID)
        // The agent knows, so nothing wakes it for this.
        discardDelegatedResult(taskID, in: parentID)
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
            for: delegation.parentThreadID, parentWorkspace: nil, from: .origin)
    }

    // MARK: - Actions - Multi-Thread Orchestration

    private static func normalizedFolderKey(_ path: String) -> String {
        AgentWorktreeManager.canonicalPath(path.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Makes a worktree an agent may work in, for good or only while `run` goes on. A chat stopped meanwhile, or any
    /// failure, leaves none behind.
    private func createAuthorizedWorktree(
        repoPath: String, taskID: UUID, title: String, for threadID: UUID, parentWorkspace: String?,
        from base: AgentWorktreeManager.Base = .head, run: UUID? = nil
    ) async throws -> (path: String, branch: String) {
        guard Self.isAuthorizedWorktreeSource(repoPath, parentWorkspace: parentWorkspace) else {
            throw AgentDelegationError.worktreeFailed("Source repository is not an authorized workspace.")
        }
        let generation = currentCancellationGeneration(for: threadID)
        var created = try await AgentWorktreeManager.createWorktree(
            repoPath: repoPath, taskID: taskID, title: title, from: base)
        created.path = AgentWorktreeManager.canonicalPath(created.path)
        let isAllowed =
            if let run { orchestration.runs[run]?.folders.insert(created.path) != nil } else {
                await OhmWorkspaceService().approveUserSelectedFolder(created.path) != nil
            }
        guard isAllowed, currentCancellationGeneration(for: threadID) == generation else {
            await Self.discard(created, of: repoPath)
            throw isAllowed
                ? AgentDelegationError.unavailable : .worktreeFailed("Created worktree path failed authorization.")
        }
        return created
    }

    private static func discard(_ worktree: (path: String, branch: String), of repo: String) async {
        await OhmWorkspaceService().revokeTemporaryFolder(worktree.path)
        await AgentWorktreeManager.removeWorktree(at: worktree.path, repoRoot: repo, branch: worktree.branch)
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
        let wake = AskWakeNotification(
            source: .scheduledTask, outcome: "fired", summary: task.title, taskIDs: [task.id.uuidString],
            notifyOnlyIfActionNeeded: task.notifyOnlyIfActionNeeded)
        let expectedWorkspace = Self.nonEmpty(task.workspacePath)
        let bound = task.boundThreadID.flatMap { thread($0) }
        let hasTaskModel = task.providerID != nil || task.modelID != nil
        func applySelection(to chat: inout BrowserAskThread) {
            let provider = task.providerID ?? bound?.providerID
            chat.providerID =
                hasTaskModel ? provider ?? defaultSelection(for: bound?.hostDeviceID).providerID : provider
            chat.modelID = hasTaskModel ? task.modelID : bound?.modelID
            chat.effortID = hasTaskModel ? task.effortID : bound?.effortID
        }
        guard task.freshSession else {
            guard let target = bound else { return false }
            if hasTaskModel { update(target.id, touch: false, content: false, applySelection) }
            let isMoving = if case .underway = moves[target.id] { true } else { false }
            if hasTaskModel, let updated = visibleThread(target.id),
                let host = host(of: updated), host.isReachable, !hasLockedAttachedPage(for: updated.id),
                !isMoving,
                blocker(in: updated) != nil
                    || updated.providerID.map({ !mayRun($0, on: updated.hostDeviceID) }) == true
            {
                // Start the turn so the chat fails visibly with the normal message instead of falling back silently.
                guard !updated.isRunning || task.sendMode == .auto else { return false }
                sendScheduled(task.prompt, wake, in: updated.id, allowsProviderFallback: false)
                return true
            }
            return deliverScheduledWake(
                wake, prompt: task.prompt, in: target.id, steerIfRunning: task.sendMode == .auto,
                allowsProviderFallback: !hasTaskModel)
        }
        guard let spaceID = task.ownerSpaceID ?? bound?.spaceID, isSpaceLocked?(spaceID) != true else { return false }
        let workspacePath = expectedWorkspace ?? bound?.workspacePath
        if let workspacePath, !Self.isFolder(workspacePath) { return false }
        let fresh = startThread(
            in: spaceID, on: bound?.hostDeviceID, workspacePath: workspacePath,
            select: false, adoptsUnsavedComposer: false)
        if hasTaskModel || bound != nil {
            update(fresh.id, touch: false, content: false) {
                applySelection(to: &$0)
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
        sendScheduled(task.prompt, wake, in: fresh.id, allowsProviderFallback: !hasTaskModel)
        return true
    }

    private func sendScheduled(
        _ prompt: String, _ wake: AskWakeNotification, in id: UUID, allowsProviderFallback: Bool
    ) {
        send(
            Self.scheduledPrompt(prompt, for: wake), in: id,
            clearsPendingAttachments: false, wakeNotification: wake, allowsProviderFallback: allowsProviderFallback)
    }

    @discardableResult
    func deliverScheduledWake(
        _ wake: AskWakeNotification, prompt: String, in threadID: UUID, steerIfRunning: Bool,
        allowsProviderFallback: Bool = true
    ) -> Bool {
        guard let target = visibleThread(threadID), sendBlocker(in: target) == nil else { return false }
        if steerIfRunning || !target.isRunning {
            sendScheduled(prompt, wake, in: threadID, allowsProviderFallback: allowsProviderFallback)
            return true
        }
        return enqueueWake(wake, prompt: Self.scheduledPrompt(prompt, for: wake), in: threadID, mode: .queue) != nil
    }

    private static func scheduledPrompt(_ prompt: String, for wake: AskWakeNotification) -> String {
        guard wake.notifyOnlyIfActionNeeded, !prompt.contains(OhmScheduledTask.quietCheckInstruction) else {
            return prompt
        }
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
                parentWorkspace: caller.workspacePath)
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
        let action = request.mode == .steer ? "steered" : target.isRunning ? "queued" : "sent"
        if request.mode == .steer || request.mode == .auto && !target.isRunning {
            send(trimmed, in: target.id, clearsPendingAttachments: false, startedBy: target.id)
        } else {
            _ = enqueue(trimmed, in: target.id)
        }
        return .init(
            threadId: target.id.uuidString, action: action,
            status: thread(target.id)?.lifecycleState.id ?? "working")
    }
}

@MainActor
private final class StoreOrchestrationHost: AgentOrchestrationHost {
    private weak var store: AskSessionStore?
    private let parentThreadID: UUID
    private let parentTurnID: UUID
    private let run: MCPAgentRun?
    /// Makes the chat of a run outside Ohm, which no result can wake. Nil for one of Ohm's own chats.
    private let startChat: (@MainActor () async throws -> Void)?
    /// Tasks given at once share one chat, and one question to the person.
    private var starting: Task<Void, any Error>?

    var canDelegate: Bool {
        guard let store, let parent = store.visibleThreadMetadata(parentThreadID) else { return false }
        return parent.delegatedDepth < AgentDelegationLimits.maxDepth && !store.touchesPrivateSpace(parent)
    }

    private var activeStore: AskSessionStore {
        get throws {
            guard let store else { throw AgentDelegationError.unavailable }
            return store
        }
    }

    init(
        store: AskSessionStore, parentThreadID: UUID, parentTurnID: UUID,
        run: MCPAgentRun? = nil,
        startChat: (@MainActor () async throws -> Void)? = nil
    ) {
        self.store = store
        self.parentThreadID = parentThreadID
        self.parentTurnID = parentTurnID
        self.run = run
        self.startChat = startChat
    }

    private func prepareChat() async throws {
        guard let startChat else { return }
        let start = starting ?? Task { try await startChat() }
        starting = start
        defer { if starting == start { starting = nil } }
        // A run that ends while the person decides takes its question along, and starts nothing.
        try await withTaskCancellationHandler {
            try await start.value
        } onCancel: {
            start.cancel()
        }
        try Task.checkCancellation()
    }

    func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities {
        let store = try activeStore
        await store.ensureLocalProvidersLoaded()
        return store.orchestratorCapabilities(for: parentThreadID, search: search, run: run)
    }

    func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskStatus {
        let store = try activeStore
        do {
            await store.ensureLocalProvidersLoaded()
            try await prepareChat()
            return try await store.delegateTask(
                request, from: parentThreadID, turn: parentTurnID, wakesParent: startChat == nil)
        } catch {
            if startChat != nil {
                store.recordFailedRunDispatch(for: parentThreadID, request: request, error: error)
            }
            throw error
        }
    }

    func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus {
        try await taskStatus(taskID: taskID, timeoutMs: nil)
    }

    func taskStatus(taskID: UUID, timeoutMs: Int?) async throws -> AgentDelegatedTaskStatus {
        let store = try activeStore
        if startChat != nil, taskID == parentThreadID { return try await store.finishedRun(taskID) }
        let waitMs = timeoutMs ?? (startChat != nil ? AgentDelegationLimits.defaultWaitMilliseconds : 0)
        if waitMs > 0 {
            await store.waitForDelegatedTask(taskID, timeoutMs: min(waitMs, AgentDelegationLimits.maxWaitMilliseconds))
        }
        return try store.delegatedTaskStatus(taskID: taskID, readBy: parentThreadID)
    }

    func listTasks() async throws -> [AgentDelegatedTaskStatus] {
        try activeStore.delegatedTaskStatuses(for: parentThreadID, includeFailedRunDispatches: startChat != nil)
    }

    func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult {
        try activeStore.cancelDelegatedTask(taskID: taskID)
    }

    func threadList(_ request: AgentThreadListRequest) async throws -> AgentThreadListResult {
        try activeStore.orchestratorThreadList(request)
    }

    func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult {
        try activeStore.orchestratorThreadRead(threadID: threadID, maxTurns: maxTurns)
    }

    func threadLaunch(_ request: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult {
        try await activeStore.orchestratorThreadLaunch(request, from: parentThreadID)
    }

    func threadSend(_ request: AgentThreadSendRequest) async throws -> AgentThreadSendResult {
        try activeStore.orchestratorThreadSend(request)
    }
}
