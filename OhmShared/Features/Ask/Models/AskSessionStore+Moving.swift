import Foundation
import OhmCore

/// A chat that goes on on another Mac, with what was said and the work in its folder.
extension AskSessionStore {
    // MARK: - Types

    /// A chat on its way to another Mac.
    struct Transit: Equatable {
        let macName: String
        /// Nil until it is known, as from a Mac whose Ohm doesn't say.
        var progress: ChatMoveProgress?
        var isStopping = false

        /// Whether it can still stay where it is. Once the other Mac takes it, only that Mac says how it ends.
        var canStop: Bool { !isStopping && progress.map { $0.stage != .opening } == true }

        var label: String {
            if isStopping { return String(localized: "Canceling the move…") }
            switch progress?.stage {
            case .packing: return String(localized: "Packing for \(macName)…")
            case .sending:
                guard let fraction = progress?.fraction, fraction < 1 else {
                    return String(localized: "Sending to \(macName)…")
                }
                return String(localized: "Sending to \(macName)… \(fraction.formatted(.percent))")
            case .opening: return String(localized: "Opening on \(macName)…")
            case nil: return String(localized: "Moving to \(macName)…")
            }
        }
    }

    enum Move: Equatable {
        case underway(Transit)
        /// There now, as this chat.
        case done(UUID)
    }

    // MARK: - Actions

    /// The Macs chat `id` can move to, once they can be reached. One nobody wrote in yet only changes its Mac.
    func macs(toMove id: UUID) -> [BrowserAskHost] {
        guard let chat = visibleThreadMetadata(id), mayMove(chat), chat.queue.isEmpty, transit(of: id) == nil,
            isDraft(chat) || hosts.first(where: { $0.id == chat.hostDeviceID })?.isReachable == true
        else { return [] }
        return hosts.filter { $0.id != chat.hostDeviceID }
    }

    /// A subagent stays where the chat that waits for it knows it to be, and that chat where its subagents report to.
    func mayMove(_ chat: BrowserAskThread) -> Bool {
        !chat.isRunning && !chat.isDelegatedChild && !chat.delegatedTasks.contains(where: \.isOpen)
    }

    /// Whether chat `id` is on its way to another Mac now.
    func transit(of id: UUID) -> Transit? {
        if case .underway(let transit) = moves[id] { transit } else { nil }
    }

    /// Whether nothing was said in the chat and no Mac knows of it, so nothing has to go anywhere.
    private func isDraft(_ chat: BrowserAskThread) -> Bool { !chat.hasTurns && chat.remoteSessionID == nil }

    /// Moves chat `id` to `mac`, with its folder or into `path` there, and shows it wherever it was shown.
    func move(_ id: UUID, to mac: BrowserAskHost, bringsFolder: Bool = true, path: String? = nil) {
        guard let chat = visibleThreadMetadata(id), moves[id] == nil, mayMove(chat), mac.isReachable else { return }
        if isDraft(chat) {
            setHost(mac.id, for: id)
            if let path { setWorkspace(path, for: id) }
            return
        }
        // This Mac tells how its own moves go from the start.
        moves[id] = .underway(.init(macName: mac.name, progress: chat.hostDeviceID == nil ? .packing : nil))
        Task {
            // A Space may lock after the menu opens or while the transfer waits to start.
            guard let chat = visibleThread(id), mayMove(chat) else {
                moves[id] = nil
                return
            }
            let request = ChatMoveRequest(
                sessionID: chat.remoteSessionID ?? id, destination: mac.id, bringsFolder: bringsFolder, path: path)
            let onProgress: @MainActor (ChatMoveProgress) -> Void = { self.note($0, of: id) }
            let answer: ChatMoveAnswer?
            if let source = chat.hostDeviceID {
                answer = try? await remote.moveChat(request, on: source, onProgress: onProgress)
            } else {
                answer = await sendChat?(request, onProgress)
            }
            await finish(id, chat, to: mac, answer)
        }
    }

    func note(_ progress: ChatMoveProgress, of id: UUID) {
        guard var transit = transit(of: id), transit.progress != progress else { return }
        transit.progress = progress
        moves[id] = .underway(transit)
    }

    /// Keeps chat `id`, which is on its way to another Mac, where it is.
    func stopMove(of id: UUID) {
        guard let chat = threadMetadata(id), var transit = transit(of: id), transit.canStop else { return }
        transit.isStopping = true
        moves[id] = .underway(transit)
        Task {
            let isStopped =
                if let source = chat.hostDeviceID {
                    await remote.stopMove(of: chat.remoteSessionID ?? id, on: source)
                } else { stopSendingChat?(id) ?? false }
            // Too late, it goes on.
            guard !isStopped, var transit = self.transit(of: id) else { return }
            transit.isStopping = false
            moves[id] = .underway(transit)
        }
    }

    private func finish(_ id: UUID, _ chat: BrowserAskThread, to mac: BrowserAskHost, _ answer: ChatMoveAnswer?) async {
        guard case .moved(let session, let leftBehind, let moved) = answer else {
            let wasStopped = transit(of: id)?.isStopping == true
            moves[id] = nil
            guard !wasStopped else { return }
            let reason =
                if case .refused(let reason) = answer { reason } else {
                    String(
                        localized: "It’s still where it was. Check that both Macs are online and have the latest Ohm.")
                }
            BrowserNoticeCenter.shared.post(
                .failure(String(localized: "“\(chat.title)” couldn’t move to \(mac.name). \(reason)")))
            return
        }
        func found() -> UUID? {
            threads.first { $0.hostDeviceID == mac.id && ($0.remoteSessionID ?? $0.id) == session }?.id
        }
        var arrived = found() ?? mac.id.flatMap { arrive(chat, on: $0, as: session, moved) }
        if arrived == nil, let mac = mac.id {
            await syncChats(with: mac)
            arrived = found()
        }
        if let arrived { hand(id, over: arrived) }
        // The chat is gone from there by now, and the person goes on here at once.
        if chat.hostDeviceID == nil { deleteThread(id) } else if arrived != nil { forgetCopy(of: id) }
        moves[id] = arrived.map { .done($0) }
        if !leftBehind.isEmpty {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(
                    message: String(
                        localized: "Moved. Not copied: \(leftBehind.prefix(3).formatted(.list(type: .and)))"),
                    systemImage: "lock.doc"))
        }
        async let there: Void = sync(mac.id)
        async let here: Void = sync(chat.hostDeviceID)
        _ = await (there, here)
    }

    private func sync(_ mac: UUID?) async {
        if let mac { await syncChats(with: mac) }
    }

    /// The chat as `mac` has it now, from what this device knew of it and what the Mac said, or nil for a Mac that said
    /// too little.
    private func arrive(
        _ chat: BrowserAskThread, on mac: UUID, as session: UUID, _ moved: MovedChat?
    ) -> UUID? {
        guard let moved, moved.turnIDs.count == chat.turns.count else { return nil }
        let turns = zip(chat.turns, moved.turnIDs).map { turn, id in
            var turn = turn.copied(as: id)
            turn.host = turn.host ?? .init(deviceID: chat.hostDeviceID)
            turn.remoteMessageID = id
            return turn
        }
        var arrived = BrowserAskThread(
            id: threadMetadata(session) == nil ? session : UUID(), title: chat.title, hostDeviceID: mac,
            remoteSessionID: session, workspacePath: moved.path, providerID: chat.providerID, modelID: chat.modelID,
            effortID: chat.effortID, turns: turns, updatedAt: .now, spaceID: chat.spaceID, isPinned: chat.isPinned)
        arrived.takenOut.pages = chat.takenOut.pages
        arrived.keepLimits(of: chat)
        mutateThreads { $0.insert(arrived, at: 0) }
        markDirty(arrived.id, content: true)
        touchHydrated(arrived.id)
        return arrived.id
    }

    /// Has chat `new` take the place of chat `old` wherever this device shows it, with what the person wrote in it.
    private func hand(_ old: UUID, over new: UUID) {
        composers[new] = composers.removeValue(forKey: old)
        saveDrafts()
        if let place = readingPlaces[old], let turns = threadMetadata(new)?.turns, turns.indices.contains(place.index) {
            readingPlaces[new] = .init(turnID: turns[place.index].id, index: place.index, depth: place.depth)
        }
        for (place, item) in shown where item == .chat(old) { shown[place] = .chat(new) }
        for (tab, beside) in chatsBesideTabs where beside == old { chatsBesideTabs[tab] = new }
        moves[old] = .done(new)
    }

    // MARK: - Actions - Hosting

    /// Whether an agent of this Mac works in `folder` now.
    func works(in folder: String) -> Bool {
        threads.contains { chat in
            chat.hostDeviceID == nil && chat.isRunning
                && chat.workspacePath.map { $0 == folder || $0.hasPrefix(folder + "/") } == true
        }
    }

    /// This Mac's own chat that move `id` brought, if it is still here.
    func movedChat(by id: UUID) -> BrowserAskThread? {
        threadsSnapshot.first { $0.movedFrom?.moveID == id && $0.hostDeviceID == nil && !$0.isArchived }
            .flatMap { thread($0.id) }.flatMap { $0.isCold ? nil : $0 }
    }

    /// Makes a chat that came from another Mac this one's, as `id`, with what its steps did. False when it couldn't all
    /// be written down, and then nothing of it stays, as the other Mac lets go of a chat that is here.
    func receive(
        _ chat: BrowserAskThread, as id: UUID, in folder: String?, works: [UUID: AgentStepWork] = [:]
    ) async -> Bool {
        do { try await keep(works) } catch {
            forgetWorks(of: chat.turns)
            return false
        }
        var own = BrowserAskThread(
            id: id, title: chat.title, workspacePath: folder, providerID: chat.providerID, modelID: chat.modelID,
            effortID: chat.effortID, turns: chat.turns.map { $0.copied() }, updatedAt: .now, spaceID: chat.spaceID,
            isPinned: chat.isPinned)
        // Its agent may not have been looked for yet, just after Ohm opened.
        if !providers(for: nil).isEmpty, provider(own.providerID, for: nil)?.isReady != true {
            (own.providerID, own.modelID, own.effortID) = defaultSelection(for: AskFolder(path: folder))
        }
        own.takenOut.pages = chat.takenOut.pages
        own.movedFrom = chat.movedFrom
        own.keepLimits(of: chat)
        threads.insert(own, at: 0)
        markDirty(own.id, content: true)
        saveNow()
        guard isSaved(id) else {
            deleteThread(id)
            return false
        }
        return true
    }
}

extension BrowserAskThread {
    /// Has the chat do no more on its new Mac than `chat` could where it was.
    fileprivate mutating func keepLimits(of chat: BrowserAskThread) {
        isFolderAgents = chat.isFolderAgents
        hold(to: chat.delegatedTrustCeiling, depth: chat.delegatedDepth)
    }
}
