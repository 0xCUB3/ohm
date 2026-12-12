import Foundation

/// Single-use dispatch grant gate binding an agent action to live DOM/origin state and stop generation.
/// Prevents stale-binding dispatch, post-expiry/post-stop execution, and nonce replay.
public struct DispatchGrantGate: Sendable, Equatable, Codable {
    public var grantIssued: Bool = false
    public var grantConsumed: Bool = false
    public var bindingValid: Bool = false
    public var grantExpired: Bool = false
    public var stopRevoked: Bool = false
    public var dispatched: Bool = false

    public init() {}

    // gdp: law Dispatched action requires issued valid unexpired unrevoked grant: dispatched implies (grantIssued && bindingValid && !grantExpired && !stopRevoked)
    // gdp: law Expired grant never dispatches: grantExpired implies !dispatched
    // gdp: law Stop revocation blocks dispatch: stopRevoked implies !dispatched
    // gdp: law Consumed grant prevents replay: grantConsumed implies !grantIssued

    @discardableResult
    public mutating func attemptDispatch() -> Bool {
        if grantIssued && bindingValid && !grantExpired && !stopRevoked && !grantConsumed && !dispatched {
            dispatched = true
            return true
        }
        if dispatched {
            grantConsumed = true
            grantIssued = false
        }
        dispatched = false
        return false
    }

    public mutating func revokeByStop() {
        stopRevoked = true
        dispatched = false
    }

    public mutating func expire() {
        grantExpired = true
        dispatched = false
    }

    public mutating func invalidateOnMutation() {
        bindingValid = false
        dispatched = false
    }

    public mutating func issueGrant(bindingValid: Bool) {
        grantIssued = true
        grantConsumed = false
        self.bindingValid = bindingValid
        grantExpired = false
        stopRevoked = false
        dispatched = false
    }
}
