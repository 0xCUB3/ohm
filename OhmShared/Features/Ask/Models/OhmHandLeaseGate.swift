import Foundation

/// Who holds the page while an Ask hand works on it: the agent holds a lease only on a resolved target, a person
/// taking over revokes the lease and every grant at once, and each irreversible write spends exactly one grant.
struct OhmHandLeaseGate: Sendable, Equatable {
    private(set) var targetResolved = false
    private(set) var leaseHeldByAgent = false
    private(set) var leaseRevokedByUser = false
    private(set) var pendingGrantValid = false
    private(set) var writeExecuted = false
    private(set) var isPrivateSpace = false

    init() {}

    // gdp: law Ambiguous target never holds a lease or writes: !targetResolved implies (!leaseHeldByAgent && !writeExecuted)
    // gdp: law User takeover revokes the lease and its grants: leaseRevokedByUser implies (!leaseHeldByAgent && !pendingGrantValid && !writeExecuted)
    // gdp: law Irreversible write consumes its grant: writeExecuted implies !pendingGrantValid

    // Granting methods come first: gdp-wired's Swift reader is order-sensitive (see the OhmCore gates).

    /// Hands the page to the agent, unless the target is ambiguous or the person took it over.
    @discardableResult
    mutating func acquireLease() -> Bool {
        if !targetResolved || leaseRevokedByUser {
            return false
        }
        leaseHeldByAgent = true
        return true
    }

    /// Grants the leased agent one irreversible write. A fresh grant opens a new write, so the last one no longer
    /// counts as executed.
    mutating func issueGrant() {
        if !leaseHeldByAgent || leaseRevokedByUser || !targetResolved {
            return
        }
        pendingGrantValid = true
        writeExecuted = false
    }

    /// Runs the granted write, spending the grant.
    @discardableResult
    mutating func executeIrreversibleWrite() -> Bool {
        if !leaseHeldByAgent || leaseRevokedByUser || !pendingGrantValid || !targetResolved {
            return false
        }
        pendingGrantValid = false
        writeExecuted = true
        return true
    }

    /// Starts a run on a target that resolved to one page, or didn't. Nothing carries over from the last run.
    mutating func beginRun(isPrivateSpace: Bool, targetResolved: Bool) {
        self.isPrivateSpace = isPrivateSpace
        self.targetResolved = targetResolved
        leaseHeldByAgent = false
        leaseRevokedByUser = false
        pendingGrantValid = false
        writeExecuted = false
    }

    /// The person takes the page back: the lease and any grant end now.
    mutating func userTakeOver() {
        leaseRevokedByUser = true
        leaseHeldByAgent = false
        pendingGrantValid = false
        writeExecuted = false
    }
}
