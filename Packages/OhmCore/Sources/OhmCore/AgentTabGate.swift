import Foundation

/// What an agent may do with one tab. A tab the agent opened is its own until the person makes it theirs; a tab of the
/// person's is the agent's to use only once they attached it, named it or allowed it, and only for that turn. Nothing
/// the agent does for its own work shows a tab: that takes the person asking to see it. Closing the agent's tabs when
/// its chat ends spares the one the person is looking at.
public struct AgentTabGate: Sendable, Equatable {
    public private(set) var isOwn = false
    public private(set) var isGranted = false
    public private(set) var isShown = false
    public private(set) var personAskedToSee = false
    public private(set) var usedByAgent = false
    public private(set) var shownByAgent = false
    public private(set) var closedByCleanup = false

    public init() {}

    // gdp: law An agent uses only its own tabs and those the person let it use: usedByAgent implies (isOwn || isGranted)
    // gdp: law An agent shows a tab only when the person asked to see it: shownByAgent implies personAskedToSee
    // gdp: law Cleaning up closes only the agent's own tabs: closedByCleanup implies isOwn
    // gdp: law Cleaning up never closes the tab the person looks at: closedByCleanup implies !isShown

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

    /// The agent's chat ended, and its tabs close with it. Answers whether this one does.
    public mutating func cleanUp() -> Bool {
        if isOwn && !isShown {
            closedByCleanup = true
            return true
        }
        return false
    }

    /// The tab as it is now. What the agent did with it before counts no more.
    public mutating func look(isOwn: Bool, isGranted: Bool, isShown: Bool, personAskedToSee: Bool) {
        self.isOwn = isOwn
        self.isGranted = isGranted
        self.isShown = isShown
        self.personAskedToSee = personAskedToSee
        usedByAgent = false
        shownByAgent = false
        closedByCleanup = false
    }

    /// The person makes the tab theirs, which ends every claim the agent had on it.
    public mutating func keep() {
        isOwn = false
        isGranted = false
        usedByAgent = false
        shownByAgent = false
        closedByCleanup = false
    }
}
