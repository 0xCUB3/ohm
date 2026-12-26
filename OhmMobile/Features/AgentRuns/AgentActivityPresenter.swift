import ActivityKit
import Foundation
import OSLog

/// Keeps the one Live Activity in line with the ledger: updated in place for as long as it lives, whichever launch of
/// Ohm made it.
@MainActor
final class AgentActivityPresenter {
    // MARK: - Static Variables

    private nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "AgentActivity")

    // MARK: - Variables

    private var ledger: AgentRunLedger?

    var hasOpenRuns: Bool { ledger?.hasOpenRuns == true }

    // MARK: - Actions

    /// Brings the activity in line with `reports`, and returns when to look again though nothing changed. Only an app
    /// in the foreground may start one, so `canStart` says whether it is.
    func present(
        _ reports: [AgentRunReport], from macs: Set<UUID>?, answered: Set<String>, canStart: Bool,
        isRead: (AgentRun) -> Bool
    ) async -> Date? {
        let shown = Self.shown()
        var ledger = self.ledger ?? AgentRunLedger(card: shown.card)
        ledger.take(reports, from: macs, answered: answered)
        let step = ledger.step(from: shown.card, isOver: shown.isOver, isRead: isRead)
        self.ledger = ledger
        await Self.perform(step, canStart: canStart)
        return ledger.nextLook()
    }

    /// Takes the activity away and forgets every run, as when AI is turned off.
    func clear() async {
        ledger = nil
        await Self.perform(.clear, canStart: false)
    }

    // MARK: - Actions - ActivityKit

    /// The card on screen, and whether it was ended and only waits to be taken away.
    private nonisolated static func shown() -> (card: AgentActivity.ContentState?, isOver: Bool) {
        let activities = Activity<AgentActivity>.activities
        if let live = activities.first(where: isLive) { return (live.content.state, false) }
        return (activities.first { $0.activityState == .ended }?.content.state, true)
    }

    private nonisolated static func isLive(_ activity: Activity<AgentActivity>) -> Bool {
        [.active, .stale].contains(activity.activityState)
    }

    private nonisolated static func perform(_ step: AgentRunLedger.Step, canStart: Bool) async {
        let activities = Activity<AgentActivity>.activities
        let live = activities.first(where: isLive)
        // Only one is ever live, so any other is left over.
        var leftovers = live == nil ? [] : activities.filter { $0.id != live?.id }
        switch step {
        case .leave: break
        case .show(let state):
            if let live {
                await update(live, to: state)
            } else if canStart, start(state) {
                leftovers = activities
            }
        case .settle(let state):
            if let live { await update(live, to: state) }
        case .end(let state, let life):
            await live?.end(content(of: state), dismissalPolicy: .after(.now.addingTimeInterval(life)))
        case .clear: leftovers = activities
        }
        for leftover in leftovers { await leftover.end(nil, dismissalPolicy: .immediate) }
    }

    private nonisolated static func start(_ state: AgentActivity.ContentState) -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        do {
            _ = try Activity.request(attributes: AgentActivity(), content: content(of: state))
            return true
        } catch {
            logger.error("Couldn't start the Live Activity: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Updates `activity` when it would read differently, or when what it reads is confirmed anew.
    private nonisolated static func update(
        _ activity: Activity<AgentActivity>, to state: AgentActivity.ContentState
    ) async {
        let (now, next) = (activity.content, content(of: state))
        let gained = next.staleDate?.timeIntervalSince(now.staleDate ?? .distantPast) ?? 0
        guard
            now.state.outline != state.outline || gained > AgentRunLedger.freshness / 3
                || (next.staleDate == nil) != (now.staleDate == nil)
        else { return }
        await activity.update(next)
    }

    private nonisolated static func content(
        of state: AgentActivity.ContentState
    ) -> ActivityContent<AgentActivity.ContentState> {
        ActivityContent(
            state: state,
            staleDate: state.lead.state == .running
                ? state.updatedAt.addingTimeInterval(AgentRunLedger.freshness) : nil,
            relevanceScore: state.lead.state == .needsYou ? 100 : 50)
    }
}
