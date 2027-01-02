import Foundation
import OhmCore

private struct MacSyncCheck {
    // gdp: law An unpaired Mac cannot sync: !paired implies !result
    // gdp: law An earlier pairing cannot sync: generation != current implies !result
    func permits(generation: Int, current: Int, paired: Bool, canceled: Bool) -> Bool {
        return generation == current && paired && !canceled
    }
}

/// Every paired Mac's chats in one list, beside this Mac's own on a Mac. A chat belongs to the Mac that runs it:
/// this device keeps what that Mac last said, so it can be read while the Mac is offline, and passes on what the
/// person does to it.
extension AskSessionStore {
    // MARK: - Actions - Following

    func isCurrent(_ mac: UUID, _ generation: Int) -> Bool {
        MacSyncCheck().permits(
            generation: generation, current: macGenerations[mac, default: 0],
            paired: deviceLink.pairedMacs.contains { $0.id == mac }, canceled: Task.isCancelled)
    }

    /// Follows whichever Macs are linked from now on, as a Mac does while Ask is in use.
    func followLinkedMacs() {
        guard OhmAIFeatures.shared.isEnabled else {
            followed?.task.cancel()
            followed = nil
            return
        }
        let macs = withObservationTracking {
            deviceLink.pairedMacs.map(\.id)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followLinkedMacs() }
        }
        guard macs != followed?.macs else { return }
        followed?.task.cancel()
        followed = (macs, Task { [weak self] in await self?.followMacs(macs) })
    }

    /// Keeps the chats of `macs` up to date until the caller is cancelled. No Mac waits for another.
    func followMacs(_ macs: [UUID]) async {
        await withDiscardingTaskGroup { group in
            for mac in macs { group.addTask { await self.follow(mac) } }
        }
    }

    private func follow(_ mac: UUID) async {
        let generation = macGenerations[mac, default: 0]
        var tries = 0
        while isCurrent(mac, generation), OhmAIFeatures.shared.isEnabled {
            if let changes = await remote.chatChanges(on: mac) {
                tries = 0
                guard isCurrent(mac, generation), OhmAIFeatures.shared.isEnabled else { break }
                if await syncChats(with: mac) {
                    for await _ in changes {
                        guard isCurrent(mac, generation), OhmAIFeatures.shared.isEnabled else { break }
                        // The Mac won't say again what it didn't get to answer.
                        guard await syncChats(with: mac) else { break }
                    }
                }
            }
            try? await Task.sleep(for: Self.remoteRetryDelays[min(tries, Self.remoteRetryDelays.count - 1)])
            tries += 1
        }
    }

    /// Tells `mac` what the person did to its chats here, then takes the ones it has, newest first. One sync with a
    /// Mac waits for the one before it, so a list read before a change was told never undoes it. False when the Mac
    /// left something unanswered.
    @discardableResult
    func syncChats(with mac: UUID) async -> Bool {
        let generation = macGenerations[mac, default: 0]
        guard isCurrent(mac, generation) else { return true }
        let earlier = macSyncs[mac]
        let sync = Task {
            _ = await earlier?.value
            guard isCurrent(mac, generation) else { return true }
            await tellChanges(to: mac, generation: generation)
            guard isCurrent(mac, generation) else { return true }
            let list: BrowserAskHostedChats
            do { list = try await remote.chats(on: mac) } catch { return !OhmRemoteAskBackend.isUnanswered(error) }
            guard isCurrent(mac, generation) else { return true }
            let chats = list.chats
            var isAnswered = true
            if let allowsRemoteTakeover = list.allowsRemoteTakeover {
                takeover.setHostAllowsRemoteTakeover(allowsRemoteTakeover, for: mac)
            }
            if let hostLoad = list.hostLoad, macModels[mac]?.hostLoad != hostLoad {
                macModels[mac, default: .init()].hostLoad = hostLoad
            }
            if macModels[mac]?.spaceIDs != list.spaceIDs || macModels[mac]?.entries != list.folders {
                macModels[mac, default: .init()].spaceIDs = list.spaceIDs
                macModels[mac]?.entries = list.folders
                saveMacModelsSoon()
            }
            take(chats, from: mac)
            let shownChatIDs = Set(
                shown.values.compactMap { entry -> UUID? in
                    guard case .chat(let id) = entry else { return nil }
                    return id
                })
            let ordered = chats.sorted(by: { $0.thread.updatedAt > $1.thread.updatedAt })
            for chat in ordered where !chat.isWithheld {
                guard let own = threadsSnapshot.first(where: { $0.isChat(chat.thread.id, on: mac) }),
                    !isFollowing(own)
                else { continue }
                let advertised = chat.thread.remoteVersion
                if own.remoteVersion == advertised {
                    staleRemoteVersions.removeValue(forKey: own.id)
                    continue
                }
                let isPriority =
                    !own.hasTurns
                    || own.remoteVersion == nil
                    || isViewedOnScreen(own.id)
                    || shownChatIDs.contains(own.id)
                    || chat.thread.remoteIsWorking
                    || own.isRunning
                    || chat.thread.hasPendingSecretPrompt
                    || chat.thread.pendingQuestion != nil
                    || chat.thread.remoteHasChildPendingApproval
                guard isPriority else {
                    if let advertised, staleRemoteVersions[own.id] != advertised {
                        staleRemoteVersions[own.id] = advertised
                        remoteTurnFetchGenerations[own.id, default: 0] &+= 1
                    }
                    continue
                }
                do {
                    guard
                        let turns = try await fetchRemoteTurns(
                            threadID: own.id, sessionID: chat.thread.id, on: mac,
                            targetVersion: advertised, generation: generation)
                    else { continue }
                    take(turns, version: advertised, in: own.id)
                } catch {
                    guard OhmRemoteAskBackend.isUnanswered(error) else { continue }
                    isAnswered = false
                    break
                }
            }
            guard isCurrent(mac, generation) else { return true }
            save()
            heardMacs.insert(mac)
            syncDelegatedTasks(on: mac)
            await confirmStops(on: mac)
            return isAnswered
        }
        macSyncs[mac] = sync
        let isAnswered = await sync.value
        if macSyncs[mac] == sync { macSyncs[mac] = nil }
        return isAnswered
    }

    /// Reads chat `id` from its Mac now, for a person who opened one whose turns haven't come yet, are stale, or
    /// whose file here can't be read.
    @discardableResult
    func loadTurns(of id: UUID) async -> AskTurnsLoad {
        guard let initial = threadMetadataSnapshot(id),
            let mac = initial.hostDeviceID,
            let session = initial.remoteSessionID
        else { return .loaded }
        let targetVersion = staleRemoteVersions[id]
        if initial.isCold {
            await ensureHydratedAsync(id)
        }
        guard let thread = threadMetadataSnapshot(id),
            targetVersion != nil || thread.isCold || !thread.hasTurns
        else { return .loaded }
        let generation = macGenerations[mac, default: 0]
        guard isCurrent(mac, generation) else { return .unavailable }
        do {
            guard
                let turns = try await fetchRemoteTurns(
                    threadID: id, sessionID: session, on: mac,
                    targetVersion: targetVersion, generation: generation)
            else { return .loaded }
            take(turns, version: targetVersion, in: id)
            save()
            return .loaded
        } catch {
            return canReach(mac) ? .failed : .unavailable
        }
    }

    /// Coalesces concurrent remote turn fetches for the same `(hostDeviceID, sessionID, targetVersion)`.
    /// Returns `nil` when another caller already applied the fetched result or a newer version superseded it.
    private func fetchRemoteTurns(
        threadID id: UUID, sessionID session: UUID, on mac: UUID, targetVersion: String?, generation: Int
    ) async throws -> [BrowserAskTurn]? {
        let key = RemoteTurnFetchKey(hostDeviceID: mac, sessionID: session, targetVersion: targetVersion)
        let entry: InFlightRemoteTurnFetch
        if let existing = inFlightRemoteTurnFetches[key] {
            entry = existing
        } else {
            let token = UUID()
            let fetchGen = remoteTurnFetchGenerations[id, default: 0] &+ 1
            remoteTurnFetchGenerations[id] = fetchGen
            let remote = self.remote
            let task = Task { @MainActor in
                try await remote.turns(of: session, on: mac)
            }
            entry = InFlightRemoteTurnFetch(token: token, fetchGen: fetchGen, task: task)
            inFlightRemoteTurnFetches[key] = entry
        }
        let turns: [BrowserAskTurn]
        do {
            turns = try await entry.task.value
        } catch {
            if inFlightRemoteTurnFetches[key]?.token == entry.token {
                inFlightRemoteTurnFetches.removeValue(forKey: key)
            }
            throw error
        }
        if inFlightRemoteTurnFetches[key]?.token == entry.token {
            inFlightRemoteTurnFetches.removeValue(forKey: key)
        }
        guard isCurrent(mac, generation) else { throw CancellationError() }
        guard remoteTurnFetchGenerations[id] == entry.fetchGen, !entry.didApply else { return nil }
        entry.didApply = true
        return turns
    }

    /// Looks for chat `id`'s Mac, which had it at work, until it says how that went. A chat that waits for the result
    /// hears after a few tries that nobody can say, and the chat itself goes on being looked for.
    func rejoin(_ id: UUID) {
        guard let mac = threadMetadata(id)?.hostDeviceID else { return }
        let generation = macGenerations[mac, default: 0]
        let delays = delegatedRetryDelays + Self.remoteRetryDelays
        let first = delegatedTask(of: id) == nil ? delegatedRetryDelays.count : 0
        Task { [weak self] in
            for attempt in first... {
                if attempt > first { try? await Task.sleep(for: delays[min(attempt, delays.count) - 1]) }
                guard let self, let thread = thread(id), thread.lifecycleState == .unreachable,
                    thread.hostDeviceID == mac, isCurrent(mac, generation), let session = thread.remoteSessionID
                else { return }
                guard let turns = try? await remote.turns(of: session, on: mac) else {
                    guard attempt == delegatedRetryDelays.count, first == 0 else { continue }
                    let name = hosts.first { $0.id == mac }?.name ?? "its Mac"
                    syncDelegatedTask(
                        of: id,
                        as: .failed(
                            "Following this task on \(name) failed repeatedly, so it may still run there "
                                + "(task_cancel stops it)."))
                    continue
                }
                guard isCurrent(mac, generation) else { return }
                take(turns, version: nil, in: id)
                await syncChats(with: mac)
                return
            }
        }
    }

    // MARK: - Actions - Waiting

    func canReach(_ mac: UUID) -> Bool {
        deviceLink.pairedMacs.contains { $0.id == mac && $0.isReachable }
    }

    /// Has the Mac of chat `id` stop everything the chat waits for there, and takes how the chat stands then. The bar
    /// stays until the Mac says so, since a Mac out of reach goes on waiting.
    func stopPendingWorkOnMac(of id: UUID) {
        guard let thread = threadMetadata(id), !thread.isRunning, let mac = thread.hostDeviceID,
            let session = thread.remoteSessionID, isWaitingForBackgroundWork(for: id)
        else { return }
        let bridge = deviceLink.bridge
        Task { [weak self] in
            // Naming no turn, it stops what the idle chat waits for.
            guard (try? await bridge.call(mac) { try await $0.stopChatSession(session) }) == true else { return }
            await self?.syncChats(with: mac)
        }
    }

    // MARK: - Actions - Changes

    /// Notes what the person did to chat `id` for its Mac, and tells it now or once it is reached.
    func tellMac(of id: UUID, _ change: (inout ChatChange) -> Void) {
        guard let thread = threadMetadata(id), let mac = thread.hostDeviceID, let session = thread.remoteSessionID
        else { return }
        let generation = macGenerations[mac, default: 0]
        guard isCurrent(mac, generation) else { return }
        var changes = macModels[mac]?.changes ?? [:]
        change(&changes[session, default: ChatChange()])
        macModels[mac, default: .init()].changes = changes
        saveMacModelsSoon()
        Task {
            if isCurrent(mac, generation) { await syncChats(with: mac) }
        }
    }

    private func tellChanges(to mac: UUID, generation: Int) async {
        guard let pending = macModels[mac]?.changes, !pending.isEmpty else { return }
        var didChange = false
        for (session, change) in pending {
            guard await remote.change(session, change, on: mac), isCurrent(mac, generation) else { break }
            let left = macModels[mac]?.changes?[session]?.left(after: change)
            macModels[mac]?.changes?[session] = left
            didChange = true
        }
        guard didChange else { return }
        if macModels[mac]?.changes?.isEmpty == true { macModels[mac]?.changes = nil }
        saveMacModelsSoon()
    }

    /// Does to this Mac's chat `id` what the person did to it on another device.
    func apply(_ change: ChatChange, to id: UUID) {
        guard let thread = thread(id) else { return }
        guard change.isDeleted != true else { return deleteThread(id) }
        if let title = change.title { renameThread(id, to: title) }
        if let spaceID = change.spaceID { move(id, to: spaceID) }
        if let isPinned = change.isPinned, isPinned != thread.isPinned { togglePin(id) }
        if let isSettled = change.isSettled {
            if isSettled { settleThread(id) } else { unsettleThread(id) }
        }
        if let isUnread = change.isUnread {
            if isUnread { markUnread(id) } else { markRead(id) }
        }
    }

    // MARK: - Actions - Chats

    /// The chat a Mac knows as `session`, or the one of this device's own with that ID.
    func chat(of session: UUID) -> BrowserAskThread? {
        threads.first { $0.remoteSessionID == session } ?? thread(session)
    }

    /// A remote ID only identifies a conversation together with the Mac that assigned it.
    func chat(for target: AgentNotificationDestination, allowingParent: Bool = true) -> BrowserAskThread? {
        func match(_ session: UUID) -> BrowserAskThread? {
            if let host = target.hostDeviceID {
                return threads.first { $0.isChat(session, on: host) && !$0.isArchived }
            }
            return threads.first { $0.hostDeviceID == nil && $0.id == session && !$0.isArchived }
        }
        if let exact = match(target.sessionID) { return exact }
        return allowingParent ? target.parentSessionID.flatMap(match) : nil
    }

    func touchesPrivateSpace(_ chat: BrowserAskThread) -> Bool {
        let spaces = chat.touchedSpaceIDs(spaceIDForTab: spaceIDForTab ?? { _ in nil })
        return spaces.compactMap(\.self).contains { isPrivateSpace?($0) == true }
    }

    func lockedSpaces(of chat: BrowserAskThread) -> [UUID] {
        let spaces = chat.touchedSpaceIDs(spaceIDForTab: spaceIDForTab ?? { _ in nil }).union([spaceID(of: chat)])
        return spaces.compactMap(\.self).filter { isSpaceLocked?($0) == true }.sorted { $0.uuidString < $1.uuidString }
    }

    /// Answers question `id` of Mac `mac` from outside the chat, which may not be here yet. False when the Mac
    /// couldn't be reached.
    func answer(_ id: UUID, isAllowed: Bool, on mac: UUID) async -> Bool {
        let generation = macGenerations[mac, default: 0]
        guard isCurrent(mac, generation),
            await remote.answer(approvalID: id, allowed: isAllowed, always: false, hostDeviceID: mac)
        else {
            return false
        }
        guard isCurrent(mac, generation) else { return false }
        await syncChats(with: mac)
        return isCurrent(mac, generation)
    }

    /// Lets go of Mac `mac`'s chats, once it is no longer linked. The Mac keeps them.
    func forgetChats(of mac: UUID) {
        macGenerations[mac, default: 0] += 1
        macSyncs.removeValue(forKey: mac)?.cancel()
        let canceledFetches = inFlightRemoteTurnFetches.filter { $0.key.hostDeviceID == mac }
        for (key, entry) in canceledFetches {
            entry.task.cancel()
            inFlightRemoteTurnFetches.removeValue(forKey: key)
        }
        forgetRemoteProviders(for: mac)
        heardMacs.remove(mac)
        if shownMacID == mac { shownMacID = nil }
        if activeTakeover?.hostDeviceID == mac { dismissRemoteTakeover() }
        takeover.setHostAllowsRemoteTakeover(nil, for: mac)
        routingHosts.remove(mac)
        if notificationDestination?.hostDeviceID == mac { notificationDestination = nil }
        let goneThreads = threads.filter { $0.hostDeviceID == mac }
        guard !goneThreads.isEmpty else { return }
        for thread in goneThreads { forgetRemoteThread(thread) }
        let gone = goneThreads.flatMap(\.turns)
        mutateThreads { threads in
            threads.removeAll { $0.hostDeviceID == mac }
        }
        syncDelegatedTasks(on: mac)
        forgetWorks(of: gone)
        save()
    }

    /// Lets go of the copy of chat `id`, which its Mac no longer has.
    func forgetCopy(of id: UUID) {
        guard let thread = thread(id), thread.hostDeviceID != nil else { return }
        forgetRemoteThread(thread)
        mutateThreads { $0.removeAll { $0.id == id } }
        forgetWorks(of: thread.turns)
        forgetForkTitles(of: [id])
        save()
    }

    /// The Mac the person narrowed the list to, while there is more than one to choose from.
    var shownMac: BrowserLinkedDevice? {
        let macs = deviceLink.pairedMacs
        return macs.count > 1 ? macs.first { $0.id == shownMacID } : nil
    }

    /// Latest sampled host load reported by paired Mac `hostID`, if available.
    func hostLoad(for hostID: UUID?) -> DeviceHostLoad? {
        hostID.flatMap { macModels[$0]?.snapshot?.hostLoad }
    }

    /// Selects the least-loaded eligible paired Mac for automatic offload.
    /// Never offloads Private Spaces, Locked Spaces, or turns bound to an unshared local folder.
    func offloadTarget(
        forSpaceID spaceID: UUID?,
        isPrivateSpace: Bool,
        isLockedSpace: Bool,
        hasLocalFolder: Bool,
        providerID: String?
    ) -> BrowserAskHost? {
        let pairedByID = Dictionary(uniqueKeysWithValues: deviceLink.pairedMacs.map { ($0.id, $0) })
        let candidates = hosts.compactMap { host -> DeviceHostLoad.OffloadCandidate? in
            guard let id = host.id else { return nil }
            let access = host.access ?? pairedByID[id]?.access
            let hostProviders = providers(for: id)
            let hasReadyProvider: Bool
            if let providerID {
                hasReadyProvider = hostProviders.contains { $0.id == providerID && $0.isReady }
            } else {
                hasReadyProvider = hostProviders.contains(where: \.isReady)
            }
            let supportsSpace =
                spaceID.flatMap { targetSpace in
                    macModels[id]?.spaceIDs.map { $0.isEmpty || $0.contains(targetSpace) }
                } ?? true
            return DeviceHostLoad.OffloadCandidate(
                id: id,
                hasAskAndTabsScope: access == .askAndTabs,
                isReachable: host.isReachable,
                load: host.load ?? hostLoad(for: id),
                hasReadyProvider: hasReadyProvider,
                supportsSpace: supportsSpace)
        }
        guard
            let chosenID = DeviceHostLoad.selectOffloadTarget(
                isPrivateSpace: isPrivateSpace,
                isLockedSpace: isLockedSpace,
                hasLocalFolder: hasLocalFolder,
                candidates: candidates),
            let chosen = hosts.first(where: { $0.id == chosenID })
        else { return nil }
        return BrowserAskHost(
            id: chosen.id,
            name: chosen.name,
            symbol: chosen.symbol,
            isReachable: chosen.isReachable,
            access: chosen.access ?? pairedByID[chosenID]?.access,
            load: chosen.load ?? hostLoad(for: chosenID))
    }

    /// The Mac a new chat in Space `spaceID` goes to: the one the list is narrowed to, or else the least-loaded
    /// reachable Mac that has the Space, breaking ties by recent use in that Space.
    func macForNewChat(in spaceID: UUID?) -> BrowserLinkedDevice? {
        if let shownMac { return shownMac }
        let macs = deviceLink.pairedMacs
        let online = macs.filter(\.isReachable)
        let able = online.filter { mac in spaceID.map { macModels[mac.id]?.spaceIDs?.contains($0) == true } ?? true }
        let suited = able.isEmpty ? online : able
        let recent = routingThreads.filter { $0.remoteSessionID != nil }.sorted { $0.updatedAt > $1.updatedAt }
        let recentIDs = (recent.filter { $0.spaceID == spaceID } + recent).compactMap(\.hostDeviceID)
        let recentOrder = Dictionary(
            recentIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        if let best = suited.min(by: { lhs, rhs in
            let leftLoad = hostLoad(for: lhs.id)
            let rightLoad = hostLoad(for: rhs.id)
            let leftTier = leftLoad.map { $0.isOverloaded ? 2 : 0 } ?? 1
            let rightTier = rightLoad.map { $0.isOverloaded ? 2 : 0 } ?? 1
            if leftTier != rightTier { return leftTier < rightTier }
            if let leftScore = leftLoad?.routingScore, let rightScore = rightLoad?.routingScore,
                leftScore != rightScore
            {
                return leftScore < rightScore
            }
            let leftRank = recentOrder[lhs.id] ?? Int.max
            let rightRank = recentOrder[rhs.id] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            return lhs.id.uuidString < rhs.id.uuidString
        }) {
            return best
        }
        return macs.first
    }

    // MARK: - Mutators

    private func isFollowing(_ thread: BrowserAskThread) -> Bool {
        thread.turns.last.map { running[$0.id] != nil } ?? false
    }

    /// Notes which of `mac`'s chats it says nothing of any more: the ones its list withholds or leaves out. Every list it
    /// sends tells, whatever it was asked for.
    func noteWithheld(in chats: [BrowserAskHostedChat], from mac: UUID) {
        let listed = Dictionary(chats.map { ($0.thread.id, $0.isWithheld) }, uniquingKeysWith: { $0 || $1 })
        let changed = threadsSnapshot.filter { thread in
            guard thread.hostDeviceID == mac, let session = thread.remoteSessionID else { return false }
            // One the Mac never told of may only be too new for its list.
            return listed[session] ?? (thread.remoteVersion != nil) != thread.isWithheld
        }
        guard !changed.isEmpty else { return }
        let ids = Set(changed.map(\.id))
        mutateThreads { threads in
            for index in threads.indices where ids.contains(threads[index].id) { threads[index].isWithheld.toggle() }
        }
        for id in ids { markDirty(id, content: false) }
    }

    /// Makes `mac`'s part of the list what the Mac says it is, with what it hasn't heard yet on top.
    private func take(_ chats: [BrowserAskHostedChat], from mac: UUID) {
        noteWithheld(in: chats, from: mac)
        let changes = macModels[mac]?.changes ?? [:]
        let listed = Set(chats.map(\.thread.id))
        let listedWorking = Set(chats.filter { !$0.isWithheld && $0.thread.remoteIsWorking }.map(\.thread.id))
        let hasListedChats = chats.contains(where: { !$0.isWithheld })
        let snapshot = threadsSnapshot
        var removedIDs = Set<UUID>()
        var removedTurns: [BrowserAskTurn] = []
        var idleIDs = Set<UUID>()
        for thread in snapshot where thread.hostDeviceID == mac {
            if let session = thread.remoteSessionID, thread.remoteVersion != nil,
                !listed.contains(session), !isFollowing(thread)
            {
                removedIDs.insert(thread.id)
                removedTurns.append(contentsOf: thread.turns)
            } else if thread.remoteIsWorking, !thread.isRunning,
                thread.remoteSessionID.map({ !listedWorking.contains($0) }) ?? true
            {
                idleIDs.insert(thread.id)
            }
        }
        var updates: [(index: Int, thread: BrowserAskThread)] = []
        var additions: [BrowserAskThread] = []
        var dirty: [(id: UUID, content: Bool)] = []
        if hasListedChats {
            let known = Dictionary(
                snapshot.indices.filter { snapshot[$0].hostDeviceID == mac }.compactMap { index in
                    snapshot[index].remoteSessionID.map { ($0, index) }
                }, uniquingKeysWith: { first, _ in first })
            var localIDByRemote: [UUID: UUID] = [:]
            for (remoteID, index) in known { localIDByRemote[remoteID] = snapshot[index].id }
            // Reserve local IDs for new remote chats first so children arriving before their parent
            // in the same batch resolve `parentThreadID` whether updated or newly added.
            var reservedLocalIDs = Set(snapshot.map(\.id))
            var assignedNewIDs: [UUID: UUID] = [:]
            for chat in chats where !chat.isWithheld {
                let remoteID = chat.thread.id
                guard changes[remoteID]?.isDeleted != true, known[remoteID] == nil else { continue }
                if snapshot.contains(where: {
                    $0.id == remoteID && (chat.thread.isDelegatedChild || $0.hostDeviceID == mac)
                }) {
                    continue
                }
                guard assignedNewIDs[remoteID] == nil else { continue }
                let localID = reservedLocalIDs.contains(remoteID) ? UUID() : remoteID
                reservedLocalIDs.insert(localID)
                assignedNewIDs[remoteID] = localID
                localIDByRemote[remoteID] = localID
            }
            for var chat in chats where !chat.isWithheld {
                // This device may keep the parent under an ID of its own.
                if let parentID = chat.thread.parentThreadID, let mapped = localIDByRemote[parentID] {
                    chat.thread.parentThreadID = mapped
                }
                let change = changes[chat.thread.id]
                guard change?.isDeleted != true else { continue }
                if let index = known[chat.thread.id] {
                    guard !removedIDs.contains(snapshot[index].id) else { continue }
                    var thread = snapshot[index]
                    if idleIDs.contains(thread.id) { thread.remoteIsWorking = false }
                    thread.adopt(chat.thread, under: change)
                    if snapshot[index] != thread {
                        updates.append((index: index, thread: thread))
                        dirty.append((thread.id, false))
                    }
                } else if let localID = assignedNewIDs.removeValue(forKey: chat.thread.id) {
                    var thread = chat.thread
                    let remoteID = thread.id
                    if localID != remoteID {
                        thread = BrowserAskThread(
                            id: localID, title: thread.title, hostDeviceID: mac, remoteSessionID: remoteID)
                    }
                    thread.remoteVersion = nil
                    thread.adopt(chat.thread, under: change)
                    additions.append(thread)
                    dirty.append((thread.id, true))
                }
            }
        }
        let didMutate = !removedIDs.isEmpty || !idleIDs.isEmpty || !updates.isEmpty || !additions.isEmpty
        if didMutate {
            for id in removedIDs { markDeleted(id) }
            mutateThreads { threads in
                for item in updates { threads[item.index] = item.thread }
                for index in threads.indices where idleIDs.contains(threads[index].id) {
                    threads[index].remoteIsWorking = false
                }
                if !removedIDs.isEmpty { threads.removeAll { removedIDs.contains($0.id) } }
                if !additions.isEmpty { threads.append(contentsOf: additions) }
                threads.sort { $0.updatedAt > $1.updatedAt }
            }
            for item in dirty { markDirty(item.id, content: item.content) }
        }
        if !removedTurns.isEmpty { forgetWorks(of: removedTurns) }
        forgetForkTitles(of: removedIDs)
        // What the person reads here is read, whatever the Mac thought.
        let unreadViewed =
            threadsSnapshot.filter { $0.hostDeviceID == mac && $0.hasUnread && isViewedOnScreen($0.id) }.map(\.id)
        for id in unreadViewed { markRead(id) }
    }

    /// Brings chat `id`'s turns up to what its Mac says of them, and follows the one it still runs. Turns only this
    /// device has, such as one that never reached the Mac, stay. Those the Mac had and then rewound go.
    private func take(_ turns: [BrowserAskTurn], version: String?, in id: UUID) {
        threadArchiveCoordinator.invalidate(id)
        hydrateInPlace(id, evict: false, waitForPendingWrite: true)
        guard let index = threadIndex(id) else { return }
        let current = threadSnapshot(at: index)
        guard !isFollowing(current) else { return }
        let theirs = Set(turns.map(\.id))
        let rewound = Set(current.rewoundTurnIDs)
        // Still cold, its file can't be read, and the one turn it has is only a summary.
        let before = current.isCold ? [] : current.turns
        let own = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The Mac names what its steps ran in its own way, and this device's copies go.
        defer { forgetWorks(of: before) }
        let updatedTurns =
            (before.filter { !theirs.contains($0.id) && $0.remoteMessageID.map(rewound.contains) != true }.map { turn in
                var turn = turn
                // The Mac doesn't know of it, so it never ran there.
                if turn.state.isRunning { turn.state = .stopped }
                return turn
            } + turns.map { own[$0.id]?.updated(from: $0) ?? $0 }).sorted { $0.startedAt < $1.startedAt }
        let nextVersion = version ?? current.remoteVersion
        let contentChanged = current.isCold || current.turns != updatedTurns
        let versionChanged = current.remoteVersion != nextVersion
        if staleRemoteVersions[id] == nil || version == nil || staleRemoteVersions[id] == version {
            staleRemoteVersions.removeValue(forKey: id)
        }
        if contentChanged || versionChanged {
            mutateThreads { threads in
                threads[index].turns = updatedTurns
                threads[index].coldSummary = nil
                threads[index].remoteVersion = nextVersion
            }
            if contentChanged {
                signalContentChanged(for: id)
                threadArchiveCoordinator.removeCachedTurns(for: id)
            }
            clearHydrationFailure(id)
            markDirty(id, content: contentChanged)
        } else {
            clearHydrationFailure(id)
        }
        let thread = threadSnapshot(at: index)
        guard let turn = thread.runningTurn else { return }
        // Without a lease of its own here, a yes to the turn's questions would reach the Mac as a no.
        beginLease(id)
        start(
            BrowserAskTurnRequest(
                threadID: id, turnID: turn.id, prompt: turn.prompt, steer: false, providerID: turn.providerID,
                modelID: turn.modelID, effortID: thread.effortID, workspacePath: thread.workspacePath,
                clearWorkspace: false, hostDeviceID: thread.hostDeviceID,
                remoteSessionID: thread.remoteSessionID, page: nil, spaceID: thread.spaceID, isRunningThere: true))
    }
}

extension AskConcurrencyBudget {
    /// This device's load with `activeTurns` under way, against what its memory has room for now.
    static func hostLoad(activeTurns: Int, pressure: DeviceMemoryPressure) -> DeviceHostLoad {
        let memoryGB = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
        return .sample(
            activeTurns: activeTurns,
            maxConcurrentTurns: maxConcurrentLocalTurns(physicalMemoryGB: memoryGB, pressure: pressure),
            memoryPressure: pressure)
    }

    static func maxConcurrentLocalTurns(physicalMemoryGB: Int, pressure: DeviceMemoryPressure) -> Int {
        Self().turns(
            physicalMemoryGB: physicalMemoryGB, isWarning: pressure == .warning, isCritical: pressure == .critical)
    }
}

extension BrowserAskThread {
    fileprivate func isChat(_ session: UUID, on mac: UUID) -> Bool {
        hostDeviceID == mac && remoteSessionID == session
    }

    /// Takes what the chat's Mac says of it, except where `change` is still on its way there.
    fileprivate mutating func adopt(_ chat: BrowserAskThread, under change: ChatChange?) {
        title = change?.title ?? chat.title
        isPinned = change?.isPinned ?? chat.isPinned
        // The Mac records its own time for the same settlement. Keep the one Undo was offered for.
        let settled = change?.isSettled ?? (chat.settledAt != nil)
        settledAt = settled ? settledAt ?? chat.settledAt ?? .now : nil
        hasUnread = change?.isUnread ?? chat.hasUnread
        updatedAt = chat.updatedAt
        workspacePath = chat.workspacePath
        takesUnlocking = chat.takesUnlocking
        hasPendingSecretPrompt = chat.hasPendingSecretPrompt
        pendingQuestion = chat.pendingQuestion
        parentThreadID = chat.parentThreadID ?? parentThreadID
        delegatedFrom = chat.delegatedFrom ?? delegatedFrom
        delegatedTaskID = chat.delegatedTaskID ?? delegatedTaskID
        remoteIsWorking = isRunning || chat.remoteIsWorking
        delegatedRole = chat.delegatedRole ?? delegatedRole
        forkedFromThreadID = forkedFromThreadID ?? chat.forkedFromThreadID
        isFolderAgents = chat.isFolderAgents
        hold(to: chat.delegatedTrustCeiling, depth: chat.delegatedDepth)
        rewoundTurnIDs = chat.rewoundTurnIDs
        remoteIsWaitingForBackgroundWork = chat.remoteIsWaitingForBackgroundWork
        remoteWaitingSince = chat.remoteWaitingSince
        remoteHasChildPendingApproval = chat.remoteHasChildPendingApproval
        remotePendingBackgroundTasks = chat.remotePendingBackgroundTasks
        boundTabID = chat.boundTabID ?? boundTabID
        spaceID = change?.spaceID ?? chat.spaceID ?? spaceID
        providerID = chat.providerID ?? providerID
        modelID = chat.modelID ?? modelID
        effortID = chat.effortID ?? effortID
    }
}

extension BrowserAskTurn {
    /// The turn as its Mac has it now, with the prompt and page this device sent it with.
    fileprivate func updated(from turn: BrowserAskTurn) -> BrowserAskTurn {
        var updated = turn
        updated.prompt = prompt
        updated.attachedPage = attachedPage ?? turn.attachedPage
        updated.attachments = attachments.isEmpty ? turn.attachments : attachments
        updated.spaceID = spaceID ?? turn.spaceID
        updated.startedAt = startedAt
        return updated
    }
}
