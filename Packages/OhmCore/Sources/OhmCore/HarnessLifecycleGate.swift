import Foundation

/// Lifecycle gate for agent harness child workers, channel binding, turn dispatch, and idle reaping.
public struct HarnessLifecycleGate: Sendable, Equatable, Codable {
    public var channelBound: Bool = false
    public var turnDispatched: Bool = false
    public var activeChildren: Int = 0
    public var maxChildren: Int = 3
    public var pendingApprovals: Int = 0
    public var pendingTasks: Int = 0
    public var reaped: Bool = false

    public init(maxChildren: Int = 3) {
        self.maxChildren = maxChildren < 0 ? 0 : maxChildren
    }

    // gdp: law Turn never dispatches before channel bind: turnDispatched implies channelBound
    // gdp: law Active children stay within cap: activeChildren <= maxChildren && activeChildren >= 0
    // gdp: law Idle reap requires zero pending work: reaped implies (pendingApprovals == 0 && pendingTasks == 0 && activeChildren == 0)
    // gdp: law Pending counts are never negative: pendingApprovals >= 0 && pendingTasks >= 0

    public mutating func spawnChild() {
        if activeChildren < maxChildren {
            activeChildren += 1
            reaped = false
        }
    }

    // gdp: law finishing a child frees exactly one slot: activeChildren + 1 == old(activeChildren) or (activeChildren == 0 and old(activeChildren) == 0)
    public mutating func finishChild() {
        if activeChildren > 0 {
            activeChildren -= 1
        }
    }

    public mutating func bindChannel() {
        channelBound = true
        reaped = false
    }

    public mutating func dispatchTurn() {
        if channelBound {
            turnDispatched = true
            reaped = false
        }
    }

    public mutating func beginApproval() {
        pendingApprovals += 1
        reaped = false
    }

    public mutating func finishApproval() {
        if pendingApprovals > 0 {
            pendingApprovals -= 1
        }
    }

    public mutating func beginTask() {
        pendingTasks += 1
        reaped = false
    }

    public mutating func finishTask() {
        if pendingTasks > 0 {
            pendingTasks -= 1
        }
    }

    @discardableResult
    public mutating func attemptIdleReap() -> Bool {
        if pendingApprovals == 0 && pendingTasks == 0 && activeChildren == 0 {
            reaped = true
            turnDispatched = false
            channelBound = false
            return true
        }
        return false
    }

    public mutating func forceKillAll() {
        activeChildren = 0
        pendingApprovals = 0
        pendingTasks = 0
        turnDispatched = false
        channelBound = false
        reaped = true
    }
}
