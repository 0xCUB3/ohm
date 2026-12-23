import Foundation

/// What an agent may do with one tab. A tab the agent opened is its own until the person makes it theirs; a tab of the
/// person's is the agent's to use only once they attached it, named it or allowed it, and only for that turn. One the
/// person took out of the chat is neither read, used nor shown, whoever opened it, until they put it back. The core's
/// `CloseAgentTabs` closes what the agent leaves.
public struct AgentTabGate: Sendable, Equatable {
    public private(set) var isOwn = false
    public private(set) var isGranted = false
    public private(set) var isTakenOut = false
    public private(set) var readByAgent = false
    public private(set) var usedByAgent = false
    public private(set) var shownByAgent = false

    public init() {}

    // gdp: law An agent uses only its own tabs and those the person let it use: usedByAgent implies (isOwn || isGranted)
    // gdp: law An agent neither reads nor uses a tab the person took out of the chat: (readByAgent || usedByAgent) implies !isTakenOut
    // gdp: law An agent shows only a tab it may use: shownByAgent implies ((isOwn || isGranted) && !isTakenOut)

    // Granting methods come first: gdp-wired's Swift reader is order-sensitive.

    /// The agent reads the tab. Answers whether it may.
    public mutating func read() -> Bool {
        if !isTakenOut {
            readByAgent = true
            return true
        }
        return false
    }

    /// The agent acts in the tab. Answers whether it may.
    public mutating func use() -> Bool {
        if (isOwn || isGranted) && !isTakenOut {
            usedByAgent = true
            return true
        }
        return false
    }

    /// The agent brings the tab forward. Answers whether it may.
    public mutating func show() -> Bool {
        if (isOwn || isGranted) && !isTakenOut {
            shownByAgent = true
            return true
        }
        return false
    }

    /// The tab as it is now. What the agent did with it before counts no more.
    public mutating func look(isOwn: Bool, isGranted: Bool, isTakenOut: Bool) {
        self.isOwn = isOwn
        self.isGranted = isGranted
        self.isTakenOut = isTakenOut
        readByAgent = false
        usedByAgent = false
        shownByAgent = false
    }
}
