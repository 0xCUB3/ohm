import Foundation

/// The runs of every Space that isn't locked or private, by what they need of the person.
struct AskFeed {
    // MARK: - Static Variables

    private static let recentCount = 12

    // MARK: - Variables

    /// The questions with a yes or a no, and those answered a moment ago.
    let requests: [VersoRequest]
    /// Runs that wait for something else, or for what this device hasn't loaded yet.
    let reviews: [BrowserAskThread]
    let active: [BrowserAskThread]
    let recent: [BrowserAskThread]
    /// Whether there are chats beyond the recent ones.
    let hasOlder: Bool

    var ids: [[UUID]] { [requests.map(\.id)] + [reviews, active, recent].map { $0.map(\.id) } }

    // MARK: - Initializers

    @MainActor
    init(in ask: AskSessionStore, answered: [VersoRequest]) {
        let runs = Self.runs(in: ask)
        let waiting = VersoRequest.waiting(in: ask)
        let receipts = answered.compactMap { request in
            waiting.contains { $0.id == request.id } ? nil : VersoRequest(request.approval, of: request.run.id, in: ask)
        }
        let asking = Set(waiting.map(\.run.id))
        let needing = runs.filter {
            !asking.contains($0.id) && ($0.isDelegatedChild ? $0.hasPendingPrompt : $0.lifecycleState == .needsInput)
        }
        // A parent doesn't wait as well for what one of its subagents does, which has a row already.
        let covered = Set((waiting.map(\.run) + needing).compactMap(\.parentThreadID))
        let taken = asking.union(needing.map(\.id))
        var (reviews, active, rest) = (needing, [BrowserAskThread](), [BrowserAskThread]())
        for run in runs where !taken.contains(run.id) && !run.isDelegatedChild {
            let subagents = ask.subagentSummary(for: run.id)
            let state = ask.effectiveLifecycleState(of: run, subagents: subagents)
            if state == .needsInput, !covered.contains(run.id) {
                reviews.append(run)
            } else if subagents.activeCount > 0 || run.remoteIsWorking
                || [.needsInput, .working, .waiting, .unreachable].contains(state)
            {
                active.append(run)
            } else if run.isListedChat, run.hasTurns || run.remoteSessionID != nil {
                rest.append(run)
            }
        }
        let open = rest.filter { !$0.isSettled }.sorted { ($0.feedRank, $1.updatedAt) < ($1.feedRank, $0.updatedAt) }
        requests = receipts + waiting
        self.reviews = reviews
        // By when each began, so they hold still while they work.
        self.active = active.sorted { $0.feedStart > $1.feedStart }
        recent = Array(open.prefix(max(Self.recentCount, open.count { $0.feedRank < 2 })))
        hasOlder = rest.count > recent.count
    }

    // MARK: - Actions

    /// Every chat with something in it, the latest first, or those that say `query` somewhere.
    @MainActor
    static func chats(in ask: AskSessionStore, matching query: String = "") -> [BrowserAskThread] {
        let chats = query.isEmpty ? runs(in: ask) : found(query, in: ask)
        return chats.filter { $0.isListedChat && ($0.hasTurns || $0.remoteSessionID != nil) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    @MainActor
    private static func found(_ query: String, in ask: AskSessionStore) -> [BrowserAskThread] {
        let found = ask.triageBuckets(in: nil, workingShelfEnabled: false, query: query)
        return [found.pinned, found.active, found.working, found.settled, found.elsewhere].flatMap(\.self)
            .filter { !ask.touchesPrivateSpace($0) }
    }

    @MainActor
    private static func runs(in ask: AskSessionStore) -> [BrowserAskThread] {
        ask.visibleThreads.filter { !ask.touchesPrivateSpace($0) }
    }
}

extension BrowserAskThread {
    /// Pinned chats stand first and then unread ones, until they are read here or on a Mac.
    fileprivate var feedRank: Int { isPinned ? 0 : hasUnread ? 1 : 2 }
    fileprivate var feedStart: Date { runningTurn?.startedAt ?? updatedAt }
}
