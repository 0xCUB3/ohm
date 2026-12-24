import Foundation

/// The person's answers to agents asking to act: one question on screen at a
/// time, and at most `maximumWaiting` open. A question closes unanswered,
/// which declines it, once the agent waiting on it is gone.
@MainActor
final class BrowserAgentApprovals {
    // MARK: - Types

    /// One open question, and who waits on its answer.
    private struct Question {
        let waiter: ObjectIdentifier
        let dismissal: BrowserPromptDismissal
    }

    // MARK: - Static Variables

    static let maximumWaiting = 4

    // MARK: - Variables

    private let dialogs = BrowserDialogPresenter()
    private var open: [Question] = []
    /// The question asked last, which the next one waits for.
    private var last: Task<Void, Never>?

    // MARK: - Actions - Questions

    /// Whether the person let `waiter`'s agent do `action`; no when too many
    /// questions already wait. Invokes `onAlwaysAllow` when the person chose
    /// to remember the answer and the question was not dismissed.
    func allows(
        _ action: BrowserAgentAction, for waiter: ObjectIdentifier, onAlwaysAllow: @MainActor () -> Void = {}
    ) async -> Bool {
        guard open.count < Self.maximumWaiting else { return false }
        let dismissal = BrowserPromptDismissal()
        let earlier = last
        let answer = Task { [dialogs] in
            await earlier?.value
            guard !dismissal.isDismissed else { return BrowserAgentAnswer.declined }
            let answer = await dialogs.approve(action, dismissal: dismissal)
            return dismissal.isDismissed ? .declined : answer
        }
        open.append(Question(waiter: waiter, dismissal: dismissal))
        last = Task { _ = await answer.value }
        let answered = await answer.value
        open.removeAll { $0.dismissal === dismissal }
        if answered.lasts { onAlwaysAllow() }
        return answered.allows
    }

    /// Closes the question `waiter` waits on, unanswered.
    func withdraw(_ waiter: ObjectIdentifier) {
        for question in open where question.waiter == waiter { question.dismissal.dismiss() }
    }

    /// Closes every open question unanswered.
    func dismissAll() {
        for question in open { question.dismissal.dismiss() }
    }
}
