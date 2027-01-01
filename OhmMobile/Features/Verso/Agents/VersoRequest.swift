import Foundation
import Observation

/// A yes or no a run waits for, and how the answer stands with its Mac. The lip, the feed and the banner all show it.
///
/// It is read anew each time a view draws. One that was answered elsewhere, or whose Space locked, can't be made again.
@MainActor
struct VersoRequest: Identifiable {
    // MARK: - Types

    enum Standing: Equatable {
        /// Nothing was sent, also while this device asks its owner who they are.
        case asking
        /// On its way, which says nothing of whether the Mac takes it.
        case sending
        case failed(String)
        /// The Mac took the answer, or on this device the run did. One that timed out counts as not allowed.
        case confirmed(allowed: Bool)
    }

    /// The requests put aside with Not Now, in every window, until Ohm quits.
    @Observable
    @MainActor
    final class Aside { fileprivate(set) var ids: Set<UUID> = [] }

    // MARK: - Static Variables

    private static let aside = Aside()

    // MARK: - Variables

    let run: BrowserAskThread
    let approval: BrowserAskApproval
    let standing: Standing
    nonisolated var id: UUID { approval.id }
    /// Whether the lip and the banner leave it to the feed, where it goes on waiting.
    var isAside: Bool { Self.aside.ids.contains(id) }
    var details: BrowserAskApproval { OrbitAgentInsight.droppingRepeats(in: approval) }

    // MARK: - Initializers

    /// `approval` of run `runID` as it stands now. Nil once the run may not show, or the request went unanswered here.
    init?(_ approval: BrowserAskApproval, of runID: UUID, in ask: AskSessionStore) {
        guard let run = ask.visibleThreadMetadata(runID), !run.isArchived, !ask.touchesPrivateSpace(run) else {
            return nil
        }
        // The store writes the receipt only after the Mac says it took the answer.
        if let receipt = run.turns.reversed().lazy.flatMap(\.actionReceipts).first(where: { $0.id == approval.id }) {
            standing = .confirmed(allowed: receipt.outcome != .skipped)
        } else if run.turns.last?.pendingApprovals.contains(where: { $0.id == approval.id }) == true {
            standing =
                switch ask.answerDeliveries[approval.id] {
                case .sending: .sending
                case .failed: .failed(String(localized: "Could not deliver decision. Try again."))
                case .authFailed(let message): .failed(message)
                case .confirming, nil: .asking
                }
        } else {
            return nil
        }
        (self.run, self.approval) = (run, approval)
    }

    // MARK: - Actions

    /// What each run waits for first, in every unlocked Space.
    static func waiting(in ask: AskSessionStore) -> [VersoRequest] {
        ask.visibleThreads.compactMap { run in run.pendingApproval.flatMap { VersoRequest($0, of: run.id, in: ask) } }
    }

    /// Sends the answer, unless the run's Space locked since this was drawn. A yes goes only to what `takesYesOrNo`;
    /// a payment or a sign-in is answered in its chat.
    func answer(allowed: Bool, in ask: AskSessionStore) {
        guard let current = VersoRequest(approval, of: run.id, in: ask), !allowed || approval.takesYesOrNo,
            current.run.turns.last?.pendingApprovals.contains(approval) == true
        else { return }
        switch current.standing {
        case .confirmed, .sending: return
        case .asking, .failed: break
        }
        ask.answer(approval.id, allowed: allowed)
    }

    /// Puts it aside. The Mac is told nothing, and the run goes on waiting.
    func notNow() { Self.aside.ids.insert(id) }
}
