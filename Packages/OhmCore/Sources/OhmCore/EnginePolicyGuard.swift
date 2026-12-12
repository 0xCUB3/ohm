import Foundation

/// Engine routing state machine enforcing that FairPlay/DRM hosts always stay on Fast (WebKit).
public struct EnginePolicyGuard: Sendable, Equatable, Codable {
    public var isFairPlayHost: Bool = false
    public var pinnedCompatibility: Bool = false
    public var requiresCompatibility: Bool = false
    public var selectedCompatibility: Bool = false

    public init() {}

    // gdp: law FairPlay hosts never route to compatibility: isFairPlayHost implies !selectedCompatibility

    public mutating func route(fairPlay: Bool, pinnedCompat: Bool, needsCompat: Bool) {
        isFairPlayHost = fairPlay
        pinnedCompatibility = pinnedCompat
        requiresCompatibility = needsCompat
        if fairPlay {
            selectedCompatibility = false
        } else {
            selectedCompatibility = pinnedCompat || needsCompat
        }
    }

    public mutating func setPin(compat: Bool) {
        pinnedCompatibility = compat
        if isFairPlayHost {
            selectedCompatibility = false
        } else {
            selectedCompatibility = compat || requiresCompatibility
        }
    }

    public mutating func resetToFast() {
        pinnedCompatibility = false
        requiresCompatibility = false
        selectedCompatibility = false
    }
}
