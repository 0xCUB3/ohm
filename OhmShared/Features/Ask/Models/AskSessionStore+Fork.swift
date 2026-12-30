import Foundation
import OhmCore

/// A chat to go on with apart from this one, by a message that starts with `/fork`.
struct AskForkCommand {
    // MARK: - Static Variables

    static let command = HarnessCommand(
        name: "fork", summary: String(localized: "Go on in a new chat"), hint: String(localized: "message"))

    // MARK: - Variables

    /// What to say first in the new chat, and empty where nothing follows the command.
    let words: String

    // MARK: - Initializers

    init?(_ message: String) {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.command.isRun(by: message) else { return nil }
        words = message.drop { !$0.isWhitespace }.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension BrowserAskThread {
    // MARK: - Variables

    var isFork: Bool { forkedFromThreadID != nil }

    /// What a fork of the chat is called. A fork of a fork isn't called one twice.
    fileprivate var forkTitle: String { title.hasSuffix(" fork") ? title : String(localized: "\(title) fork") }
}

/// Chats that go on from what another one said, and leave that one alone.
extension AskSessionStore {
    // MARK: - Actions - Forking

    func branch(_ id: UUID, after turnID: UUID, quoting quote: ChatQuote? = nil) {
        guard let thread = thread(id), thread.hostDeviceID == nil,
            let end = thread.turns.firstIndex(where: { $0.id == turnID }), !thread.turns[end].state.isRunning
        else { return }
        _ = forkThread(id, upToTurnID: turnID, title: nil, quoting: quote, select: true)
    }

    /// Goes on from the last finished reply of chat `id` in a new one, which it shows, and says `prompt` there. Without
    /// a prompt, what the message field holds besides its words goes to the new chat's. Chat `id` and a turn it runs go
    /// on as they were. Nil when nothing was said yet or the prompt can't be sent.
    @discardableResult
    func forkChat(
        _ id: UUID, saying prompt: String = "", page: BrowserAskPageContext? = nil,
        attachments: [BrowserAskAttachment] = []
    ) -> BrowserAskThread? {
        guard let chat = thread(id), isVisible(chat), let last = chat.turns.last(where: { !$0.state.isRunning }),
            let forked = forkThread(id, upToTurnID: last.id)
        else { return nil }
        if prompt.isEmpty {
            var composer = composers[id] ?? .init()
            composer.draft = ""
            composers[forked.id] = composer
        } else if !submit(prompt: prompt, in: forked.id, page: page, attachments: attachments) {
            deleteThread(forked.id)
            return nil
        }
        composers[id] = .init(draft: draft(for: id))
        saveDrafts()
        show(forked.id)
        return thread(forked.id)
    }

    /// Clones `sourceID` turns up to `upToTurnID` (default latest) into a new thread without auto-running. The clone may
    /// do no more than its source.
    @discardableResult
    func forkThread(
        _ sourceID: UUID, upToTurnID: UUID? = nil, title: String? = nil,
        quoting quote: ChatQuote? = nil, select: Bool = false
    ) -> BrowserAskThread? {
        guard let source = thread(sourceID), !source.isCold else { return nil }
        let slice: [BrowserAskTurn]
        if let upToTurnID {
            guard let end = source.turns.firstIndex(where: { $0.id == upToTurnID }) else { return nil }
            slice = source.turns[...end].map { $0.copied() }
        } else {
            slice = source.turns.map { $0.copied() }
        }
        let copies = Dictionary(uniqueKeysWithValues: zip(source.turns, slice).map { ($0.id, $1.id) })
        func remapped(_ quote: ChatQuote) -> ChatQuote {
            var q = quote
            q.turnID = copies[q.turnID] ?? q.turnID
            return q
        }
        let turns = slice.map { original in
            var turn = original
            if turn.state.isRunning {
                turn.state = .stopped
                turn.finishedAt = turn.finishedAt ?? .now
                turn.pendingApprovals = []
            }
            let quotes = turn.quotes.map(remapped)
            if !quotes.isEmpty { turn.attachedPage?.quotes = quotes }
            return turn
        }
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        var forked = BrowserAskThread(
            id: UUID(),
            title: cleanTitle?.isEmpty == false ? cleanTitle! : source.forkTitle,
            hostDeviceID: source.hostDeviceID,
            workspacePath: source.workspacePath,
            providerID: source.providerID,
            modelID: source.modelID,
            effortID: source.effortID,
            turns: turns,
            spaceID: forkSpaceID(of: source),
            awaitsTitle: false)
        forked.omitsPage = source.omitsPage
        forked.takenOut = source.takenOut
        forked.isFolderAgents = source.isFolderAgents
        forked.delegatedTrustCeiling = forkTrustCeiling(of: source)
        forked.delegatedDepth = source.delegatedDepth
        forked.forkedFromThreadID = source.id
        forked.forkedFromTitle = source.title
        if let quote { setQuotes([remapped(quote)], for: forked.id) }
        mutateThreads { $0.insert(forked, at: 0) }
        markDirty(forked.id, content: true)
        touchHydrated(forked.id)
        if select { show(forked.id) }
        save()
        return forked
    }

    /// Leaves the names of the chats `ids`, which are gone, out of the forks made of them.
    func forgetForkTitles(of ids: Set<UUID>) {
        let forks = threadsSnapshot.filter {
            $0.forkedFromTitle != nil && $0.forkedFromThreadID.map(ids.contains) == true
        }
        for fork in forks { update(fork.id, touch: false, content: false) { $0.forkedFromTitle = nil } }
    }

    /// A fork doesn't hold its source's tab, so one that only the tab kept private goes to live in the tab's Space.
    private func forkSpaceID(of source: BrowserAskThread) -> UUID? {
        guard let space = source.boundTabID.flatMap({ spaceIDForTab?($0) }), isPrivateSpace?(space) == true else {
            return source.spaceID
        }
        return space
    }

    /// How far a fork of `source` may go. The Mac that runs a chat holds it to limits it doesn't tell of, and wouldn't
    /// know to hold its fork to them.
    private func forkTrustCeiling(of source: BrowserAskThread) -> TrustDialMode? {
        guard let mac = source.hostDeviceID, source.delegatedTrustCeiling == nil else {
            return source.delegatedTrustCeiling
        }
        if source.isDelegatedChild { return .look }
        return source.isFolderAgents ? settingsSnapshot(for: mac)?.permissions?.dial ?? .look : nil
    }
}
