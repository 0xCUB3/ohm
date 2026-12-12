import Foundation

/// State machine governing an active human-supervised or hands-free agent driving session.
/// Guarantees that inactive sessions, human takeovers, hardware kill switches, and zero-tab states
/// never permit agent action dispatch.
public struct DrivingSession: Sendable, Equatable, Codable {
    public var sessionActive: Bool = false
    public var humanDriving: Bool = false
    public var agentCanDispatch: Bool = false
    public var killRevoked: Bool = false
    public var stopGeneration: Int = 0
    public var attachedTabCount: Int = 0

    public init() {}

    // gdp: law Inactive session never dispatches: !sessionActive implies !agentCanDispatch
    // gdp: law Human takeover blocks agent dispatch: humanDriving implies !agentCanDispatch
    // gdp: law Kill switch blocks agent dispatch: killRevoked implies !agentCanDispatch
    // gdp: law Active dispatch requires attached tabs: agentCanDispatch implies attachedTabCount > 0

    public mutating func start(attachedTabs: Int) {
        let tabs = attachedTabs > 0 ? attachedTabs : 0
        sessionActive = true
        humanDriving = false
        killRevoked = false
        attachedTabCount = tabs
        agentCanDispatch = tabs > 0
    }

    public mutating func humanTakeover() {
        humanDriving = true
        agentCanDispatch = false
    }

    public mutating func handBack(attachedTabs: Int) {
        let tabs = attachedTabs > 0 ? attachedTabs : 0
        attachedTabCount = tabs
        humanDriving = false
        if sessionActive && !killRevoked && tabs > 0 {
            agentCanDispatch = true
        } else {
            agentCanDispatch = false
        }
    }

    public mutating func hardwareKill() {
        killRevoked = true
        agentCanDispatch = false
        sessionActive = false
        stopGeneration += 1
    }

    public mutating func stop() {
        sessionActive = false
        humanDriving = false
        killRevoked = false
        agentCanDispatch = false
        attachedTabCount = 0
        stopGeneration += 1
    }
}
