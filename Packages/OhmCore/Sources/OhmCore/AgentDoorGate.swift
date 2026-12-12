import Foundation

/// The Agent Door: whether one external AI client (an MCP / CLI agent reaching Ohm's bridge) may run browser tools.
/// The door switch, the Private Space flag, and kill/revoke are shared by every client; keep one gate per client and
/// fan those calls out to all of them.
///
/// `authorization` codes: 0 = unknown (never asked), 1 = once (this connection only), 2 = always, 3 = denied.
public struct AgentDoorGate: Sendable, Equatable, Codable {
    public private(set) var doorEnabled: Bool = false
    public private(set) var isPrivateSpace: Bool = false
    public private(set) var authorization: Int = 0
    public private(set) var activeConnections: Int = 0
    /// Set by a user kill or revoke; blocks the client until the user authorizes it again.
    public private(set) var sessionKilled: Bool = false
    public private(set) var lastDispatchAllowed: Bool = false

    public init() {}

    // gdp: law a closed door or Private Space never dispatches: (!doorEnabled or isPrivateSpace) implies !lastDispatchAllowed
    // gdp: law dispatch requires explicit consent: lastDispatchAllowed implies (authorization == 1 or authorization == 2)
    // gdp: law a denied client holds no connections: authorization == 3 implies activeConnections == 0
    // gdp: law a killed client has no connections and no dispatch: sessionKilled implies (activeConnections == 0 and !lastDispatchAllowed)
    // gdp: law a closed door holds no connections: !doorEnabled implies activeConnections == 0
    // gdp: law dispatch requires a live connection: lastDispatchAllowed implies activeConnections > 0

    // Methods that can grant come before those that restrict: gdp-wired's Swift reader has missed broken laws
    // when the order was reversed, so Scripts/verify_proofs.sh seeds a mutant per law to keep this honest.

    /// Decides one tool call.
    @discardableResult
    public mutating func dispatch() -> Bool {
        if doorEnabled && !isPrivateSpace && (authorization == 1 || authorization == 2) && !sessionKilled && activeConnections > 0 {
            lastDispatchAllowed = true
            return true
        }
        lastDispatchAllowed = false
        return false
    }


    /// Accepts a connection while the door is open, unless the client is denied or killed. Unknown clients may
    /// connect so the user can be asked, but cannot dispatch until they consent.
    @discardableResult
    public mutating func connect() -> Bool {
        if doorEnabled && authorization != 3 && !sessionKilled {
            activeConnections += 1
            return true
        }
        return false
    }

    /// Records the user's answer. Consent (`once`/`always`) re-admits a killed client; denial drops its connections.
    public mutating func authorize(decision: Int) {
        lastDispatchAllowed = false
        if decision == 1 || decision == 2 {
            authorization = decision
            sessionKilled = false
        } else if decision == 3 {
            authorization = 3
            activeConnections = 0
        } else {
            authorization = 0
        }
    }

    /// `once` consent lasts until the client's last connection closes.
    public mutating func disconnect() {
        if activeConnections > 0 { activeConnections -= 1 }
        if activeConnections == 0 {
            lastDispatchAllowed = false
            if authorization == 1 { authorization = 0 }
        }
    }

    /// Opening the door accepts connections; closing it drops every connection and ends `once` consent.
    public mutating func setDoor(enabled: Bool) {
        doorEnabled = enabled
        lastDispatchAllowed = false
        if !enabled {
            activeConnections = 0
            if authorization == 1 { authorization = 0 }
        }
    }

    public mutating func setPrivateSpace(active: Bool) {
        isPrivateSpace = active
        lastDispatchAllowed = false
    }

    /// The user's stop: drops every connection now and blocks the client until it is authorized again.
    public mutating func userKill() {
        sessionKilled = true
        activeConnections = 0
        lastDispatchAllowed = false
    }

    /// Kill plus forgetting consent, so even an `always` client must be asked again.
    public mutating func revokeAll() {
        sessionKilled = true
        authorization = 0
        activeConnections = 0
        lastDispatchAllowed = false
    }
}
