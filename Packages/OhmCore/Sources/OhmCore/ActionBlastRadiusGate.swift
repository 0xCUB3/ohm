import Foundation

/// How much damage an agent action can do if it is wrong.
public enum ActionBlastRadiusTier: Int, Sendable, Codable, Equatable, Comparable {
    /// Navigate, read, filter, scroll, extract.
    case tier0ReadOnly = 0
    /// Fill a form, edit a draft, add to cart, type into a comment box.
    case tier1DraftMutation = 1
    /// Submit a payment, send an email or message, delete, OAuth grant, cross-origin credentialed write.
    case tier2Irreversible = 2

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// An action the agent wants to take in a page, before Ohm lets it run.
public struct ProposedBrowserAction: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, Equatable, CaseIterable {
        case read, navigate
        case fill, draft
        case submit, send, pay, delete, oauth, crossOriginWrite

        public var tier: ActionBlastRadiusTier {
            switch self {
            case .read, .navigate: .tier0ReadOnly
            case .fill, .draft: .tier1DraftMutation
            case .submit, .send, .pay, .delete, .oauth, .crossOriginWrite: .tier2Irreversible
            }
        }
    }

    public var kind: Kind
    public var origin: String
    public var targetSummary: String
    /// Field name to proposed value, shown on the Tier 1 dry-run diff card.
    public var fieldDiffs: [String: String]
    public var isUndoable: Bool

    public init(
        kind: Kind,
        origin: String,
        targetSummary: String,
        fieldDiffs: [String: String] = [:],
        isUndoable: Bool = false
    ) {
        self.kind = kind
        self.origin = origin
        self.targetSummary = targetSummary
        self.fieldDiffs = fieldDiffs
        self.isUndoable = isUndoable
    }

    public var tier: ActionBlastRadiusTier { kind.tier }
}

public enum BlastRadiusDisposition: Sendable, Codable, Equatable {
    case allowSilently
    /// Fill off-screen and show a 1-click diff card before commit.
    case stageForDryRunCommit(diffCount: Int)
    case requireExplicitApproval(reason: String)
    /// Refused outright by the scope/taint gate (tainted provenance or Private Space).
    case blockTainted(reason: String)

    public var isBlocked: Bool {
        if case .blockTainted = self { return true }
        return false
    }
}

public struct BlastRadiusDecision: Sendable, Codable, Equatable {
    public var tier: ActionBlastRadiusTier
    public var disposition: BlastRadiusDisposition
    public var provenanceWarning: String?

    public init(tier: ActionBlastRadiusTier, disposition: BlastRadiusDisposition, provenanceWarning: String? = nil) {
        self.tier = tier
        self.disposition = disposition
        self.provenanceWarning = provenanceWarning
    }
}

/// Dry-run/commit gate: classifies each proposed agent action by blast radius and decides whether it runs
/// silently, is staged as a diff, needs explicit approval, or is blocked by `ScopeTaintGate` state.
public enum ActionBlastRadiusGate {
    // gdp: law Private space blocks every agent action: taint.isPrivateSpace implies disposition is blockTainted
    // gdp: law Tainted credentialed run blocks irreversible or cross-origin writes: (readUntrusted && readCredentialed && tier >= 1 && (tier == 2 || sourceOrigin != action.origin)) implies disposition is blockTainted
    // gdp: law Draft mutations are staged for a dry-run diff: (tier == 1 && !blocked) implies disposition is stageForDryRunCommit(fieldDiffs.count)
    // gdp: law Irreversible actions never run silently: tier == 2 implies disposition is requireExplicitApproval or blockTainted
    // gdp: law Untainted reads run silently: (tier == 0 && !readUntrusted && !isPrivateSpace) implies disposition is allowSilently

    public static func evaluate(
        action: ProposedBrowserAction,
        taint: ScopeTaintGate,
        sourceOrigin: String
    ) -> BlastRadiusDecision {
        let tier = action.tier
        let target = displayOrigin(action.origin)
        let source = displayOrigin(sourceOrigin)
        let crossOrigin = normalizedOrigin(sourceOrigin) != normalizedOrigin(action.origin)
        let tainted = taint.readUntrusted && taint.readCredentialed

        if taint.isPrivateSpace {
            let reason = tier == .tier0ReadOnly
                ? "Blocked: agents can't read pages in a Private Space."
                : "Blocked: agents can't change anything in a Private Space (\(action.targetSummary) on \(target))."
            return BlastRadiusDecision(tier: tier, disposition: .blockTainted(reason: reason))
        }

        if tainted && tier >= .tier1DraftMutation && (tier == .tier2Irreversible || crossOrigin) {
            return BlastRadiusDecision(
                tier: tier,
                disposition: .blockTainted(
                    reason: "Blocked: untrusted content from \(source) cannot trigger a write on \(target)."
                ),
                provenanceWarning: "This run read untrusted content from \(source) while signed in, so writes it asks for are not trusted."
            )
        }

        let warning: String? = taint.readUntrusted
            ? "This run read untrusted content from \(source); check that \(action.targetSummary) is what you asked for."
            : nil

        switch tier {
        case .tier0ReadOnly:
            if tainted && crossOrigin && action.kind == .navigate {
                return BlastRadiusDecision(
                    tier: tier,
                    disposition: .requireExplicitApproval(
                        reason: "Untrusted content from \(source) wants to open \(target) while signed in."
                    ),
                    provenanceWarning: warning
                )
            }
            return BlastRadiusDecision(tier: tier, disposition: .allowSilently, provenanceWarning: warning)
        case .tier1DraftMutation:
            return BlastRadiusDecision(
                tier: tier,
                disposition: .stageForDryRunCommit(diffCount: action.fieldDiffs.count),
                provenanceWarning: warning
            )
        case .tier2Irreversible:
            let undo = action.isUndoable ? "" : " This can't be undone."
            return BlastRadiusDecision(
                tier: tier,
                disposition: .requireExplicitApproval(
                    reason: "\(verb(action.kind)) \(action.targetSummary) on \(target).\(undo)"
                ),
                provenanceWarning: warning
            )
        }
    }

    static func normalizedOrigin(_ origin: String) -> String {
        var value = origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private static func displayOrigin(_ origin: String) -> String {
        let value = normalizedOrigin(origin)
        return value.isEmpty ? "an unknown page" : value
    }

    private static func verb(_ kind: ProposedBrowserAction.Kind) -> String {
        switch kind {
        case .submit: "Submit"
        case .send: "Send"
        case .pay: "Pay for"
        case .delete: "Delete"
        case .oauth: "Grant access to"
        case .crossOriginWrite: "Write"
        case .read: "Read"
        case .navigate: "Open"
        case .fill: "Fill"
        case .draft: "Draft"
        }
    }
}
