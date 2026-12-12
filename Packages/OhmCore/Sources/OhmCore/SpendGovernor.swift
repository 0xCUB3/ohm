import Foundation

/// Reserve-then-settle spend cap governor (in micro-dollars / micro-units) enforcing hard budget limits.
public struct SpendGovernor: Sendable, Equatable, Codable {
    public var capMicros: Int = 10_000_000
    public var committedMicros: Int = 0
    public var reservedMicros: Int = 0
    public var hasPendingReservation: Bool = false

    public init(capMicros: Int = 10_000_000) {
        self.capMicros = capMicros < 0 ? 0 : capMicros
    }

    // gdp: law Committed plus reserved never exceeds cap: committedMicros + reservedMicros <= capMicros
    // gdp: law Spend counters are never negative: committedMicros >= 0 && reservedMicros >= 0
    // gdp: law No pending reservation means zero reserved: !hasPendingReservation implies reservedMicros == 0
    // gdp: law Cap is non-negative: capMicros >= 0

    @discardableResult
    public mutating func reserve(micros: Int) -> Bool {
        if micros > 0 && !hasPendingReservation && committedMicros + micros <= capMicros {
            reservedMicros = micros
            hasPendingReservation = true
            return true
        }
        return false
    }

    public mutating func settle(actualMicros: Int) {
        if hasPendingReservation {
            if actualMicros > 0 {
                if committedMicros + actualMicros <= capMicros {
                    committedMicros += actualMicros
                } else {
                    committedMicros = capMicros
                }
            }
            reservedMicros = 0
            hasPendingReservation = false
        }
    }

    public mutating func releaseUncancelled() {
        reservedMicros = 0
        hasPendingReservation = false
    }

    public mutating func resetPeriod(newCapMicros: Int) {
        if !hasPendingReservation {
            capMicros = newCapMicros < 0 ? 0 : newCapMicros
            committedMicros = 0
            reservedMicros = 0
        }
    }
}
