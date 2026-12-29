import Foundation

/// The runs the Live Activity stands for, and what is to become of it. A card taken away can't come back while Ohm is
/// off screen, so nothing but word from a run's own Mac ends one: hearing nothing of it, or something older than it,
/// leaves it as it was.
struct AgentRunLedger {
    // MARK: - Types

    enum Step: Equatable {
        case leave
        /// Agents are at work, so there is to be a card.
        case show(AgentActivity.ContentState)
        /// The last one ended. The card says so, and stays live for a moment in case the agent goes on.
        case settle(AgentActivity.ContentState)
        /// It didn't. The card stays on the Lock Screen for `life` more.
        case end(AgentActivity.ContentState, life: TimeInterval)
        case clear
    }

    // MARK: - Static Variables

    /// How long a run's end has to hold. An agent that takes up a queued message, or waits for its helpers, is done for
    /// a moment first. It fits in the time iOS gives Ohm for a push.
    static let settling: TimeInterval = 8
    /// How long a Mac may be out of reach before its runs show as offline.
    static let reconnecting: TimeInterval = 60
    /// How long an outcome the person saw on another device stays.
    static let seenLife: TimeInterval = 5 * 60

    // MARK: - Variables

    private(set) var runs: [AgentRun]
    /// When each Mac last said how its runs are.
    private var heardAt: [UUID: Date] = [:]
    private var settlesAt: Date?

    var hasOpenRuns: Bool { runs.contains(where: \.isOpen) }

    // MARK: - Initializers

    /// Takes up from `card`, the one thing left of what was known before Ohm was last closed.
    init(card: AgentActivity.ContentState? = nil) { runs = card?.runs ?? [] }

    // MARK: - Actions

    /// Brings the runs in line with `reports`. Those of a Mac not among `macs` are gone with it, unless `macs` is nil,
    /// when it isn't known which are linked.
    mutating func take(
        _ reports: [AgentRunReport], from macs: Set<UUID>?, replies: AgentRunReplies = .init(), at now: Date = .now
    ) {
        heardAt = Dictionary(
            reports.map { ($0.macID, min($0.writtenAt ?? now, now)) }, uniquingKeysWith: { max($0, $1) })
        let held = runs.filter { run in
            let report = reports.first { $0.macID == run.macID }
            return AgentRunEvidence().keeps(
                linked: macs?.contains(run.macID) ?? true, heard: report != nil,
                newer: report?.speaks(of: run) == true,
                told: report?.runs.contains { $0.isSameChat(as: run) && $0.turnID == run.turnID } == true)
        }
        let told = reports.flatMap { report in
            report.runs.filter { run in !held.contains { $0.isSameChat(as: run) } }.map { run in
                confirm(run, by: report, at: now)
            }
        }
        runs = (told + held.map { $0.quiet(since: now) }).map(replies.applied(to:))
    }

    /// What `run` shows as. A link that drops for a moment changes nothing but the words.
    private func confirm(_ run: AgentRun, by report: AgentRunReport, at now: Date) -> AgentRun {
        if run.isOpen, run.state != .unreachable, let writtenAt = report.writtenAt,
            now.timeIntervalSince(writtenAt) > AgentActivity.ContentState.freshness
        {
            return run.quiet(since: writtenAt == .distantPast ? now : writtenAt)
        }
        guard run.state == .unreachable else { return run }
        let known = runs.first { $0.isSameChat(as: run) && $0.turnID == run.turnID }
        let since = known?.quietSince ?? now
        guard var known, known.isOpen, known.state != .unreachable, now.timeIntervalSince(since) < Self.reconnecting
        else { return run.quiet(since: since) }
        if known.state == .running { known.words = run.words }
        return known.quiet(since: since)
    }

    /// What to do with `card`, the one on screen, which `isOver` once it was ended and only waits to be taken away.
    /// `isRead` says whether the person has a run's chat in front of them here.
    mutating func step(
        from card: AgentActivity.ContentState?, isOver: Bool, at now: Date = .now,
        doneLife: TimeInterval = AgentRun.outcomeLife, settings: AgentActivitySettings = .standard,
        isRead: (AgentRun) -> Bool
    ) -> Step {
        // Kept only while an end still has to hold.
        let settling = settlesAt
        settlesAt = nil
        // An unread chat stays unread for days, and isn't news for as long.
        let live = runs.filter { $0.isOpen || now.timeIntervalSince($0.changedAt) < AgentRun.outcomeLife }
        if live.contains(where: \.isOpen) {
            let told = AgentRun.withoutSubagents(live.filter { $0.isOpen || $0.calls })
            return self.card(of: told, at: now, settings: settings).map(Step.show) ?? .leave
        }
        guard let card else { return .leave }
        // The card goes on about the run it was about.
        let own = live.first { $0.isSameChat(as: card.lead) }
        let outcome = own ?? AgentRun.ranked(live.filter(\.calls)).first
        let isNewlySeen = outcome.map { $0.isSeen == true && $0.callID == card.lead.callID } ?? false
        if isNewlySeen, card.lead.isSeen != true { return .clear }
        if isOver { return (outcome.map(isRead) ?? true) || doneLife <= 0 ? .clear : .leave }
        let due = settling ?? now.addingTimeInterval(Self.settling)
        if now < due { settlesAt = due }
        guard let outcome, var ended = self.card(of: [outcome], at: now, settings: settings) else {
            return now >= due ? .clear : .leave
        }
        ended.namesMac = settings.effectiveShowsMac && card.namesMac
        guard now >= due else { return .settle(ended) }
        // Whoever stopped it knows how it went.
        if isRead(outcome) || outcome.isStopped == true || doneLife <= 0 { return .clear }
        return .end(ended, life: outcome.isSeen == true ? min(Self.seenLife, doneLife) : doneLife)
    }

    /// The card for `runs`, as old as the last word of the Mac its lead is on rather than as this look at it.
    private func card(
        of runs: [AgentRun], at now: Date, settings: AgentActivitySettings
    ) -> AgentActivity.ContentState? {
        let mac = AgentRun.lead(of: runs)?.macID
        return AgentActivity.ContentState(of: runs, at: mac.flatMap { heardAt[$0] } ?? now, settings: settings)
    }

    /// When to look again though nothing changed: once an end has held, or a lost link has been gone for too long.
    func nextLook(after now: Date = .now) -> Date? {
        if let settlesAt { return max(settlesAt, now) }
        return runs.filter { $0.isOpen && $0.state != .unreachable }.compactMap(\.quietSince)
            .map { $0.addingTimeInterval(Self.reconnecting) }.filter { $0 > now }.min()
    }
}

extension AgentRun {
    fileprivate func isSameChat(as other: AgentRun) -> Bool { id == other.id && macID == other.macID }

    fileprivate func quiet(since date: Date) -> AgentRun {
        guard isOpen, quietSince == nil else { return self }
        var run = self
        run.quietSince = date
        return run
    }
}
