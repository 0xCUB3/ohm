import Foundation

/// What an agent may do with one tab. A tab the agent opened is its own until the person makes it theirs; a tab of the
/// person's is the agent's to use only once they attached it, named it or allowed it, and only for that turn. Nothing
/// the agent does for its own work shows a tab: that takes the person asking to see it. The core's `CloseAgentTabs`
/// closes what the agent leaves.
public struct AgentTabGate: Sendable, Equatable {
    public private(set) var isOwn = false
    public private(set) var isGranted = false
    public private(set) var personAskedToSee = false
    public private(set) var usedByAgent = false
    public private(set) var shownByAgent = false

    public init() {}

    // gdp: law An agent uses only its own tabs and those the person let it use: usedByAgent implies (isOwn || isGranted)
    // gdp: law An agent shows a tab only when the person asked to see it: shownByAgent implies personAskedToSee

    // Granting methods come first: gdp-wired's Swift reader is order-sensitive.

    /// The agent acts in the tab. Answers whether it may.
    public mutating func use() -> Bool {
        if isOwn || isGranted {
            usedByAgent = true
            return true
        }
        return false
    }

    /// The agent brings the tab forward. Answers whether it may.
    public mutating func show() -> Bool {
        if personAskedToSee && (isOwn || isGranted) {
            shownByAgent = true
            return true
        }
        return false
    }

    /// The tab as it is now. What the agent did with it before counts no more.
    public mutating func look(isOwn: Bool, isGranted: Bool, personAskedToSee: Bool) {
        self.isOwn = isOwn
        self.isGranted = isGranted
        self.personAskedToSee = personAskedToSee
        usedByAgent = false
        shownByAgent = false
    }
}
