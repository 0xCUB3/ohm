import Foundation

/// Formal state machine governing remote Live Page & interactive takeover over Device Link.
///
/// Every frame emission, pointer/keyboard/code input event, disconnect, and completion passes
/// through this gate so private/locked targets never stream, unauthorized or displaced peers
/// never see frames or inject input, stale geometry is rejected, human and agent never drive
/// the target simultaneously, and a dropped connection never auto-resumes a waiting agent.
public struct LinkedTakeoverGate: Sendable, Equatable, Codable {
    // MARK: - Variables

    public private(set) var linked: Bool = false
    public private(set) var permitted: Bool = false
    public private(set) var currentSession: Bool = false
    public private(set) var isPrivate: Bool = false
    public private(set) var isLocked: Bool = false
    public private(set) var surfaceOwnedByThread: Bool = false
    public private(set) var active: Bool = false
    public private(set) var ownsLease: Bool = false
    public private(set) var currentTarget: Bool = false
    public private(set) var sameGeneration: Bool = false
    public private(set) var humanControls: Bool = false
    public private(set) var agentMayAct: Bool = true
    public private(set) var disconnected: Bool = false
    public private(set) var personDone: Bool = false
    public private(set) var sameTurn: Bool = false
    public private(set) var sendsFrame: Bool = false
    public private(set) var acceptsInput: Bool = false
    public private(set) var resumesAgent: Bool = false

    // MARK: - Initializers

    public init() {}

    // gdp: law Only permitted linked peers on the current session receive frames: sendsFrame implies (linked && permitted && currentSession)
    // gdp: law Private or locked targets stay hidden: (isPrivate || isLocked) implies !sendsFrame
    // gdp: law Only surfaces owned by the thread stream frames: sendsFrame implies surfaceOwnedByThread
    // gdp: law Input requires a live owned lease and matching target: acceptsInput implies (active && ownsLease && currentTarget)
    // gdp: law Stale geometry generation rejects input: !sameGeneration implies !acceptsInput
    // gdp: law Human and agent never drive the target simultaneously: humanControls implies !agentMayAct
    // gdp: law Disconnect never auto-resumes the agent: disconnected implies !resumesAgent
    // gdp: law Completion resumes only the matching waiting turn: resumesAgent implies (personDone && sameTurn)

    // MARK: - Actions - Lifecycle

    @discardableResult
    public mutating func open(
        linked: Bool,
        permitted: Bool,
        currentSession: Bool,
        isPrivate: Bool,
        isLocked: Bool,
        surfaceOwnedByThread: Bool
    ) -> Bool {
        self.linked = linked
        self.permitted = permitted
        self.currentSession = currentSession
        self.isPrivate = isPrivate
        self.isLocked = isLocked
        self.surfaceOwnedByThread = surfaceOwnedByThread
        disconnected = false
        personDone = false
        sameTurn = false
        resumesAgent = false
        acceptsInput = false
        sameGeneration = false

        if linked && permitted && currentSession && !isPrivate && !isLocked && surfaceOwnedByThread {
            active = true
            ownsLease = true
            currentTarget = true
            humanControls = true
            agentMayAct = false
            sendsFrame = true
            return true
        }
        active = false
        ownsLease = false
        currentTarget = false
        humanControls = false
        agentMayAct = true
        sendsFrame = false
        return false
    }

    @discardableResult
    public mutating func authorizeFrame(
        linked: Bool,
        permitted: Bool,
        currentSession: Bool,
        isPrivate: Bool,
        isLocked: Bool,
        surfaceOwnedByThread: Bool
    ) -> Bool {
        self.linked = linked
        self.permitted = permitted
        self.currentSession = currentSession
        self.isPrivate = isPrivate
        self.isLocked = isLocked
        self.surfaceOwnedByThread = surfaceOwnedByThread
        resumesAgent = false
        if active && ownsLease && linked && permitted && currentSession && !isPrivate && !isLocked
            && surfaceOwnedByThread
        {
            sendsFrame = true
            return true
        }
        sendsFrame = false
        acceptsInput = false
        active = false
        ownsLease = false
        currentTarget = false
        humanControls = false
        return false
    }

    @discardableResult
    public mutating func authorizeInput(sameTarget: Bool, sameGeneration: Bool) -> Bool {
        currentTarget = sameTarget
        self.sameGeneration = sameGeneration
        resumesAgent = false
        if active && ownsLease && linked && permitted && currentSession && !isPrivate && !isLocked
            && surfaceOwnedByThread && sameTarget && sameGeneration
        {
            humanControls = true
            agentMayAct = false
            acceptsInput = true
            return true
        }
        acceptsInput = false
        return false
    }

    @discardableResult
    public mutating func complete(personDone: Bool, sameTurn: Bool) -> Bool {
        self.personDone = personDone
        self.sameTurn = sameTurn
        active = false
        ownsLease = false
        currentTarget = false
        sameGeneration = false
        sendsFrame = false
        acceptsInput = false
        if !disconnected && personDone && sameTurn {
            humanControls = false
            agentMayAct = true
            resumesAgent = true
            return true
        }
        resumesAgent = false
        return false
    }

    public mutating func disconnect() {
        disconnected = true
        active = false
        ownsLease = false
        currentTarget = false
        sameGeneration = false
        sendsFrame = false
        acceptsInput = false
        personDone = false
        sameTurn = false
        resumesAgent = false
        currentSession = false
        humanControls = false
    }

    public mutating func revoke() {
        permitted = false
        active = false
        ownsLease = false
        currentTarget = false
        sameGeneration = false
        sendsFrame = false
        acceptsInput = false
        personDone = false
        sameTurn = false
        resumesAgent = false
        humanControls = false
    }
}
