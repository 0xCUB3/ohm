/// Whether a chat stands by itself in the sidebar, in search and everywhere else chats are listed.
public struct ListedChat: Sendable {
    public init() {}

    // gdp: law A chat with a parent never lists: hasParent implies !result
    // gdp: law A chat another device gave its task never lists: hasOrigin implies !result
    // gdp: law A side chat never lists: isSide implies !result
    // gdp: law Every other chat lists: (!hasParent && !hasOrigin && !isSide) implies result
    public func permits(hasParent: Bool, hasOrigin: Bool, isSide: Bool) -> Bool {
        return !hasParent && !hasOrigin && !isSide
    }
}

/// Whether this Mac passes a chat that runs on another one on to its own linked devices.
public struct RelayedChat: Sendable {
    public init() {}

    // gdp: law Only a subagent is passed on: result implies isDelegated
    // gdp: law Only this Mac's own chats pass theirs on: result implies startedHere
    // gdp: law Such a subagent is always passed on: (isDelegated && startedHere) implies result
    public func permits(isDelegated: Bool, startedHere: Bool) -> Bool {
        return isDelegated && startedHere
    }
}

/// Whether an agent may stop a chat it gave a task, each by how far it may go on its own.
public struct DelegatedTrust: Sendable {
    public init() {}

    // gdp: law An agent never stops what may do more than it: child > parent implies !result
    // gdp: law What may do no more can be stopped: child <= parent implies result
    public func permits(child: Int, parent: Int) -> Bool {
        return child <= parent
    }
}

/// Whether what a subagent said last is its result.
public struct DelegatedResult: Sendable {
    public init() {}

    // gdp: law A turn at work is no result: isWorking implies !result
    // gdp: law What it still waits for holds its result: waits implies !result
    // gdp: law What is over is a result: (hasStarted && !isWorking && !waits) implies result
    public func permits(hasStarted: Bool, isWorking: Bool, waits: Bool) -> Bool {
        return hasStarted && !isWorking && !waits
    }
}

/// Whether the folders found on another Mac say where a task goes.
public struct DelegatedWorkspace: Sendable {
    public init() {}

    // gdp: law No match is refused: matches == 0 implies !result
    // gdp: law Several matches are refused: matches > 1 implies !result
    // gdp: law One match is taken: matches == 1 implies result
    public func permits(matches: Int) -> Bool {
        return matches == 1
    }
}
