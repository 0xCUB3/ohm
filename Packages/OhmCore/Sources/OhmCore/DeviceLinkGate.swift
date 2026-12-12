import Foundation

/// Formal state machine governing multi-device linking trust, Private Space isolation,
/// pairing lockout, scope authority ceiling, and State-0 zero-listener guarantees.
public struct DeviceLinkGate: Sendable, Equatable, Codable {
    public var hostingOptedIn: Bool = false
    public var listenerActive: Bool = false
    public var peerLinked: Bool = false
    public var peerRevoked: Bool = false
    /// Granted host-local scope: 0 = none, 1 = tabsOnly, 2 = approve, 3 = fullControl.
    public var grantedScope: Int = 0
    /// Host Trust Dial ceiling: 1 = look/tabs, 2 = ask/approve, 3 = handsFree/full.
    public var hostCeiling: Int = 2
    public var targetWasPrivate: Bool = false
    public var incomingTabLandedPrivate: Bool = false
    public var pairingAttempts: Int = 0
    public var pairingExpired: Bool = false
    public var pairingSucceeded: Bool = false
    public var lastDispatchAllowed: Bool = false

    public init() {}

    // gdp: law Listener only runs when hosting is explicitly opted in: listenerActive implies hostingOptedIn
    // gdp: law Revoked peer is never simultaneously linked: peerRevoked implies !peerLinked
    // gdp: law Private space data is never exposed over a device link: lastDispatchAllowed implies !targetWasPrivate
    // gdp: law Incoming remote tabs never land in a Private Space: incomingTabLandedPrivate == false
    // gdp: law Revoked or unlinked peer never dispatches: (peerRevoked || !peerLinked) implies !lastDispatchAllowed
    // gdp: law Pairing never succeeds when expired or locked out: (pairingAttempts >= 3 || pairingExpired) implies !pairingSucceeded
    // gdp: law Dispatch requires active granted scope within host ceiling: lastDispatchAllowed implies (grantedScope > 0 && hostCeiling > 0)

    public mutating func setHosting(enabled: Bool) {
        hostingOptedIn = enabled
        listenerActive = enabled
    }

    public mutating func beginPairing() {
        pairingAttempts = 0
        pairingExpired = false
        pairingSucceeded = false
    }

    public mutating func expirePairing() {
        pairingExpired = true
        pairingSucceeded = false
    }

    @discardableResult
    public mutating func attemptPairing(codeMatches: Bool, initialScope: Int) -> Bool {
        if pairingExpired || pairingAttempts >= 3 {
            pairingSucceeded = false
            return false
        }
        if codeMatches && initialScope >= 1 && initialScope <= 3 {
            pairingSucceeded = true
            peerLinked = true
            peerRevoked = false
            grantedScope = initialScope
            lastDispatchAllowed = false
            return true
        }
        pairingAttempts += 1
        pairingSucceeded = false
        return false
    }

    public mutating func updateScope(newScope: Int, hostCeiling newCeiling: Int) {
        if newCeiling >= 1 && newCeiling <= 3 {
            hostCeiling = newCeiling
        }
        if peerLinked && !peerRevoked && newScope >= 1 && newScope <= 3 {
            grantedScope = newScope
        }
        lastDispatchAllowed = false
    }

    public mutating func revokePeer() {
        peerLinked = false
        peerRevoked = true
        grantedScope = 0
        lastDispatchAllowed = false
    }

    @discardableResult
    public mutating func authorizeCapability(requiredScope: Int, targetIsPrivate: Bool) -> Bool {
        targetWasPrivate = targetIsPrivate
        let effectiveCeiling = grantedScope < hostCeiling ? grantedScope : hostCeiling
        if peerLinked && !peerRevoked && !targetIsPrivate && requiredScope >= 1 && effectiveCeiling >= requiredScope && hostCeiling > 0 {
            lastDispatchAllowed = true
            return true
        }
        lastDispatchAllowed = false
        return false
    }

    public mutating func receiveRemoteTab(activeSpaceIsPrivate: Bool) {
        incomingTabLandedPrivate = false
        _ = activeSpaceIsPrivate
    }
}
