import Foundation

/// Keeps an agent's hands off a page the person can see while they use it: it moves the page only between their own
/// touches, never while they watch something full screen, and stops the moment they touch it.
public struct VisiblePageGate: Sendable, Equatable {
    public var personUsing: Bool = false
    public var isFullScreen: Bool = false
    public var agentMoving: Bool = false
    /// Whether the person touched the page while the agent was working on it, which ends that work.
    public var interrupted: Bool = false

    public init() {}

    // gdp: law The agent never moves a page the person is using: personUsing implies !agentMoving
    // gdp: law The agent never moves a page shown full screen: isFullScreen implies !agentMoving
    // gdp: law Interrupted work has stopped: interrupted implies !agentMoving

    public mutating func personTouched() {
        interrupted = interrupted || agentMoving
        personUsing = true
        agentMoving = false
    }

    public mutating func personPaused() {
        personUsing = false
    }

    public mutating func fullScreenChanged(entered: Bool) {
        isFullScreen = entered
        if entered { agentMoving = false }
    }

    public mutating func begin() {
        if !personUsing && !isFullScreen && !interrupted {
            agentMoving = true
        }
    }

    public mutating func end() {
        agentMoving = false
    }

    /// The agent was told its work stopped; it may ask again.
    public mutating func acknowledgeInterruption() {
        interrupted = false
    }
}
