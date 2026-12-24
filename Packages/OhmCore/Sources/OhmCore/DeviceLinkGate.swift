import Foundation

/// Formal state machine governing multi-device linking trust, Private Space isolation,
/// pairing lockout, each device's own scope, and State-0 zero-listener guarantees.
///
/// The host's permission mode isn't part of it: that holds the agents, `AgentActionGate`, whoever talks to them. A device
/// let run Ask may do so in Read only too, and may change the mode, as its owner could at the host.
public struct DeviceLinkGate: Sendable, Equatable, Codable {
    public var hostingOptedIn: Bool = false
    public var listenerActive: Bool = false
    public var peerLinked: Bool = false
    public var peerRevoked: Bool = false
    /// Granted host-local scope: 0 = none, 1 = tabsOnly, 2 = approve, 3 = fullControl.
    public var grantedScope: Int = 0
    public var targetWasPrivate: Bool = false
    public var pairingAttempts: Int = 0
    public var pairingSucceeded: Bool = false
    public var lastRequiredScope: Int = 0
    public var lastDispatchAllowed: Bool = false

    public init() {}

    // gdp: law Listener only runs when hosting is explicitly opted in: listenerActive implies hostingOptedIn
    // gdp: law Revoked peer is never simultaneously linked: peerRevoked implies !peerLinked
    // gdp: law Private space data is never exposed over a device link: lastDispatchAllowed implies !targetWasPrivate
    // gdp: law Revoked or unlinked peer never dispatches: (peerRevoked || !peerLinked) implies !lastDispatchAllowed
    // gdp: law Pairing never succeeds when locked out: (pairingAttempts >= 3) implies !pairingSucceeded
    // gdp: law A device does only what its own access covers: lastDispatchAllowed implies (lastRequiredScope >= 1 && grantedScope >= lastRequiredScope)

    public mutating func setHosting(enabled: Bool) {
        hostingOptedIn = enabled
        listenerActive = enabled
    }

    public mutating func beginPairing() {
        pairingAttempts = 0
        pairingSucceeded = false
    }

    @discardableResult
    public mutating func attemptPairing(codeMatches: Bool, initialScope: Int) -> Bool {
        if pairingAttempts >= 3 {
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

    public mutating func updateScope(newScope: Int) {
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
        lastRequiredScope = requiredScope
        if peerLinked && !peerRevoked && !targetIsPrivate && requiredScope >= 1 && grantedScope >= requiredScope {
            lastDispatchAllowed = true
            return true
        }
        lastDispatchAllowed = false
        return false
    }
}
