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
    var forkTitle: String { title.hasSuffix(" fork") ? title : String(localized: "\(title) fork") }

    // MARK: - Mutators

    /// Never lets the chat go further than `ceiling`, nor count as less deep than `depth`.
    mutating func hold(to ceiling: TrustDialMode?, depth: Int) {
        if let ceiling { delegatedTrustCeiling = delegatedTrustCeiling.map { .strictest($0, ceiling) } ?? ceiling }
        delegatedDepth = max(delegatedDepth, depth)
    }
}

extension ChatQuote {
    /// The quote, of the copy of its turn where `copies` has one.
    fileprivate func following(_ copies: [UUID: UUID]) -> ChatQuote {
        var quote = self
        quote.turnID = copies[turnID] ?? turnID
        return quote
    }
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
        guard let chat = thread(id), let last = chat.turns.last(where: { !$0.state.isRunning }),
            let forked = forkThread(id, upToTurnID: last.id)
        else { return nil }
        let copies = Dictionary(uniqueKeysWithValues: zip(chat.turns, forked.turns).map { ($0.id, $1.id) })
        let quotes = page?.quotes?.map { $0.following(copies) }
        var page = page
        page?.quotes = quotes
        if prompt.isEmpty {
            var composer = composers[id] ?? .init()
            composer.draft = ""
            composer.quotes = composer.quotes.map { $0.following(copies) }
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
    /// do no more than its source. Nil when the source may not show, as once its Space was locked.
    @discardableResult
    func forkThread(
        _ sourceID: UUID, upToTurnID: UUID? = nil, title: String? = nil,
        quoting quote: ChatQuote? = nil, select: Bool = false
    ) -> BrowserAskThread? {
        guard let source = thread(sourceID), !source.isCold, isVisible(source) else { return nil }
        let slice: [BrowserAskTurn]
        if let upToTurnID {
            guard let end = source.turns.firstIndex(where: { $0.id == upToTurnID }) else { return nil }
            slice = source.turns[...end].map { $0.copied() }
        } else {
            slice = source.turns.map { $0.copied() }
        }
        let copies = Dictionary(uniqueKeysWithValues: zip(source.turns, slice).map { ($0.id, $1.id) })
        let turns = slice.map { original in
            var turn = original
            if turn.state.isRunning {
                turn.state = .stopped
                turn.finishedAt = turn.finishedAt ?? .now
                turn.pendingApprovals = []
            }
            let quotes = turn.quotes.map { $0.following(copies) }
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
        limit(&forked, asForkOf: source)
        forked.forkedFromTitle = source.title
        if let quote { setQuotes([quote.following(copies)], for: forked.id) }
        mutateThreads { $0.insert(forked, at: 0) }
        markDirty(forked.id, content: true)
        touchHydrated(forked.id)
        if select { show(forked.id) }
        save()
        return forked
    }

    /// Holds `fork` to all that `source` is held to, on top of its own limits, and notes where it came from.
    func limit(_ fork: inout BrowserAskThread, asForkOf source: BrowserAskThread) {
        // A folder the person chose for the fork instead is their choice.
        if source.isFolderAgents, fork.workspacePath == source.workspacePath { fork.isFolderAgents = true }
        fork.hold(to: forkTrustCeiling(of: source), depth: max(source.delegatedDepth, source.isDelegatedChild ? 1 : 0))
        fork.forkedFromThreadID = source.id
    }

    /// What the Mac of `fork`, which hasn't heard of it yet, calls the chat it was made of.
    func forkedSessionID(startedBy fork: BrowserAskThread) -> UUID? {
        guard fork.hostDeviceID != nil, fork.remoteSessionID == nil, let id = fork.forkedFromThreadID else {
            return nil
        }
        return threadMetadata(id)?.remoteSessionID ?? id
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

    /// How far a fork of `source` may go. An older Mac doesn't tell how far it lets a subagent go, and none tells what a
    /// folder an agent chose comes to.
    private func forkTrustCeiling(of source: BrowserAskThread) -> TrustDialMode? {
        guard let mac = source.hostDeviceID, source.delegatedTrustCeiling == nil else {
            return source.delegatedTrustCeiling
        }
        if source.isDelegatedChild { return .look }
        return source.isFolderAgents ? settingsSnapshot(for: mac)?.permissions?.dial ?? .look : nil
    }
}
