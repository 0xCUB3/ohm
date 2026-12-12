import Foundation

/// Formal state machine governing Living Routines: State-0 zero-timer guarantees,
/// Private Space isolation, single-flight execution, Tier-0 change gating, and
/// automatic circuit-breaker pause after 3 consecutive failures.
public struct RoutineGate: Sendable, Equatable, Codable {
    public var hasEnabledRoutine: Bool = false
    public var schedulerActive: Bool = false
    public var routineEnabled: Bool = false
    public var requiresChange: Bool = false
    public var changeDetected: Bool = false
    public var targetWasPrivate: Bool = false
    public var runningCount: Int = 0
    public var consecutiveFailures: Int = 0
    public var lastRunAllowed: Bool = false

    public init() {}

    // gdp: law Scheduler only runs when at least one routine is enabled: schedulerActive implies hasEnabledRoutine
    // gdp: law Routines never run on a Private Space: lastRunAllowed implies !targetWasPrivate
    // gdp: law At most one routine execution is in flight: runningCount <= 1
    // gdp: law Three consecutive failures automatically pause the routine: consecutiveFailures >= 3 implies !routineEnabled
    // gdp: law Change-gated routines never run when nothing changed: (requiresChange && !changeDetected) implies !lastRunAllowed
    // gdp: law Disabled routines never execute: !routineEnabled implies !lastRunAllowed

    public mutating func syncScheduler(enabledRoutineCount: Int) {
        if enabledRoutineCount > 0 {
            hasEnabledRoutine = true
            schedulerActive = true
        } else {
            hasEnabledRoutine = false
            schedulerActive = false
        }
    }

    public mutating func configureRoutine(enabled: Bool, requiresChangeGate: Bool) {
        requiresChange = requiresChangeGate
        lastRunAllowed = false
        if enabled {
            consecutiveFailures = 0
            routineEnabled = true
        } else {
            routineEnabled = false
        }
    }

    @discardableResult
    public mutating func beginRun(targetIsPrivate: Bool, pageChanged: Bool) -> Bool {
        targetWasPrivate = targetIsPrivate
        changeDetected = pageChanged
        if routineEnabled && !targetIsPrivate && runningCount == 0 && (!requiresChange || pageChanged) {
            runningCount = 1
            lastRunAllowed = true
            return true
        }
        lastRunAllowed = false
        return false
    }

    public mutating func finishRun(succeeded: Bool) {
        runningCount = 0
        lastRunAllowed = false
        if succeeded {
            consecutiveFailures = 0
        } else {
            if consecutiveFailures < 3 {
                consecutiveFailures += 1
            }
            if consecutiveFailures >= 3 {
                routineEnabled = false
            }
        }
    }
}
