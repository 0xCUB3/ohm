import Foundation

/// Lifecycle state machine for the on-demand Chromium Compatibility helper process.
/// Guarantees zero idle background helper processes and strict Private Space isolation.
public struct ChromiumProcessLifecycle: Sendable, Equatable, Codable {
    public var activeCompatTabs: Int = 0
    public var privateCompatTabs: Int = 0
    public var helperRunning: Bool = false
    public var privateUsesEphemeralContext: Bool = true
    public var privateCookiesSynced: Bool = false

    public init() {}

    // gdp: law Zero compat tabs keeps helper stopped: activeCompatTabs == 0 implies !helperRunning
    // gdp: law Helper never runs with negative tabs: activeCompatTabs >= 0 and privateCompatTabs >= 0
    // gdp: law Private compat tabs never exceed total compat tabs: privateCompatTabs <= activeCompatTabs
    // gdp: law Private compat sessions stay ephemeral without cookie sync: privateCompatTabs > 0 implies (privateUsesEphemeralContext and !privateCookiesSynced)

    @discardableResult
    public mutating func syncCookiesIfAllowed(isPrivate: Bool) -> Bool {
        if isPrivate {
            privateCookiesSynced = false
            return false
        }
        return true
    }

    public mutating func reclaimAll() {
        activeCompatTabs = 0
        privateCompatTabs = 0
        helperRunning = false
        privateUsesEphemeralContext = true
        privateCookiesSynced = false
    }

    public mutating func closeCompatTab(isPrivate: Bool) {
        if activeCompatTabs > 0 {
            activeCompatTabs -= 1
        } else {
            activeCompatTabs = 0
        }
        if isPrivate {
            if privateCompatTabs > 0 {
                privateCompatTabs -= 1
            } else {
                privateCompatTabs = 0
            }
        }
        if privateCompatTabs > activeCompatTabs {
            privateCompatTabs = activeCompatTabs
        }
        if activeCompatTabs == 0 {
            helperRunning = false
        }
    }

    public mutating func openCompatTab(isPrivate: Bool) {
        if activeCompatTabs < 0 {
            activeCompatTabs = 0
        }
        if privateCompatTabs < 0 {
            privateCompatTabs = 0
        }
        activeCompatTabs += 1
        if isPrivate {
            privateCompatTabs += 1
        }
        if privateCompatTabs > activeCompatTabs {
            privateCompatTabs = activeCompatTabs
        }
        helperRunning = true
        privateUsesEphemeralContext = true
        privateCookiesSynced = false
    }
}
