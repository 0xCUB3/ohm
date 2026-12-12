import Foundation

/// Pipeline gate governing per-site Shields tiers and Private Space persistence boundaries.
public struct ShieldsPipelineGate: Sendable, Equatable, Codable {
    public var isNeverBreakHost: Bool = false
    public var shieldsEnabled: Bool = true
    public var cosmeticFiltersDisabled: Bool = false
    public var isPrivateSpace: Bool = false
    public var blocksNetwork: Bool = true
    public var injectsScriptlets: Bool = true
    public var rewritesResponse: Bool = true
    public var hidesCosmetics: Bool = true
    public var persistsFilterData: Bool = false

    public init() {}

    // gdp: law Never-break hosts bypass network blocking scriptlets and rewrites: isNeverBreakHost implies (!blocksNetwork && !injectsScriptlets && !rewritesResponse)
    // gdp: law Disabled shields disable every blocking tier: !shieldsEnabled implies (!blocksNetwork && !injectsScriptlets && !rewritesResponse && !hidesCosmetics)
    // gdp: law Disabled cosmetics never hide elements: cosmeticFiltersDisabled implies !hidesCosmetics
    // gdp: law Private space never persists filter data: isPrivateSpace implies !persistsFilterData

    public mutating func configure(
        neverBreak: Bool,
        shieldsEnabled: Bool,
        cosmeticDisabled: Bool,
        isPrivate: Bool
    ) {
        isNeverBreakHost = neverBreak
        self.shieldsEnabled = shieldsEnabled
        cosmeticFiltersDisabled = cosmeticDisabled
        isPrivateSpace = isPrivate
        if isPrivate {
            persistsFilterData = false
        }
        if !shieldsEnabled {
            blocksNetwork = false
            injectsScriptlets = false
            rewritesResponse = false
            hidesCosmetics = false
        } else if neverBreak {
            blocksNetwork = false
            injectsScriptlets = false
            rewritesResponse = false
            hidesCosmetics = false
        } else {
            blocksNetwork = true
            injectsScriptlets = true
            rewritesResponse = true
            hidesCosmetics = !cosmeticDisabled
        }
    }

    @discardableResult
    public mutating func attemptPersistFilterData() -> Bool {
        if isPrivateSpace {
            persistsFilterData = false
            return false
        }
        persistsFilterData = true
        return true
    }

    public mutating func resetToDefault() {
        isNeverBreakHost = false
        shieldsEnabled = true
        cosmeticFiltersDisabled = false
        isPrivateSpace = false
        blocksNetwork = true
        injectsScriptlets = true
        rewritesResponse = true
        hidesCosmetics = true
        persistsFilterData = false
    }
}
