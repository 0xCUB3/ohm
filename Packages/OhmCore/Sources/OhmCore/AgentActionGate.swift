import Foundation

/// What an agent may do without the person, one action at a time, in the permission mode the person chose.
///
/// - Read only reads and never changes anything.
/// - Auto reads, navigates, and edits attached folders freely, and waits before high-impact changes.
/// - Full Access does everything on its own except payments, text from a signed-in page leaving for another site,
///   and actions that explicitly require the person's own confirmation.
///
/// Only the person's answer to an action's own card counts as an approval; nothing a page says does.
public struct AgentActionGate: Sendable, Equatable {
    public private(set) var isPrivateSpace = false
    public private(set) var isReadOnly = false
    public private(set) var hasFullAccess = false
    public private(set) var isPayment = false
    public private(set) var carriesSignedInText = false
    public private(set) var needsOwnYes = false
    public private(set) var changesSomething = false
    public private(set) var waitsForPerson = false
    public private(set) var isApproved = false
    public private(set) var runs = false

    public init() {}

    // gdp: law A private Space runs nothing: isPrivateSpace implies !runs
    // gdp: law Read only changes nothing and pays for nothing: isReadOnly implies !(runs && (changesSomething || isPayment))
    // gdp: law Every payment needs an approval: (runs && isPayment) implies isApproved
    // gdp: law Signed-in text goes to another site only with an approval: (runs && carriesSignedInText) implies isApproved
    // gdp: law What the mode doesn't cover needs an approval: (runs && needsOwnYes) implies isApproved
    // gdp: law Outside Full Access a change needs an approval: (runs && changesSomething && !hasFullAccess) implies isApproved
    // gdp: law Full Access waits for nothing else: (hasFullAccess && !isPayment && !carriesSignedInText && !needsOwnYes) implies !waitsForPerson
    // gdp: law Read only never has Full Access: isReadOnly implies !hasFullAccess
    // gdp: law Nothing waits in a private Space: isPrivateSpace implies !waitsForPerson
    // gdp: law An action that waits has not run: waitsForPerson implies !runs

    // Granting methods come first: gdp-wired's Swift reader is order-sensitive.

    /// The person allowed the action that waits.
    public mutating func approve() {
        if !waitsForPerson || isPrivateSpace {
            return
        }
        if isReadOnly && (changesSomething || isPayment) {
            return
        }
        waitsForPerson = false
        isApproved = true
        runs = true
    }

    /// The person declined the action that waits, or nobody could answer.
    public mutating func decline() {
        waitsForPerson = false
        isApproved = false
        runs = false
    }

    /// Weighs one action. Nothing carries over from the last one.
    public mutating func propose(
        isPrivateSpace: Bool, isReadOnly: Bool, hasFullAccess: Bool,
        isPayment: Bool, carriesSignedInText: Bool, needsOwnYes: Bool, changesSomething: Bool
    ) {
        self.isPrivateSpace = isPrivateSpace
        self.isReadOnly = isReadOnly
        self.hasFullAccess = hasFullAccess && !isReadOnly
        self.isPayment = isPayment
        self.carriesSignedInText = carriesSignedInText
        self.needsOwnYes = needsOwnYes
        self.changesSomething = changesSomething
        isApproved = false
        if isPrivateSpace || (isReadOnly && (changesSomething || isPayment)) {
            waitsForPerson = false
            runs = false
        } else if carriesSignedInText || needsOwnYes || isPayment {
            waitsForPerson = true
            runs = false
        } else if changesSomething && (!hasFullAccess || isReadOnly) {
            waitsForPerson = true
            runs = false
        } else {
            waitsForPerson = false
            runs = true
        }
    }
}
