import Foundation
import OhmCore
import OhmMemory

/// A browser task offered to the compiled-skill path before any model sees it.
public struct SkillTaskRequest: Sendable {
    public var pageURL: URL
    public var intent: String
    public var params: [String: String]
    /// Routing signals; `hasCompiledSkillMatch` is filled in by the executor, and the taint gate's Private Space /
    /// Keep on this Mac flags are OR-ed in so routing and gating never disagree.
    public var signals: CascadeTaskSignals
    public var taint: ScopeTaintGate
    /// Origin of the content that asked for this task; defaults to the page's own origin.
    public var sourceOrigin: String?

    public init(
        pageURL: URL, intent: String, params: [String: String] = [:], signals: CascadeTaskSignals = CascadeTaskSignals(),
        taint: ScopeTaintGate = ScopeTaintGate(), sourceOrigin: String? = nil
    ) {
        self.pageURL = pageURL
        self.intent = intent
        self.params = params
        self.signals = signals
        self.taint = taint
        self.sourceOrigin = sourceOrigin
    }
}

/// A compiled skill the gate held back for a dry-run diff card or explicit approval. Only `OhmSkillExecutor`
/// creates one, so a blocked run can never be committed.
public struct PendingSkillRun: Sendable, Equatable {
    public let skill: CompiledSiteSkill
    public let params: [String: String]
    public let decision: BlastRadiusDecision
    /// Field label to proposed value, for the diff card.
    public let fieldDiffs: [String: String]
    let signals: CascadeTaskSignals
}

public enum SkillExecutorOutcome: Sendable, Equatable {
    /// The compiled skill ran (0 LLM calls unless a broken step was healed).
    case completed(SkillExecutionReport)
    /// Nothing ran yet: show the diff card or approval prompt, then pass this to `commit`.
    case awaitingConfirmation(PendingSkillRun)
    /// Nothing ran: the blast-radius gate refused it.
    case blocked(BlastRadiusDecision)
    /// No compiled skill fits (or its replay failed): run the task on the routed tier. `failure` is the failed replay.
    case handOff(CascadeDecision, failure: SkillExecutionReport?)
}

/// Supplies the healer for a broken step on the tier the router picked; nil means no model may heal it.
public typealias SkillHealerProvider = @Sendable (CascadeDecision) -> SkillSelfHealer?

/// Tier 0 first: matches a compiled site skill, gates its mutations through `ActionBlastRadiusGate`, replays it
/// with `CompiledSkillRunner`, and otherwise hands the task to the tier `TieredCascadeRouter` picks.
public struct OhmSkillExecutor: Sendable {
    public let store: CompiledSkillStore
    public let router: TieredCascadeRouter
    public let healerProvider: SkillHealerProvider?

    public init(
        store: CompiledSkillStore, router: TieredCascadeRouter = TieredCascadeRouter(),
        healerProvider: SkillHealerProvider? = nil
    ) {
        self.store = store
        self.router = router
        self.healerProvider = healerProvider
    }

    public func run(_ request: SkillTaskRequest, driver: any SkillPageDriver) async -> SkillExecutorOutcome {
        var signals = request.signals
        signals.isPrivateSpace = signals.isPrivateSpace || request.taint.isPrivateSpace
        signals.keepOnThisMac = signals.keepOnThisMac || request.taint.keepOnThisMac
        let skill = await store.match(host: request.pageURL.host() ?? "", intent: request.intent)
        signals.hasCompiledSkillMatch = skill != nil

        let decision = router.route(signals)
        guard let skill, decision.tier == .tier0Deterministic else {
            return .handOff(decision, failure: nil)
        }

        let pageOrigin = Self.origin(of: request.pageURL)
        let (action, diffs) = Self.proposedAction(for: skill, params: request.params, origin: pageOrigin)
        let gate = ActionBlastRadiusGate.evaluate(
            action: action, taint: request.taint, sourceOrigin: request.sourceOrigin ?? pageOrigin)
        let pending = PendingSkillRun(
            skill: skill, params: request.params, decision: gate, fieldDiffs: diffs, signals: signals)
        switch gate.disposition {
        case .blockTainted: return .blocked(gate)
        case .stageForDryRunCommit, .requireExplicitApproval: return .awaitingConfirmation(pending)
        case .allowSilently: return await commit(pending, driver: driver)
        }
    }

    /// Replays a run the person confirmed, persists the result, and hands off to the router if the replay fails.
    public func commit(_ pending: PendingSkillRun, driver: any SkillPageDriver) async -> SkillExecutorOutcome {
        var healSignals = pending.signals
        healSignals.requiresSelfHeal = true
        let healDecision = router.route(healSignals)
        let healer = healDecision.tier == .tier0Deterministic ? nil : healerProvider?(healDecision)

        let report = await CompiledSkillRunner.execute(
            pending.skill, params: pending.params, driver: driver, healer: healer)
        guard report.succeeded else {
            var fallback = pending.signals
            fallback.hasCompiledSkillMatch = false
            fallback.priorTierConfidence = 0
            return .handOff(router.route(fallback), failure: report)
        }
        // Persistence is best-effort: a failed write must not undo a run that already happened in the page.
        let healed = !report.healedStepIndices.isEmpty
        if healed { try? await store.save(report.updatedSkill) }
        _ = try? await store.recordRunResult(id: report.updatedSkill.id, healed: false)
        return .completed(report)
    }

    // MARK: - Blast radius of a skill

    /// Whether an untainted, non-private run of `skill` on `origin` replays with no confirmation, the only
    /// skills Ask replays without asking anyone.
    public static func replaysSilently(_ skill: CompiledSiteSkill, origin: String) -> Bool {
        let (action, _) = proposedAction(for: skill, params: [:], origin: origin)
        var taint = ScopeTaintGate()
        taint.configure(attachedTabs: 1, isPrivate: false, keepOnThisMac: false)
        return ActionBlastRadiusGate.evaluate(action: action, taint: taint, sourceOrigin: origin).disposition
            == .allowSilently
    }

    private static let irreversibleClickWords: [(ProposedBrowserAction.Kind, Set<String>)] = [
        (.pay, ["pay", "buy", "purchase", "checkout", "order"]),
        (.delete, ["delete", "remove", "trash", "discard"]),
        (.send, ["send", "post", "publish", "reply", "share"]),
        (.oauth, ["authorize", "grant", "allow"]),
    ]
    private static let navigationalClickWords: Set<String> = [
        "search", "find", "go", "next", "prev", "previous", "filter", "sort", "more", "show", "view", "open",
        "expand", "collapse", "close", "tab", "page", "load",
    ]
    private static let navigationalFieldWords: Set<String> = ["search", "query", "find", "filter", "sort"]

    /// The skill's riskiest step as one action on the page's origin, plus the fields its fills would change.
    static func proposedAction(
        for skill: CompiledSiteSkill, params: [String: String], origin: String
    ) -> (ProposedBrowserAction, [String: String]) {
        var kind = ProposedBrowserAction.Kind.read
        var diffs: [String: String] = [:]
        for step in skill.steps {
            let words = Set(
                "\(step.fallbackName ?? "") \(step.primarySelector)".lowercased()
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            let stepKind: ProposedBrowserAction.Kind
            switch step.action {
            case .waitForSelector, .extractText, .readNetworkJSON:
                stepKind = .read
            case .fill, .select:
                if step.fallbackRole == "searchbox" || !words.isDisjoint(with: navigationalFieldWords) {
                    stepKind = .read
                } else {
                    stepKind = .fill
                    let template = step.valueTemplate ?? ""
                    diffs[step.fallbackName ?? step.primarySelector] =
                        (try? CompiledSkillTemplate.render(template, params: params)) ?? template
                }
            case .click:
                if let match = irreversibleClickWords.first(where: { !words.isDisjoint(with: $0.1) }) {
                    stepKind = match.0
                } else if !words.isDisjoint(with: navigationalClickWords) {
                    stepKind = .navigate
                } else {
                    stepKind = .submit  // an unrecognized click might commit something: never run it silently
                }
            }
            if stepKind.tier > kind.tier { kind = stepKind }
        }
        let action = ProposedBrowserAction(kind: kind, origin: origin, targetSummary: skill.name, fieldDiffs: diffs)
        return (action, diffs)
    }

    static func origin(of url: URL) -> String {
        guard let scheme = url.scheme, let host = url.host() else { return url.absoluteString }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }
}
