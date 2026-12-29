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
        case submit, send, pay, delete, oauth, crossOriginWrite, download, command

        public var tier: ActionBlastRadiusTier {
            switch self {
            case .read, .navigate: .tier0ReadOnly
            case .fill, .draft: .tier1DraftMutation
            case .submit, .send, .pay, .delete, .oauth, .crossOriginWrite, .download, .command: .tier2Irreversible
            }
        }
    }

    public var kind: Kind
    public var origin: String
    public var targetSummary: String
    /// Field name to proposed value, shown on the Tier 1 dry-run diff card.
    public var fieldDiffs: [String: String]
    public var isUndoable: Bool
    /// The site another signed-in page belongs to, when the action carries text from it here.
    public var signedInTextSource: String?
    /// The permission mode doesn't cover the action, such as a saved sign-in while only the chat's folder is in Full
    /// Access.
    public var needsOwnYes: Bool

    public init(
        kind: Kind,
        origin: String,
        targetSummary: String,
        fieldDiffs: [String: String] = [:],
        isUndoable: Bool = false,
        signedInTextSource: String? = nil,
        needsOwnYes: Bool = false
    ) {
        self.kind = kind
        self.origin = origin
        self.targetSummary = targetSummary
        self.fieldDiffs = fieldDiffs
        self.isUndoable = isUndoable
        self.signedInTextSource = signedInTextSource
        self.needsOwnYes = needsOwnYes
    }

    public var tier: ActionBlastRadiusTier { kind.tier }
}

public enum BlastRadiusDisposition: Sendable, Codable, Equatable {
    case allowSilently
    /// Fill off-screen and show a 1-click diff card before commit.
    case stageForDryRunCommit(diffCount: Int)
    case requireExplicitApproval(reason: String)
    /// Refused outright, as in a Private Space or in Read only.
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

/// What the person lets agents do on their own. Only the person's settings make one; nothing an agent or a page says
/// changes it.
public struct AgentPermissions: Sendable, Equatable {
    public let mode: TrustDialMode

    public init(mode: TrustDialMode) {
        self.mode = mode
    }

    public var hasFullAccess: Bool { mode == .handsFree }

    /// Decision for a harness approval request escalated from a folder-bound chat:
    /// Full Access approves, Read only denies, and Auto returns `nil` so the host prompts the person.
    public var escalatedFolderApprovalDecision: Bool? {
        switch mode {
        case .handsFree: true
        case .look: false
        case .ask: nil
        }
    }

    /// What an agent's own tools may do in the folder of its chat, when it has one.
    public func folder(_ hasFolder: Bool, isPrivateSpace: Bool) -> AgentFolderGate {
        var gate = AgentFolderGate()
        gate.propose(isPrivateSpace: isPrivateSpace, hasFolder: hasFolder, isReadOnly: mode == .look)
        return gate
    }
}

/// Weighs each proposed agent action by blast radius and decides whether it runs silently, is staged as a diff, needs
/// the person, or is refused. `AgentActionGate` holds the proven rule; this adds the tiers and the words.
public enum ActionBlastRadiusGate {
    public static func evaluate(
        action: ProposedBrowserAction,
        taint: ScopeTaintGate,
        sourceOrigin: String,
        permissions: AgentPermissions
    ) -> BlastRadiusDecision {
        let tier = action.tier
        let target = displayOrigin(action.origin)
        let source = displayOrigin(sourceOrigin)
        var gate = AgentActionGate()
        gate.propose(
            isPrivateSpace: taint.isPrivateSpace, isReadOnly: permissions.mode == .look,
            hasFullAccess: permissions.hasFullAccess, isPayment: action.kind == .pay,
            carriesSignedInText: action.signedInTextSource != nil,
            needsOwnYes: action.needsOwnYes, changesSomething: tier == .tier2Irreversible)

        if taint.isPrivateSpace {
            let reason =
                tier == .tier0ReadOnly
                ? "Blocked: agents can't read pages in a Private Space."
                : "Blocked: agents can't change anything in a Private Space (\(action.targetSummary) on \(target))."
            return BlastRadiusDecision(tier: tier, disposition: .blockTainted(reason: reason))
        }

        let warning: String? =
            taint.readUntrusted
            ? "This run read untrusted content from \(source); check that \(action.targetSummary) is what you asked for."
            : nil
        func decision(_ disposition: BlastRadiusDisposition) -> BlastRadiusDecision {
            BlastRadiusDecision(tier: tier, disposition: disposition, provenanceWarning: warning)
        }

        if gate.waitsForPerson {
            if let origin = action.signedInTextSource {
                return decision(
                    .requireExplicitApproval(
                        reason:
                            "This would send text from your signed-in page on \(displayOrigin(origin)) to \(target)."))
            }
            if action.kind == .pay {
                return decision(.requireExplicitApproval(reason: "This is a payment. It may not be refundable."))
            }
            let undo = action.isUndoable ? "" : " This can't be undone."
            return decision(
                .requireExplicitApproval(reason: "\(verb(action.kind)) \(action.targetSummary) on \(target).\(undo)"))
        }
        guard gate.runs else {
            return decision(.blockTainted(reason: "Read only never clicks, types or changes anything."))
        }
        if tier == .tier1DraftMutation, !permissions.hasFullAccess {
            return decision(.stageForDryRunCommit(diffCount: action.fieldDiffs.count))
        }
        return decision(.allowSilently)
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
        case .download: "Download"
        case .command: "Run"
        }
    }
}
