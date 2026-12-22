import Foundation

/// Whether one action on another Mac app may run now. It takes an app that isn't refused, the person's approval and
/// what macOS asks for, each found again for every action, and no stop since. Nothing an app or a page says is an
/// input.
public struct ComputerUseGate: Sendable, Equatable {
    public private(set) var isRefused = false
    public private(set) var isApproved = false
    public private(set) var hasPermission = false
    public private(set) var isStopped = false
    public private(set) var acts = false

    public init() {}

    // gdp: law Nothing runs without the person's approval: acts implies isApproved
    // gdp: law Nothing runs without what macOS asks for: acts implies hasPermission
    // gdp: law A refused app is never touched: isRefused implies !acts
    // gdp: law A refused app can't be approved: isRefused implies !isApproved
    // gdp: law A stop ends it before the next action: isStopped implies !acts
    // gdp: law A stop takes back the approval: isStopped implies !isApproved

    // Granting methods come first: gdp-wired's Swift reader is order-sensitive.

    /// The person allows this action, on its own or with the app.
    public mutating func approve() {
        if isRefused || isStopped {
            return
        }
        isApproved = true
    }

    /// macOS allows it.
    public mutating func permit() {
        hasPermission = true
    }

    /// Starts the action if it may run, which `acts` then says.
    public mutating func act() {
        if isRefused || isStopped || !isApproved || !hasPermission {
            return
        }
        acts = true
    }

    /// Weighs the next action. Nothing carries over from the last one but a stop.
    public mutating func propose(isRefused: Bool) {
        acts = false
        isApproved = false
        hasPermission = false
        self.isRefused = isRefused
    }

    /// The person stops it. An action already under way finishes; none follows.
    public mutating func stop() {
        isStopped = true
        isApproved = false
        acts = false
    }

    /// The person asked for something new.
    public mutating func resume() {
        isStopped = false
        isApproved = false
        acts = false
    }
}
