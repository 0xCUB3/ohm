import Foundation
import OhmCore

/// A chat that goes on on another Mac, with what was said and the work in its folder.
extension AskSessionStore {
    // MARK: - Types

    enum Move: Equatable {
        /// On its way to the Mac of this name.
        case underway(String)
        /// There now, as this chat.
        case done(UUID)
    }

    // MARK: - Actions

    /// The Macs chat `id` can move to, once they can be reached.
    func macs(toMove id: UUID) -> [BrowserAskHost] {
        guard let chat = visibleThreadMetadata(id), chat.hasTurns, mayMove(chat), chat.queue.isEmpty, moves[id] == nil,
            hosts.first(where: { $0.id == chat.hostDeviceID })?.isReachable == true
        else { return [] }
        return hosts.filter { $0.id != chat.hostDeviceID }
    }

    /// A subagent stays where the chat that waits for it knows it to be, and that chat where its subagents report to.
    func mayMove(_ chat: BrowserAskThread) -> Bool {
        !chat.isRunning && !chat.isDelegatedChild && !chat.delegatedTasks.contains(where: \.isOpen)
    }

    /// Moves chat `id` to `mac`, with its folder or into `path` there, and shows it wherever it was shown.
    func move(_ id: UUID, to mac: BrowserAskHost, bringsFolder: Bool = true, path: String? = nil) {
        guard let chat = visibleThreadMetadata(id), moves[id] == nil, mayMove(chat), mac.isReachable else { return }
        moves[id] = .underway(mac.name)
        Task {
            // A Space may lock after the menu opens or while the transfer waits to start.
            guard let chat = visibleThread(id), mayMove(chat) else {
                moves[id] = nil
                return
            }
            let request = ChatMoveRequest(
                sessionID: chat.remoteSessionID ?? id, destination: mac.id, bringsFolder: bringsFolder, path: path)
            let answer: ChatMoveAnswer?
            if let source = chat.hostDeviceID {
                answer = try? await remote.moveChat(request, on: source)
            } else {
                answer = await sendChat?(request)
            }
            await finish(id, chat, to: mac, answer)
        }
    }

    private func finish(_ id: UUID, _ chat: BrowserAskThread, to mac: BrowserAskHost, _ answer: ChatMoveAnswer?) async {
        guard case .moved(let session, let leftBehind) = answer else {
            moves[id] = nil
            let reason =
                if case .refused(let reason) = answer { reason } else {
                    String(
                        localized: "It’s still where it was. Check that both Macs are online and have the latest Ohm.")
                }
            BrowserNoticeCenter.shared.post(
                .failure(String(localized: "“\(chat.title)” couldn’t move to \(mac.name). \(reason)")))
            return
        }
        if let mac = mac.id { await syncChats(with: mac) }
        let arrived = threads.first { $0.hostDeviceID == mac.id && ($0.remoteSessionID ?? $0.id) == session }
        if let arrived {
            composers[arrived.id] = composers.removeValue(forKey: id)
            saveDrafts()
            for (place, item) in shown where item == .chat(id) { shown[place] = .chat(arrived.id) }
            for (tab, beside) in chatsBesideTabs where beside == id { chatsBesideTabs[tab] = arrived.id }
            moves[id] = .done(arrived.id)
        }
        if let source = chat.hostDeviceID { await syncChats(with: source) } else { deleteThread(id) }
        moves[id] = arrived.map { .done($0.id) }
        guard !leftBehind.isEmpty else { return }
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: String(localized: "Moved. Not copied: \(leftBehind.prefix(3).formatted(.list(type: .and)))"),
                systemImage: "lock.doc"))
    }

    // MARK: - Actions - Hosting

    /// Whether an agent of this Mac works in `folder` now.
    func works(in folder: String) -> Bool {
        threads.contains { chat in
            chat.hostDeviceID == nil && chat.isRunning
                && chat.workspacePath.map { $0 == folder || $0.hasPrefix(folder + "/") } == true
        }
    }

    /// Makes a chat that came from another Mac this one's, as `id`, and writes it down before the other lets go.
    func receive(_ chat: BrowserAskThread, as id: UUID, in folder: String?) {
        var own = BrowserAskThread(
            id: id, title: chat.title, workspacePath: folder, providerID: chat.providerID, modelID: chat.modelID,
            effortID: chat.effortID, turns: chat.turns.map { $0.copied() }, updatedAt: .now, spaceID: chat.spaceID,
            isPinned: chat.isPinned)
        // Its agent may not have been looked for yet, just after Ohm opened.
        if !providers(for: nil).isEmpty, provider(own.providerID, for: nil)?.isReady != true {
            (own.providerID, own.modelID, own.effortID) = defaultSelection(for: AskFolder(path: folder))
        }
        own.takenOut.pages = chat.takenOut.pages
        threads.insert(own, at: 0)
        markDirty(own.id, content: true)
        saveNow()
    }
}
