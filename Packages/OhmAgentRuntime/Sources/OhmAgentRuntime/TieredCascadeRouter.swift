import Foundation

/// Cheapest-first model cascade: deterministic replay, on-device model, fast cloud model, frontier model.
public enum CascadeTier: Int, Sendable, Codable, Equatable, Comparable, CaseIterable {
    case tier0Deterministic = 0
    case tier1OnDevice = 1
    case tier2FastCloud = 2
    case tier3Frontier = 3

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var isCloud: Bool { self >= .tier2FastCloud }

    var escalated: CascadeTier { CascadeTier(rawValue: min(rawValue + 1, Self.tier3Frontier.rawValue)) ?? .tier3Frontier }
}

public struct CascadeTaskSignals: Sendable, Equatable {
    public var hasCompiledSkillMatch: Bool
    public var isStructuredExtractionOnly: Bool
    /// 0...1; values outside the range are clamped, non-finite values count as 1.
    public var estimatedComplexity: Double
    public var keepOnThisMac: Bool
    public var isPrivateSpace: Bool
    public var requiresMultiStepPlanning: Bool
    public var requiresSelfHeal: Bool
    public var onDeviceAvailable: Bool
    /// Confidence reported by the tier that already tried this task, if any.
    public var priorTierConfidence: Double?

    public init(
        hasCompiledSkillMatch: Bool = false,
        isStructuredExtractionOnly: Bool = false,
        estimatedComplexity: Double = 0,
        keepOnThisMac: Bool = false,
        isPrivateSpace: Bool = false,
        requiresMultiStepPlanning: Bool = false,
        requiresSelfHeal: Bool = false,
        onDeviceAvailable: Bool = true,
        priorTierConfidence: Double? = nil
    ) {
        self.hasCompiledSkillMatch = hasCompiledSkillMatch
        self.isStructuredExtractionOnly = isStructuredExtractionOnly
        self.estimatedComplexity = estimatedComplexity
        self.keepOnThisMac = keepOnThisMac
        self.isPrivateSpace = isPrivateSpace
        self.requiresMultiStepPlanning = requiresMultiStepPlanning
        self.requiresSelfHeal = requiresSelfHeal
        self.onDeviceAvailable = onDeviceAvailable
        self.priorTierConfidence = priorTierConfidence
    }
}

public struct CascadeDecision: Sendable, Codable, Equatable {
    public var tier: CascadeTier
    public var reason: String
    public var estimatedLatencyMs: Int
    public var estimatedTokenCostUSD: Double

    public init(tier: CascadeTier, reason: String, estimatedLatencyMs: Int, estimatedTokenCostUSD: Double) {
        self.tier = tier
        self.reason = reason
        self.estimatedLatencyMs = estimatedLatencyMs
        self.estimatedTokenCostUSD = estimatedTokenCostUSD
    }
}

/// Picks the cheapest tier that can do the task, escalating on low prior confidence, self-heal or planning,
/// and never leaving this Mac for `keepOnThisMac` or Private Space tasks.
public struct TieredCascadeRouter: Sendable, Equatable {
    // gdp: law Local-only tasks never reach the cloud: (keepOnThisMac || isPrivateSpace) implies tier <= tier1OnDevice
    // gdp: law On-device tier needs an on-device model: tier == tier1OnDevice implies onDeviceAvailable
    // gdp: law Deterministic tier is free and instant: tier == tier0Deterministic implies (latencyMs == 0 && costUSD == 0)
    // gdp: law Low prior confidence never routes lower than the same signals at full confidence

    public var confidenceThreshold: Double
    /// At or below this complexity a task (routing, summarizing, taint checks) fits the on-device model.
    public var onDeviceComplexityCeiling: Double
    /// Above this complexity a task goes to the frontier model.
    public var frontierComplexityFloor: Double

    public init(
        confidenceThreshold: Double = 0.72,
        onDeviceComplexityCeiling: Double = 0.4,
        frontierComplexityFloor: Double = 0.75
    ) {
        self.confidenceThreshold = confidenceThreshold
        self.onDeviceComplexityCeiling = onDeviceComplexityCeiling
        self.frontierComplexityFloor = frontierComplexityFloor
    }

    public func route(_ signals: CascadeTaskSignals) -> CascadeDecision {
        let complexity = signals.estimatedComplexity.isFinite ? min(max(signals.estimatedComplexity, 0), 1) : 1
        let lowConfidence = signals.priorTierConfidence.map { !($0 >= confidenceThreshold) } ?? false
        let localOnly = signals.keepOnThisMac || signals.isPrivateSpace

        var tier: CascadeTier
        var reason: String
        if signals.requiresMultiStepPlanning {
            tier = .tier3Frontier
            reason = "Needs multi-step planning"
        } else if signals.requiresSelfHeal {
            tier = .tier2FastCloud
            reason = "A compiled step broke and needs self-healing"
        } else if signals.hasCompiledSkillMatch {
            tier = .tier0Deterministic
            reason = "Replays a compiled skill"
        } else if signals.isStructuredExtractionOnly {
            tier = .tier0Deterministic
            reason = "Structured extraction runs without a model"
        } else if complexity <= onDeviceComplexityCeiling {
            tier = .tier1OnDevice
            reason = "Simple routing, summary or check fits the on-device model"
        } else if complexity <= frontierComplexityFloor {
            tier = .tier2FastCloud
            reason = "Moderate task for a fast cloud model"
        } else {
            tier = .tier3Frontier
            reason = "Complex task for the frontier model"
        }

        if lowConfidence, tier < .tier3Frontier {
            tier = tier.escalated
            reason += "; escalated because the prior tier's confidence was below \(confidenceThreshold)"
        }

        if tier == .tier1OnDevice, !signals.onDeviceAvailable, !localOnly {
            tier = .tier2FastCloud
            reason += "; no on-device model, so using a fast cloud model"
        }

        if localOnly, tier.isCloud || (tier == .tier1OnDevice && !signals.onDeviceAvailable) {
            let scope = signals.isPrivateSpace ? "Private Space" : "Keep on this Mac"
            if signals.onDeviceAvailable {
                tier = .tier1OnDevice
                reason += "; \(scope) keeps it on the on-device model"
            } else {
                tier = .tier0Deterministic
                reason += "; \(scope) keeps it on this Mac and no on-device model is available, so only deterministic steps run"
            }
        }

        let (latency, cost) = Self.estimate(tier, complexity: complexity)
        return CascadeDecision(tier: tier, reason: reason, estimatedLatencyMs: latency, estimatedTokenCostUSD: cost)
    }

    static func estimate(_ tier: CascadeTier, complexity: Double) -> (Int, Double) {
        switch tier {
        case .tier0Deterministic: (0, 0)
        case .tier1OnDevice: (300 + Int(complexity * 700), 0)
        case .tier2FastCloud: (900 + Int(complexity * 1_600), 0.0005 + complexity * 0.004)
        case .tier3Frontier: (4_000 + Int(complexity * 12_000), 0.01 + complexity * 0.09)
        }
    }
}
