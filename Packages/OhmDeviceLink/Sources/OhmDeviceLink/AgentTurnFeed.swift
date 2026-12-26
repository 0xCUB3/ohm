/// One turn's live frames in the order its host sent them, beside the snapshots read of it. A frame shows once, and
/// one that never came holds back those after it until a snapshot tells what it said.
public struct AgentTurnFeed: Sendable {
    // MARK: - Variables

    private let turnID: String
    private var shown = 0
    private var held: [RemoteAgentStreamFrame] = []

    /// Whether a frame is missing, which only a snapshot can make up for.
    public var hasGap: Bool { !held.isEmpty }

    // MARK: - Initializers

    public init(turnID: String) { self.turnID = turnID }

    // MARK: - Actions

    /// The frames to show now that `frame` came.
    public mutating func take(_ frame: RemoteAgentStreamFrame) -> [RemoteAgentStreamFrame] {
        guard let frameTurnID = frame.turnID, let sequence = frame.sequence else {
            return frame.turnID == nil || frame.turnID == turnID ? [frame] : []
        }
        guard frameTurnID == turnID, sequence > held.last?.sequence ?? shown else { return [] }
        held.append(frame)
        return release()
    }

    /// Whether a snapshot taken after frame `sequence` says more than was shown, and the frames to show after it. A
    /// host that doesn't say which frame it was has everything held shown as it is.
    public mutating func take(snapshotAt sequence: Int?) -> (isNews: Bool, frames: [RemoteAgentStreamFrame]) {
        guard let sequence else {
            defer { held.removeAll() }
            shown = held.last?.sequence ?? shown
            return (false, held)
        }
        guard sequence > shown else { return (false, []) }
        shown = sequence
        held.removeAll { $0.sequence ?? 0 <= sequence }
        return (true, release())
    }

    private mutating func release() -> [RemoteAgentStreamFrame] {
        let ready = held.enumerated().prefix { $0.element.sequence == shown + $0.offset + 1 }.map(\.element)
        held.removeFirst(ready.count)
        shown += ready.count
        return ready
    }
}
