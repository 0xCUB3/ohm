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
    public var readGrants: Int = 0

    public init() {}

    // gdp: law Private space grants zero agent reads: isPrivateSpace implies readGrants == 0
    // gdp: law Local-only lock forbids cloud dispatch: keepOnThisMac implies !cloudDispatchAllowed
    // gdp: law Tainted credentialed run blocks unapproved egress: (readUntrusted && readCredentialed) implies !egressAllowed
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
        }
    }

    public mutating func markReadCredentialed() {
        readCredentialed = true
        if readUntrusted {
            egressAllowed = false
        }
    }

    public mutating func requestCloudDispatch() {
        if keepOnThisMac || isPrivateSpace {
            cloudDispatchAllowed = false
        } else {
            cloudDispatchAllowed = true
        }
    }

    public mutating func requestOutOfScopeEgress(approved: Bool) {
        if readUntrusted && readCredentialed {
            egressAllowed = false
        } else {
            egressAllowed = approved
        }
    }

    public mutating func resetForNewRun(isPrivate: Bool, keepOnThisMac: Bool) {
        readUntrusted = false
        readCredentialed = false
        isPrivateSpace = isPrivate
        self.keepOnThisMac = keepOnThisMac
        cloudDispatchAllowed = false
        egressAllowed = false
        readGrants = 0
    }
}
