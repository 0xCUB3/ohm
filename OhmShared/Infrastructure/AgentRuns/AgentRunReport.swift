import Foundation

/// What a device last heard of one Mac's runs, and how much that is worth.
struct AgentRunReport: Equatable, Sendable {
    // MARK: - Variables

    let macID: UUID
    var runs: [AgentRun]
    /// When the Mac wrote it, or nil while the Mac itself is on the line and this is how things are.
    var writtenAt: Date?

    // MARK: - Actions

    /// Whether leaving `run` out says that it is over. A report from before the run began doesn't know of it.
    func speaks(of run: AgentRun) -> Bool { writtenAt.map { $0 >= run.startedAt } ?? true }
}
