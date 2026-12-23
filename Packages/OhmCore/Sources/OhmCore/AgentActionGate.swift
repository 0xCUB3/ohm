import Foundation

/// What an agent may do without the person, one action at a time, in the permission mode the person chose.
///
/// - Read only reads and never changes anything.
/// - Ask reads and browses freely, and waits before anything that changes something and before a new site once the turn
///   read a signed-in page.
/// - Full Access does everything on its own, new sites after a signed-in page included. It waits for a payment, unless
///   the person turned on payments without asking for this Mac, for text from a signed-in page on its way to another
///   site, for what a separate switch the person left off covers, and for words that every later chat would follow.
///
/// Only the person's answer to an action's own card, or to an earlier one for the same site in the same turn, counts as
/// an approval; nothing a page says does.
public struct AgentActionGate: Sendable, Equatable {
    public private(set) var isPrivateSpace = false
    public private(set) var isReadOnly = false
    public private(set) var hasFullAccess = false
    public private(set) var paysWithoutAsking = false
    public private(set) var isPayment = false
    public private(set) var carriesSignedInText = false
    public private(set) var isSwitchedOff = false
    public private(set) var steersLaterChats = false
    public private(set) var opensNewSite = false
    public private(set) var changesSomething = false
    public private(set) var waitsForPerson = false
    public private(set) var isApproved = false
    public private(set) var runs = false

    public init() {}

    // gdp: law A private Space runs nothing: isPrivateSpace implies !runs
    // gdp: law Read only changes nothing and pays for nothing: isReadOnly implies !(runs && (changesSomething || isPayment))
    // gdp: law A payment runs only with an approval, or in Full Access with the payments switch on: (runs && isPayment) implies (isApproved || (hasFullAccess && paysWithoutAsking))
    // gdp: law Signed-in text goes to another site only with an approval: (runs && carriesSignedInText) implies isApproved
    // gdp: law What another switch turns off needs an approval: (runs && isSwitchedOff) implies isApproved
    // gdp: law Words later chats follow are set only with an approval: (runs && steersLaterChats) implies isApproved
    // gdp: law Outside Full Access a new site after a signed-in page needs an approval: (runs && opensNewSite && !hasFullAccess) implies isApproved
    // gdp: law Outside Full Access a change needs an approval: (runs && changesSomething && !hasFullAccess) implies isApproved
    // gdp: law Full Access waits for nothing else, new sites included: (hasFullAccess && !isPayment && !carriesSignedInText && !isSwitchedOff && !steersLaterChats) implies !waitsForPerson
    // gdp: law Read only never has Full Access: isReadOnly implies !hasFullAccess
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
        isPrivateSpace: Bool, isReadOnly: Bool, hasFullAccess: Bool, paysWithoutAsking: Bool, isPayment: Bool,
        carriesSignedInText: Bool, isSwitchedOff: Bool, steersLaterChats: Bool, opensNewSite: Bool,
        changesSomething: Bool
    ) {
        self.isPrivateSpace = isPrivateSpace
        self.isReadOnly = isReadOnly
        self.hasFullAccess = hasFullAccess && !isReadOnly
        self.paysWithoutAsking = paysWithoutAsking
        self.isPayment = isPayment
        self.carriesSignedInText = carriesSignedInText
        self.isSwitchedOff = isSwitchedOff
        self.steersLaterChats = steersLaterChats
        self.opensNewSite = opensNewSite
        self.changesSomething = changesSomething
        isApproved = false
        if isPrivateSpace || (isReadOnly && (changesSomething || isPayment)) {
            waitsForPerson = false
            runs = false
        } else if carriesSignedInText || isSwitchedOff || steersLaterChats {
            waitsForPerson = true
            runs = false
        } else if hasFullAccess && !isReadOnly {
            waitsForPerson = isPayment && !paysWithoutAsking
            runs = !isPayment || paysWithoutAsking
        } else {
            waitsForPerson = isPayment || opensNewSite || changesSomething
            runs = !(isPayment || opensNewSite || changesSomething)
        }
    }
}
