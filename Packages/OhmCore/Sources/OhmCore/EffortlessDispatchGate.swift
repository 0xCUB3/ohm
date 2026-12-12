import Foundation

/// Formal state machine governing Ohm's seamless chat experience:
/// auto-fallback without dead-ends, Private Space & explicit local-lock walls,
/// Private-safe automatic tab grounding, and approval-gated browser self-control.
public struct EffortlessDispatchGate: Sendable, Equatable, Codable {
    public var isPrivateSpace: Bool = false
    public var explicitLocalLock: Bool = false
    public var hasCloudRoute: Bool = false
    public var hasLocalRoute: Bool = false
    public var routedToCloud: Bool = false
    public var canDispatch: Bool = false
    public var privateTabAttached: Bool = false
    public var targetWasPrivate: Bool = false
    public var actionIsIrreversible: Bool = false
    public var userApproved: Bool = false
    public var lastControlAllowed: Bool = false

    public init() {}

    // gdp: law Auto-grounding never attaches a Private Space tab: privateTabAttached == false
    // gdp: law Private Space and explicit local lock never route to cloud: (isPrivateSpace || explicitLocalLock) implies !routedToCloud
    // gdp: law Private Space never dispatches chat: isPrivateSpace implies !canDispatch
    // gdp: law Regular Space with any permitted route never dead-ends: (!isPrivateSpace && (hasLocalRoute || (!explicitLocalLock && hasCloudRoute))) implies canDispatch
    // gdp: law Browser-control actions never mutate a Private Space: lastControlAllowed implies !targetWasPrivate
    // gdp: law Irreversible browser-control actions require explicit user approval: (actionIsIrreversible && !userApproved) implies !lastControlAllowed

    public mutating func resolveRoute(
        privateSpace: Bool,
        localLock: Bool,
        cloudReady: Bool,
        localReady: Bool
    ) {
        isPrivateSpace = privateSpace
        explicitLocalLock = localLock
        hasCloudRoute = cloudReady
        hasLocalRoute = localReady
        if privateSpace {
            routedToCloud = false
            canDispatch = false
        } else if !localLock && cloudReady {
            routedToCloud = true
            canDispatch = true
        } else if localReady {
            routedToCloud = false
            canDispatch = true
        } else {
            routedToCloud = false
            canDispatch = false
        }
    }

    public mutating func attemptAutoGroundTab(tabIsPrivate: Bool) {
        privateTabAttached = false
        _ = tabIsPrivate
    }

    @discardableResult
    public mutating func authorizeBrowserControl(
        targetIsPrivate: Bool,
        irreversible: Bool,
        approved: Bool
    ) -> Bool {
        targetWasPrivate = targetIsPrivate
        actionIsIrreversible = irreversible
        userApproved = approved
        if !targetIsPrivate && (!irreversible || approved) {
            lastControlAllowed = true
            return true
        }
        lastControlAllowed = false
        return false
    }
}
