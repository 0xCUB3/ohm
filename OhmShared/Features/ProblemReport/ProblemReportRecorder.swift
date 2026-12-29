import Foundation

/// Something that went wrong or that Ask did, told in fixed values only. No case can carry an address, a title, a
/// prompt, a reply, a path or an error's own words, so none can reach a report.
enum ProblemReportEvent: Equatable, Sendable {
    case pageFailed(NavigationError, code: Int64)
    case rendererStopped
    case askFailed(AskFailure.Category)
    case askTool(BrowserAskStepKind, seconds: Int?, succeeded: Bool)

    // MARK: - Variables

    /// What the event says in a report.
    var summary: String {
        switch self {
        case .pageFailed, .rendererStopped, .askFailed: failure ?? ""
        case .askTool(let kind, let seconds, let succeeded):
            "Ask tool \(kind.rawValue) \(succeeded ? "ok" : "failed")" + (seconds.map { " in \($0)s" } ?? "")
        }
    }

    /// What tells one kind of failure from another, or nil for what only led up to one.
    var failure: String? {
        switch self {
        case .pageFailed(let error, let code): "Page failed \(error.code) (\(code))"
        case .rendererStopped: "Page process stopped"
        case .askFailed(let category): "Ask failed \(category.rawValue)"
        case .askTool: nil
        }
    }

    // MARK: - Initializers

    /// The tool call `step` made, or nil while it runs.
    init?(step: BrowserAskStep) {
        guard step.isFinished else { return nil }
        let seconds = step.startedAt.flatMap { start in
            step.finishedAt.map { Int(max(0, $0.timeIntervalSince(start)).rounded()) }
        }
        self = .askTool(step.kind ?? .other, seconds: seconds, succeeded: !step.isError && step.wasInterrupted != true)
    }
}

/// The last moments before a report, kept in memory only. Nothing a private window or a locked Space did is recorded.
@MainActor
final class ProblemReportRecorder {
    // MARK: - Types

    private struct Entry {
        let event: ProblemReportEvent
        /// Where it happened, which leaves it out once one of them locks. Never part of a report.
        let spaceIDs: Set<UUID>
        let instant: ContinuousClock.Instant
    }

    // MARK: - Static Variables

    static let shared = ProblemReportRecorder()
    static let capacity = 100
    static let window: Duration = .seconds(30)

    // MARK: - Variables

    private var entries: [Entry] = []

    // MARK: - Actions - Recording

    /// Keeps `event` of `spaceIDs`, which the caller found neither private nor locked.
    func record(_ event: ProblemReportEvent, in spaceIDs: Set<UUID>, at now: ContinuousClock.Instant = .now) {
        prune(at: now)
        entries.append(Entry(event: event, spaceIDs: spaceIDs, instant: now))
        entries.removeFirst(max(0, entries.count - Self.capacity))
    }

    /// Keeps `event` of a page in Space `spaceID`, unless the Space is private, locked or unknown.
    func record(_ event: ProblemReportEvent, in spaceID: UUID, of workspaceID: UUID, state: CoreState) {
        guard let workspace = state.workspaces[workspaceID], !workspace.kind.isPrivate,
            let space = workspace.spaces.model(spaceID),
            !space.requiresAuthentication || state.spaceAccess[spaceID]?.isUnlocked == true
        else { return }
        record(event, in: [spaceID])
    }

    // MARK: - Actions - Reading

    /// What happened in the last moments, oldest first, without what happened in `lockedSpaceIDs`.
    func recent(excluding lockedSpaceIDs: Set<UUID>, at now: ContinuousClock.Instant = .now) -> [ProblemReport.Event] {
        prune(at: now)
        return entries.filter { $0.spaceIDs.isDisjoint(with: lockedSpaceIDs) }.map {
            ProblemReport.Event(event: $0.event, secondsAgo: Int(($0.instant.duration(to: now)).components.seconds))
        }
    }

    private func prune(at now: ContinuousClock.Instant) {
        entries.removeAll { $0.instant.duration(to: now) > Self.window }
    }
}
