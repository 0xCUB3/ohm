import Foundation

/// Whether agents may use an app, wait for the person or are refused, from what they answered about that app before.
///
/// Full Access uses apps without asking. A permission macOS holds waits for the person even then, and an app they chose
/// never to allow is refused without a word. What an agent then does in the app is `AgentActionGate`'s to weigh.
public struct ComputerAppGate: Sendable, Equatable {
    public private(set) var isNever = false
    public private(set) var isAlways = false
    public private(set) var isAllowedInChat = false
    public private(set) var hasFullAccess = false
    /// macOS doesn't let Ohm use the app yet.
    public private(set) var needsPermission = false
    public private(set) var allows = false
    public private(set) var asks = false

    public init() {}

    // gdp: law An app set to never isn't used and doesn't ask: isNever implies (!allows && !asks)
    // gdp: law A permission macOS holds always asks: needsPermission implies !allows
    // gdp: law An app is used only as the person allowed: allows implies (isAlways || isAllowedInChat || hasFullAccess)
    // gdp: law Full Access asks for nothing else: (hasFullAccess && !needsPermission) implies !asks
    // gdp: law What waits hasn't been allowed: asks implies !allows

    /// Weighs one action. Nothing carries over from the last one.
    public mutating func propose(
        isNever: Bool, isAlways: Bool, isAllowedInChat: Bool, hasFullAccess: Bool, needsPermission: Bool
    ) {
        self.isNever = isNever
        self.isAlways = isAlways
        self.isAllowedInChat = isAllowedInChat
        self.hasFullAccess = hasFullAccess
        self.needsPermission = needsPermission
        if isNever {
            allows = false
            asks = false
        } else if needsPermission {
            allows = false
            asks = true
        } else if isAlways || isAllowedInChat || hasFullAccess {
            allows = true
            asks = false
        } else {
            allows = false
            asks = true
        }
    }
}
