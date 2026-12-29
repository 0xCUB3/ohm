import Foundation

/// Authorization tier for Ohm self-inspection and self-healing operations.
public enum OhmSelfHealTier: Int, Sendable, Codable, Equatable, Comparable {
    /// Read-only diagnostics (`ohm_diagnose`).
    case readOnly = 0
    /// Scoped, reversible repair with an explicit native diff card (`ohm_repair`).
    case confirmable = 1
    /// Sensitive action only a person may take in Settings or System Settings (deep-link card only).
    case humanOnly = 2
    /// Never allowed (Private/locked Space, secrets, OS consent bypass, self-modifying code).
    case forbidden = 3

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Decision produced by `OhmSelfHealGate`.
public struct OhmSelfHealDecision: Sendable, Codable, Equatable {
    public let allowed: Bool
    public let requiresConfirmation: Bool
    public let requiresHumanAction: Bool
    public let reason: String?
    public let provenanceWarning: String?

    public init(
        allowed: Bool,
        requiresConfirmation: Bool,
        requiresHumanAction: Bool,
        reason: String? = nil,
        provenanceWarning: String? = nil
    ) {
        self.allowed = allowed
        self.requiresConfirmation = requiresConfirmation
        self.requiresHumanAction = requiresHumanAction
        self.reason = reason
        self.provenanceWarning = provenanceWarning
    }
}

/// Formal policy gate governing internal self-inspection and self-healing tools.
/// Enforces internal-Ask exclusivity, Private/locked Space exclusion, read-only trust
/// mode, explicit confirmation (never bypassed by hands-free mode), and proposal binding.
public struct OhmSelfHealGate: Sendable, Equatable {
    // MARK: - Variables

    public var isInternalAsk: Bool = false
    public var isPrivateOrLockedSpace: Bool = false
    public var isReadOnlyMode: Bool = false
    public var isRepair: Bool = false
    public var tier: Int = 3
    public var hasValidProposal: Bool = false
    public var explicitUserApproved: Bool = false
    public var readUntrustedContent: Bool = false
    public var allowed: Bool = false

    // MARK: - Initializers

    public init() {}

    // gdp: law External clients never access self-heal: !isInternalAsk implies !allowed
    // gdp: law Private or locked spaces block self-heal: isPrivateOrLockedSpace implies !allowed
    // gdp: law Human-only and forbidden tiers never execute: (tier >= 2) implies !allowed
    // gdp: law Repair requires explicit confirmation: (isRepair && !explicitUserApproved) implies !allowed
    // gdp: law Repair requires valid bound proposal: (isRepair && !hasValidProposal) implies !allowed
    // gdp: law Read-only mode blocks repairs: (isRepair && isReadOnlyMode) implies !allowed

    // MARK: - Actions - Evaluating

    public mutating func evaluate(
        isInternalAsk: Bool,
        isPrivateOrLockedSpace: Bool,
        isReadOnlyMode: Bool,
        isRepair: Bool,
        tier: Int,
        hasValidProposal: Bool,
        explicitUserApproved: Bool,
        readUntrustedContent: Bool
    ) {
        self.isInternalAsk = isInternalAsk
        self.isPrivateOrLockedSpace = isPrivateOrLockedSpace
        self.isReadOnlyMode = isReadOnlyMode
        self.isRepair = isRepair
        self.tier = tier
        self.hasValidProposal = hasValidProposal
        self.explicitUserApproved = explicitUserApproved
        self.readUntrustedContent = readUntrustedContent

        if !isInternalAsk || isPrivateOrLockedSpace || tier >= 2 {
            self.allowed = false
            return
        }
        if isRepair {
            if isReadOnlyMode || !hasValidProposal || !explicitUserApproved {
                self.allowed = false
                return
            }
            self.allowed = true
            return
        }
        self.allowed = tier == 0
    }

    public static func decide(
        isInternalAsk: Bool,
        isPrivateOrLockedSpace: Bool,
        isReadOnlyMode: Bool,
        isRepair: Bool,
        tier: OhmSelfHealTier,
        hasValidProposal: Bool,
        explicitUserApproved: Bool,
        readUntrustedContent: Bool
    ) -> OhmSelfHealDecision {
        var gate = OhmSelfHealGate()
        gate.evaluate(
            isInternalAsk: isInternalAsk,
            isPrivateOrLockedSpace: isPrivateOrLockedSpace,
            isReadOnlyMode: isReadOnlyMode,
            isRepair: isRepair,
            tier: tier.rawValue,
            hasValidProposal: hasValidProposal,
            explicitUserApproved: explicitUserApproved,
            readUntrustedContent: readUntrustedContent
        )
        let warning: String? =
            readUntrustedContent
            ? "This turn read untrusted page content before proposing a browser change; confirm that this matches what you asked."
            : nil

        if !isInternalAsk {
            return OhmSelfHealDecision(
                allowed: false,
                requiresConfirmation: false,
                requiresHumanAction: false,
                reason: "Self-diagnosis and repair are only available inside Ohm Ask, not to external MCP clients."
            )
        }
        if isPrivateOrLockedSpace {
            return OhmSelfHealDecision(
                allowed: false,
                requiresConfirmation: false,
                requiresHumanAction: false,
                reason: "Ohm never inspects or modifies Private or locked Spaces."
            )
        }
        if tier == .forbidden {
            return OhmSelfHealDecision(
                allowed: false,
                requiresConfirmation: false,
                requiresHumanAction: false,
                reason: "This action is restricted and cannot be run by Ask."
            )
        }
        if tier == .humanOnly {
            return OhmSelfHealDecision(
                allowed: false,
                requiresConfirmation: false,
                requiresHumanAction: true,
                reason:
                    "This change affects security, sign-in, permissions, or sync conflicts and must be done directly in Settings.",
                provenanceWarning: warning
            )
        }
        if isRepair {
            if isReadOnlyMode {
                return OhmSelfHealDecision(
                    allowed: false,
                    requiresConfirmation: false,
                    requiresHumanAction: false,
                    reason:
                        "Ask is in Read-only mode. Diagnostics work, but applying repairs requires Ask mode or higher."
                )
            }
            if !hasValidProposal {
                return OhmSelfHealDecision(
                    allowed: false,
                    requiresConfirmation: false,
                    requiresHumanAction: false,
                    reason:
                        "Repair proposal is missing, expired, already used, or no longer matches the current page state. Run ohm_diagnose again."
                )
            }
            if !explicitUserApproved {
                return OhmSelfHealDecision(
                    allowed: false,
                    requiresConfirmation: true,
                    requiresHumanAction: false,
                    reason: "Confirm this repair on the approval card before Ohm applies it.",
                    provenanceWarning: warning
                )
            }
        }
        return OhmSelfHealDecision(
            allowed: gate.allowed,
            requiresConfirmation: false,
            requiresHumanAction: false,
            reason: nil,
            provenanceWarning: warning
        )
    }
}
