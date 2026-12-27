import Foundation

/// The per-turn delivery decision `MemoryRouter` runs for every candidate block: a Private or revoked turn opens
/// nothing and delivers nothing, only approved, visible, unmuted revisions are delivered, and the delivered token
/// cost never exceeds the budget.
public struct MemoryDeliveryGate: Sendable, Equatable {
    public private(set) var isPrivateSpace = false
    public private(set) var isLockedSpace = false
    public private(set) var authorized = false
    public private(set) var storeOpened = false
    public private(set) var budget = 0
    public private(set) var spent = 0
    public private(set) var deliveredCount = 0
    public private(set) var lastDelivered = false
    public private(set) var lastApproved = false
    public private(set) var lastVisible = false
    public private(set) var lastMuted = false

    public private(set) var lastCurrent = false
    public private(set) var lastExpired = false

    public init() {}

    // gdp: law Locked Space never opens or delivers: isLockedSpace implies (!storeOpened && deliveredCount == 0 && spent == 0)
    // gdp: law Superseded archived pending or expired facts never reach delivery: lastDelivered implies (lastCurrent && !lastExpired)
    // gdp: law Private Space never opens the store: isPrivateSpace implies !storeOpened
    // gdp: law Private Space delivers nothing: isPrivateSpace implies (deliveredCount == 0 && spent == 0)
    // gdp: law Delivery stays within the token budget: spent <= budget
    // gdp: law Only approved visible unmuted blocks are delivered: lastDelivered implies (lastApproved && lastVisible && !lastMuted)
    // gdp: law A revoked turn holds nothing: !authorized implies (deliveredCount == 0 && spent == 0 && !storeOpened)

    // Granting methods come first: gdp-wired's Swift reader is order-sensitive (see the OhmCore gates).

    /// Admits one block when the turn may read and the block's current revision is approved, visible to the turn,
    /// unmuted, and fits the remaining budget.
    public mutating func offer(
        cost: Int, approved: Bool, visible: Bool, muted: Bool, current: Bool = true, expired: Bool = false
    ) -> Bool {
        lastCurrent = current
        lastExpired = expired
        lastApproved = approved
        lastVisible = visible
        lastMuted = muted
        lastDelivered = false
        if !authorized || !storeOpened || isPrivateSpace || isLockedSpace || !current || expired || !approved
            || !visible || muted || cost < 0
            || cost > budget - spent
        {
            return false
        }
        spent += cost
        deliveredCount += 1
        lastDelivered = true
        return true
    }

    /// Allows the store to open for this turn, unless the turn is Private or revoked.
    public mutating func openStore() -> Bool {
        if !authorized || isPrivateSpace || isLockedSpace {
            return false
        }
        storeOpened = true
        return true
    }

    /// Starts a turn. A Private Space turn starts unauthorized.
    public mutating func begin(isPrivateSpace: Bool, budget: Int, isLockedSpace: Bool = false) {
        self.isPrivateSpace = isPrivateSpace
        self.isLockedSpace = isLockedSpace
        authorized = !isPrivateSpace && !isLockedSpace
        storeOpened = false
        self.budget = max(0, budget)
        spent = 0
        deliveredCount = 0
        lastDelivered = false
    }

    /// A lock or revocation cancels the turn's pending delivery.
    public mutating func revoke() {
        authorized = false
        storeOpened = false
        spent = 0
        deliveredCount = 0
        lastDelivered = false
    }
}
