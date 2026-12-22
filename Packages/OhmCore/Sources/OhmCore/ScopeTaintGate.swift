import Foundation

/// Monotonic taint and scope isolation gate for agent browser runs.
/// Taint bits (`readUntrusted`, `readCredentialed`) only clear on `resetForNewRun`.
public struct ScopeTaintGate: Sendable, Equatable, Codable {
    public var readUntrusted: Bool = false
    public var readCredentialed: Bool = false
    public var isPrivateSpace: Bool = false
    public var keepOnThisMac: Bool = false
    public var cloudDispatchAllowed: Bool = false
    public var egressAllowed: Bool = false
    /// Whether the person allowed the site the last request names, in this turn.
    public var egressApproved: Bool = false
    /// Whether the last request came in Full Access, which opens new sites without asking.
    public var egressHasFullAccess: Bool = false
    /// Whether the last request carries text from a signed-in page to another site.
    public var egressCarriesSignedInText: Bool = false
    public var readGrants: Int = 0

    public init() {}

    // gdp: law Private space grants zero agent reads: isPrivateSpace implies readGrants == 0
    // gdp: law Local-only lock forbids cloud dispatch: keepOnThisMac implies !cloudDispatchAllowed
    // gdp: law Outside Full Access a tainted credentialed run blocks unapproved egress: (readUntrusted && readCredentialed && egressAllowed && !egressHasFullAccess) implies egressApproved
    // gdp: law Signed-in text never leaves unapproved in any mode: (egressCarriesSignedInText && egressAllowed) implies egressApproved
    // gdp: law Read grants are never negative: readGrants >= 0
    // gdp: law Private space never dispatches to cloud: isPrivateSpace implies !cloudDispatchAllowed

    public mutating func configure(attachedTabs: Int, isPrivate: Bool, keepOnThisMac: Bool) {
        isPrivateSpace = isPrivate
        self.keepOnThisMac = keepOnThisMac
        if isPrivate {
            readGrants = 0
            cloudDispatchAllowed = false
        } else {
            readGrants = attachedTabs > 0 ? attachedTabs : 0
        }
        if keepOnThisMac {
            cloudDispatchAllowed = false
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

    public mutating func requestCloudDispatch() {
        if keepOnThisMac || isPrivateSpace {
            cloudDispatchAllowed = false
        } else {
            cloudDispatchAllowed = true
        }
    }

    /// Decides one request to a site outside the turn's scope. `approved` is the person's answer for that site in
    /// this turn, never something a page said, and the next request starts over.
    public mutating func requestOutOfScopeEgress(
        approved: Bool, hasFullAccess: Bool = false, carriesSignedInText: Bool = false
    ) {
        egressApproved = approved
        egressHasFullAccess = hasFullAccess
        egressCarriesSignedInText = carriesSignedInText
        if approved {
            egressAllowed = true
        } else {
            egressAllowed = hasFullAccess && !carriesSignedInText
        }
    }

    public mutating func resetForNewRun(isPrivate: Bool, keepOnThisMac: Bool) {
        readUntrusted = false
        readCredentialed = false
        isPrivateSpace = isPrivate
        self.keepOnThisMac = keepOnThisMac
        cloudDispatchAllowed = false
        egressAllowed = false
        egressApproved = false
        egressHasFullAccess = false
        egressCarriesSignedInText = false
        readGrants = 0
    }
}
