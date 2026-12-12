import Foundation

/// Truthful approval lifecycle for agent actions with a cancellable 3-second countdown
/// and strict reversibility enforcement on undo.
public struct ApprovalWorkflow: Sendable, Equatable, Codable {
    public enum Phase: String, Sendable, Equatable, Codable {
        case idle
        case countdown
        case executing
        case completed
        case cancelled
        case undone
    }

    public var phase: Phase = .idle
    public var countdown: Int = 0
    public var reversible: Bool
    public var executed: Bool = false

    public init(reversible: Bool = true) {
        self.reversible = reversible
    }

    // gdp: law cancelled approval never becomes executed: phase == "cancelled" implies !executed
    // gdp: law countdown stays within 0 to 3: countdown >= 0 and countdown <= 3
    // gdp: law undone requires reversible and executed: phase == "undone" implies (reversible and executed)
    // gdp: law countdown phase always shows a remaining second: phase == "countdown" implies countdown > 0
    // gdp: law executed only after completing: executed implies (phase == "completed" or phase == "undone")

    public mutating func startCountdown() {
        if phase == .idle {
            phase = .countdown
            countdown = 3
        }
    }

    public mutating func tick() {
        if phase == .countdown {
            if countdown > 1 {
                countdown -= 1
            } else {
                countdown = 0
                phase = .executing
            }
        }
    }

    public mutating func cancel() {
        if phase == .idle || phase == .countdown {
            phase = .cancelled
            countdown = 0
        }
    }

    public mutating func complete() {
        if phase == .executing {
            phase = .completed
            executed = true
            countdown = 0
        }
    }

    public mutating func undo() {
        if phase == .completed && reversible && executed {
            phase = .undone
        }
    }
}
