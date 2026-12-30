import Foundation

/// What a rewind took out of a chat and out of its message field, for an Undo to put back.
struct BrowserAskRewindBackup: Equatable, Identifiable {
    // MARK: - Types

    /// Where a chat runs and lives. What was said in one place isn't brought into another.
    fileprivate struct Place: Equatable {
        let hostDeviceID: UUID?
        let remoteSessionID: UUID?
        let spaceID: UUID?
        let workspacePath: String?

        init(of thread: BrowserAskThread) {
            hostDeviceID = thread.hostDeviceID
            remoteSessionID = thread.remoteSessionID
            spaceID = thread.spaceID
            workspacePath = thread.workspacePath
        }
    }

    // MARK: - Variables

    let id = UUID()
    /// The turns cut from the chat, in order.
    let turns: [BrowserAskTurn]
    /// The turn the chat ended with then. Once it ends with another, the cut ones no longer follow it.
    fileprivate let lastKeptID: UUID?
    fileprivate let place: Place
    fileprivate let composer: AskComposer?
    fileprivate let edit: AskComposerEdit?

    /// What the message field said before.
    var draft: String { composer?.draft ?? "" }
}

/// Going back to an earlier message of a chat, to say it another way.
extension AskSessionStore {
    // MARK: - Actions - Rewinding

    /// Whether `thread` goes back in place. One another Mac runs is that Mac's to change, and in a private Space the
    /// agent couldn't be told what was said before, so there a prompt is only copied to the message field.
    func offersRewind(in thread: BrowserAskThread) -> Bool {
        thread.hostDeviceID == nil && !touchesPrivateSpace(thread)
    }

    /// Takes the turn `turnID` of chat `id` and all after it out, and puts its prompt back in the message field with
    /// what went along. The agent starts over from the turns that are left. Nil when the chat can't go back there now.
    @discardableResult
    func rewind(_ id: UUID, before turnID: UUID) -> BrowserAskRewindBackup? {
        hydrateInPlace(id, evict: false, waitForPendingWrite: true)
        guard let thread = threadMetadata(id), !thread.isCold, !thread.isRunning, moves[id] == nil,
            isVisible(thread), offersRewind(in: thread),
            let start = thread.turns.firstIndex(where: { $0.id == turnID }),
            !thread.turns[start].isSystemWake
        else { return nil }
        let backup = BrowserAskRewindBackup(
            turns: Array(thread.turns[start...]), lastKeptID: start > 0 ? thread.turns[start - 1].id : nil,
            place: .init(of: thread), composer: composers[id], edit: lastEdit)
        commitRewind(in: id)
        // First, so that nothing the cut turns began wakes the chat or is named to the agent that starts over.
        cancelAllPendingWork(in: id)
        endRun(of: id)
        orchestration.stoppedTasksNoteByThread[id] = nil
        restoreForEditing(thread.turns[start], in: id)
        pendingRewinds[id] = backup
        let cutIDs = backup.turns.map(\.id)
        update(id) {
            $0.turns.removeSubrange(start...)
            if let last = $0.turns.indices.last { $0.turns[last].leftToPerson = nil }
            $0.rewoundTurnIDs += cutIDs
            $0.hasUnread = false
            $0.settledAt = nil
        }
        startOver(id)
        Task { [weak self, rewindUndoWindow] in
            try? await Task.sleep(for: rewindUndoWindow)
            guard let self, pendingRewinds[id]?.id == backup.id else { return }
            commitRewind(in: id)
        }
        return backup
    }

    /// Puts back what `backup` took out of chat `id`, unless the chat went on since, was rewound again or
    /// runs or lives elsewhere now, or a Space that one of them touches was locked.
    @discardableResult
    func undoRewind(_ backup: BrowserAskRewindBackup, in id: UUID) -> Bool {
        hydrateInPlace(id, evict: false, waitForPendingWrite: true)
        guard pendingRewinds[id]?.id == backup.id, let thread = threadMetadata(id), !thread.isCold,
            !thread.isRunning, thread.turns.last?.id == backup.lastKeptID, moves[id] == nil,
            backup.place == .init(of: thread)
        else { return false }
        var whole = thread
        whole.turns += backup.turns
        guard isVisible(whole) else { return false }
        let restored = Set(backup.turns.map(\.id))
        update(id) {
            $0.turns = whole.turns
            $0.rewoundTurnIDs.removeAll(where: restored.contains)
        }
        pendingRewinds[id] = nil
        composers[id] = backup.composer
        lastEdit = backup.edit
        saveDrafts()
        startOver(id)
        return true
    }

    /// Lets go of what the last rewind of chat `id` took out, once there is no undoing it.
    func commitRewind(in id: UUID) {
        guard let backup = pendingRewinds.removeValue(forKey: id) else { return }
        forgetWorks(of: backup.turns)
    }

    /// Has the agent of chat `id` begin again with the turns the chat has now.
    private func startOver(_ id: UUID) {
        if let place = readingPlaces[id], threadMetadata(id)?.turns.contains(where: { $0.id == place.turnID }) != true {
            readingPlaces[id] = nil
        }
        local?.resetSession(threadID: id)
        remote.resetSession(threadID: id)
    }
}
