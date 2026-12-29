/// How far a wake or a result is on its way to the chat it is for.
public enum AskCompletionDeliveryState: String, Codable, Hashable, Sendable {
    case pending
    case claimed
    case delivered
    case acknowledged
    case disposed
}

public enum AskCompletionWake: String, Codable, Hashable, Sendable {
    /// The agent waits for the result in its own turn.
    case settledOnly
    case always
}

/// How a task's result reaches the chat that gave the task: once, by a wake or read in place of one.
public struct AskCompletionDelivery: Codable, Hashable, Sendable {
    public private(set) var state = AskCompletionDeliveryState.pending
    public private(set) var wake = AskCompletionWake.always
    /// Which of the chat's wakes took the result along, with every other one that was there by then.
    public private(set) var generation = 0
    public private(set) var wakes = 0

    public init() {}

    // gdp: law One wake at most: wakes <= 1
    // gdp: law A result that still waits woke nobody: state == pending implies wakes == 0
    // gdp: law What was disposed of never wakes: state == disposed implies wakes == 0
    // gdp: law What was read never wakes: state == acknowledged implies wakes == 0
    // gdp: law A wake the chat got counts: state == delivered implies wakes == 1
    // gdp: law Only a result wakes: result implies isFinished
    // gdp: law A chat at work is never woken: result implies isParentIdle
    // gdp: law Whoever waits is never woken as well: result implies wake == always

    public mutating func claim(isFinished: Bool, isParentIdle: Bool, batch: Int) -> Bool {
        if state != .pending || wake != .always {
            return false
        }
        if !isFinished || !isParentIdle {
            return false
        }
        state = .claimed
        generation = batch
        wakes = 1
        return true
    }

    public mutating func deliver() {
        if state == .claimed {
            state = .delivered
        }
    }

    /// Takes a claim back whose wake never began.
    public mutating func release() {
        if state == .claimed {
            state = .pending
            wakes = 0
        }
    }

    public mutating func acknowledge(isFinished: Bool) {
        if isFinished && state == .pending {
            state = .acknowledged
        }
    }

    public mutating func dispose() {
        if state == .pending {
            state = .disposed
        }
    }

    public mutating func awaitInline() {
        if state == .pending {
            wake = .settledOnly
        }
    }

    public mutating func wakeAlways() {
        wake = .always
    }
}
