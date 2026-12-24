import Foundation

/// Monotonic taint and scope isolation gate for agent browser runs.
/// Taint bits (`readUntrusted`, `readCredentialed`) never clear; the next turn starts a new gate.
public struct ScopeTaintGate: Sendable, Equatable, Codable {
    public var readUntrusted: Bool = false
    public var readCredentialed: Bool = false
    public var isPrivateSpace: Bool = false
    public var egressAllowed: Bool = false
    /// Whether the person allowed the site the last request names, in this turn.
    public var egressApproved: Bool = false
    /// Whether the last request came in Full Access, which opens new sites without asking.
    public var egressHasFullAccess: Bool = false
    /// Whether the last request came in Full Access with every question turned off.
    public var egressAsksNothing: Bool = false
    /// Whether the last request carries text from a signed-in page to another site.
    public var egressCarriesSignedInText: Bool = false
    public var readGrants: Int = 0

    public init() {}

    // gdp: law Private space grants zero agent reads: isPrivateSpace implies readGrants == 0
    // gdp: law Outside Full Access a tainted credentialed run blocks unapproved egress: (readUntrusted && readCredentialed && egressAllowed && !egressHasFullAccess) implies egressApproved
    // gdp: law Signed-in text leaves only approved, or in Full Access with every question off: (egressCarriesSignedInText && egressAllowed) implies (egressApproved || (egressHasFullAccess && egressAsksNothing))
    // gdp: law Read grants are never negative: readGrants >= 0

    public mutating func configure(attachedTabs: Int, isPrivate: Bool) {
        isPrivateSpace = isPrivate
        if isPrivate {
            readGrants = 0
        } else {
            readGrants = attachedTabs > 0 ? attachedTabs : 0
        }
    }

    public mutating func markReadUntrusted() {
        readUntrusted = true
        if readCredentialed {
            egressAllowed = false
            egressApproved = false
        }
    }

    public mutating func markReadCredentialed() {
        readCredentialed = true
        if readUntrusted {
            egressAllowed = false
            egressApproved = false
        }
    }

    /// Decides one request to a site outside the turn's scope. `approved` is the person's answer for that site in
    /// this turn, never something a page said, and the next request starts over.
    public mutating func requestOutOfScopeEgress(
        approved: Bool, hasFullAccess: Bool = false, asksNothing: Bool = false, carriesSignedInText: Bool = false
    ) {
        egressApproved = approved
        egressHasFullAccess = hasFullAccess
        egressAsksNothing = asksNothing
        egressCarriesSignedInText = carriesSignedInText
        if approved {
            egressAllowed = true
        } else {
            egressAllowed = hasFullAccess && (!carriesSignedInText || asksNothing)
        }
    }
}
