import Foundation

/// What the person answered or stopped on this device, which holds until the run's Mac says so itself.
struct AgentRunReplies: Equatable, Sendable {
    // MARK: - Variables

    private var answered: Set<String> = []
    private var stopped: [UUID: Date] = [:]

    // MARK: - Actions

    mutating func answer(_ run: AgentRun) { answered.insert(run.deliveryID) }

    mutating func stop(_ run: AgentRun, at date: Date = .now) { stopped[run.turnID] = date }

    func hasAnswered(_ run: AgentRun) -> Bool { answered.contains(run.deliveryID) }

    /// `run` as it is once its Mac hears of them.
    func applied(to run: AgentRun) -> AgentRun {
        if run.isOpen, let date = stopped[run.turnID] { return run.stopped(at: date) }
        return hasAnswered(run) ? run.answered : run
    }
}
