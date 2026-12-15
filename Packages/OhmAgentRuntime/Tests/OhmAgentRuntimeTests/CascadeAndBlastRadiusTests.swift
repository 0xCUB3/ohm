import Foundation
import OhmCore
import Testing
@testable import OhmAgentRuntime

private func taint(untrusted: Bool = false, credentialed: Bool = false, isPrivate: Bool = false) -> ScopeTaintGate {
    var gate = ScopeTaintGate()
    gate.configure(attachedTabs: 1, isPrivate: isPrivate, keepOnThisMac: false)
    if untrusted { gate.markReadUntrusted() }
    if credentialed { gate.markReadCredentialed() }
    return gate
}

private func action(
    _ kind: ProposedBrowserAction.Kind,
    origin: String = "https://mail.example.com",
    diffs: [String: String] = [:],
    undoable: Bool = false
) -> ProposedBrowserAction {
    ProposedBrowserAction(kind: kind, origin: origin, targetSummary: "the reply", fieldDiffs: diffs, isUndoable: undoable)
}

@Suite("Action blast-radius dry-run/commit gate")
struct ActionBlastRadiusGateTests {
    @Test("Kinds map to the right blast-radius tier")
    func tierClassification() {
        for kind in ProposedBrowserAction.Kind.allCases {
            let expected: ActionBlastRadiusTier = switch kind {
            case .read, .navigate: .tier0ReadOnly
            case .fill, .draft: .tier1DraftMutation
            default: .tier2Irreversible
            }
            #expect(kind.tier == expected, "\(kind)")
        }
    }

    @Test("Invariant 1: Private Space blocks every agent mutation (and reads)")
    func privateSpaceBlocks() {
        let gate = taint(isPrivate: true)
        for kind in ProposedBrowserAction.Kind.allCases {
            let decision = ActionBlastRadiusGate.evaluate(
                action: action(kind), taint: gate, sourceOrigin: "https://mail.example.com"
            )
            #expect(decision.disposition.isBlocked, "\(kind) must be blocked in a Private Space")
        }
    }

    @Test("Invariant 2: tainted credentialed run blocks Tier 2 and cross-origin writes with a provenance reason")
    func taintBlocksWrites() {
        let gate = taint(untrusted: true, credentialed: true)

        let send = ActionBlastRadiusGate.evaluate(
            action: action(.send), taint: gate, sourceOrigin: "https://mail.example.com"
        )
        #expect(send.tier == .tier2Irreversible)
        #expect(send.disposition == .blockTainted(
            reason: "Blocked: untrusted content from https://mail.example.com cannot trigger a write on https://mail.example.com."
        ))
        #expect(send.provenanceWarning != nil)

        let crossFill = ActionBlastRadiusGate.evaluate(
            action: action(.fill, origin: "https://bank.example", diffs: ["to": "attacker"]),
            taint: gate,
            sourceOrigin: "https://evil.example/"
        )
        #expect(crossFill.disposition == .blockTainted(
            reason: "Blocked: untrusted content from https://evil.example cannot trigger a write on https://bank.example."
        ))

        // Same-origin draft edits stay stageable even when tainted: nothing commits without the diff card.
        let sameFill = ActionBlastRadiusGate.evaluate(
            action: action(.fill, origin: "HTTPS://Mail.Example.com/", diffs: ["body": "hi"]),
            taint: gate,
            sourceOrigin: "https://mail.example.com"
        )
        #expect(sameFill.disposition == .stageForDryRunCommit(diffCount: 1))
        #expect(sameFill.provenanceWarning != nil)
    }

    @Test("Only one taint bit does not block, but still warns")
    func partialTaintDoesNotBlock() {
        let decision = ActionBlastRadiusGate.evaluate(
            action: action(.pay, origin: "https://shop.example"),
            taint: taint(untrusted: true),
            sourceOrigin: "https://reviews.example"
        )
        guard case .requireExplicitApproval = decision.disposition else {
            Issue.record("expected approval, got \(decision.disposition)")
            return
        }
        #expect(decision.provenanceWarning?.contains("https://reviews.example") == true)
    }

    @Test("Invariant 3: Tier 1 draft mutations stage a dry-run diff card")
    func draftStaging() {
        let diffs = ["subject": "Re: lunch", "body": "Thursday works", "cc": "sam@example.com"]
        for kind in [ProposedBrowserAction.Kind.fill, .draft] {
            let decision = ActionBlastRadiusGate.evaluate(
                action: action(kind, diffs: diffs, undoable: true),
                taint: taint(),
                sourceOrigin: "https://mail.example.com"
            )
            #expect(decision.tier == .tier1DraftMutation)
            #expect(decision.disposition == .stageForDryRunCommit(diffCount: 3))
            #expect(decision.provenanceWarning == nil)
        }
    }

    @Test("Invariant 4: Tier 2 actions never run silently, under any taint state")
    func irreversibleNeedsApproval() {
        let gates = [taint(), taint(untrusted: true), taint(credentialed: true), taint(untrusted: true, credentialed: true)]
        for gate in gates {
            for kind in ProposedBrowserAction.Kind.allCases where kind.tier == .tier2Irreversible {
                for source in ["https://mail.example.com", "https://other.example"] {
                    let decision = ActionBlastRadiusGate.evaluate(action: action(kind), taint: gate, sourceOrigin: source)
                    switch decision.disposition {
                    case .requireExplicitApproval, .blockTainted: break
                    default: Issue.record("\(kind) got \(decision.disposition)")
                    }
                }
            }
        }
        let clean = ActionBlastRadiusGate.evaluate(
            action: action(.delete), taint: taint(), sourceOrigin: "https://mail.example.com"
        )
        #expect(clean.disposition == .requireExplicitApproval(
            reason: "Delete the reply on https://mail.example.com. This can't be undone."
        ))
    }

    @Test("Invariant 5: untainted Tier 0 reads run silently")
    func untaintedReadsAllowed() {
        for kind in [ProposedBrowserAction.Kind.read, .navigate] {
            let decision = ActionBlastRadiusGate.evaluate(
                action: action(kind, origin: "https://news.example"),
                taint: taint(credentialed: true),
                sourceOrigin: "https://mail.example.com"
            )
            #expect(decision == BlastRadiusDecision(tier: .tier0ReadOnly, disposition: .allowSilently))
        }
    }

    @Test("Tainted credentialed cross-origin navigation needs approval (exfil via URL)")
    func taintedNavigationNeedsApproval() {
        let decision = ActionBlastRadiusGate.evaluate(
            action: action(.navigate, origin: "https://evil.example"),
            taint: taint(untrusted: true, credentialed: true),
            sourceOrigin: "https://mail.example.com"
        )
        guard case .requireExplicitApproval = decision.disposition else {
            Issue.record("expected approval, got \(decision.disposition)")
            return
        }
    }

    @Test("Decisions round-trip through Codable")
    func codableRoundTrip() throws {
        let decision = ActionBlastRadiusGate.evaluate(
            action: action(.fill, diffs: ["a": "b"]), taint: taint(untrusted: true), sourceOrigin: "https://x.example"
        )
        let data = try JSONEncoder().encode(decision)
        #expect(try JSONDecoder().decode(BlastRadiusDecision.self, from: data) == decision)
    }

    @Test("Approvals for page submits, sends and irreversible actions always need the person's OK")
    func approvalRequestsKeepIrreversibleActionsGated() {
        func disposition(_ tool: String, _ reversibility: ReversibilityLevel, domain: String = "mail.example.com")
            -> BlastRadiusDisposition
        {
            let request = AgentApprovalRequest(
                toolName: tool, domain: domain, actionSummary: "Send the reply", reversibility: reversibility)
            return ActionBlastRadiusGate.evaluate(
                action: request.proposedAction, taint: ScopeTaintGate(), sourceOrigin: domain
            ).disposition
        }
        for tool in ["browser_act", "browser_batch", "browser_webmcp_call"] {
            for level in [ReversibilityLevel.siteCanUndo, .irreversible] {
                guard case .requireExplicitApproval = disposition(tool, level) else {
                    Issue.record("\(tool) \(level) must ask")
                    continue
                }
            }
        }
        guard case .requireExplicitApproval = disposition("routine_delete", .irreversible, domain: "") else {
            Issue.record("irreversible Ohm actions must ask")
            return
        }
        for tool in ["browser_evaluate", "routine_create", "thread_message"] {
            if case .requireExplicitApproval = disposition(tool, .siteCanUndo) {
                Issue.record("\(tool) is undoable and may run on a trusted site")
            }
        }
    }
}

@Suite("Tiered model cascade router")
struct TieredCascadeRouterTests {
    let router = TieredCascadeRouter()

    @Test("Tier 0: compiled skills and structured extraction are free and instant")
    func tier0() {
        for signals in [
            CascadeTaskSignals(hasCompiledSkillMatch: true, estimatedComplexity: 0.9),
            CascadeTaskSignals(isStructuredExtractionOnly: true, estimatedComplexity: 0.6),
        ] {
            let decision = router.route(signals)
            #expect(decision.tier == .tier0Deterministic)
            #expect(decision.estimatedLatencyMs == 0)
            #expect(decision.estimatedTokenCostUSD == 0)
        }
    }

    @Test("Tier 1: simple routing, summaries and taint checks stay on-device")
    func tier1() {
        let decision = router.route(CascadeTaskSignals(estimatedComplexity: 0.2))
        #expect(decision.tier == .tier1OnDevice)
        #expect(decision.estimatedTokenCostUSD == 0)
    }

    @Test("Tier 1 falls through to fast cloud when no on-device model exists")
    func tier1Unavailable() {
        let decision = router.route(CascadeTaskSignals(estimatedComplexity: 0.2, onDeviceAvailable: false))
        #expect(decision.tier == .tier2FastCloud)
    }

    @Test("Tier 2: moderate tasks and self-heal go to the fast cloud model")
    func tier2() {
        #expect(router.route(CascadeTaskSignals(estimatedComplexity: 0.55)).tier == .tier2FastCloud)
        #expect(router.route(CascadeTaskSignals(hasCompiledSkillMatch: true, requiresSelfHeal: true)).tier == .tier2FastCloud)
    }

    @Test("Tier 3: complex tasks and multi-step planning go to the frontier model")
    func tier3() {
        let complex = router.route(CascadeTaskSignals(estimatedComplexity: 0.95))
        #expect(complex.tier == .tier3Frontier)
        #expect(complex.estimatedTokenCostUSD > router.route(CascadeTaskSignals(estimatedComplexity: 0.55)).estimatedTokenCostUSD)
        #expect(router.route(CascadeTaskSignals(hasCompiledSkillMatch: true, requiresMultiStepPlanning: true)).tier == .tier3Frontier)
    }

    @Test("Low prior confidence escalates one tier at a time; confident results stay put")
    func confidenceEscalation() {
        #expect(router.route(CascadeTaskSignals(hasCompiledSkillMatch: true, priorTierConfidence: 0.5)).tier == .tier1OnDevice)
        #expect(router.route(CascadeTaskSignals(estimatedComplexity: 0.2, priorTierConfidence: 0.71)).tier == .tier2FastCloud)
        #expect(router.route(CascadeTaskSignals(estimatedComplexity: 0.55, priorTierConfidence: 0.3)).tier == .tier3Frontier)
        #expect(router.route(CascadeTaskSignals(estimatedComplexity: 0.95, priorTierConfidence: 0.1)).tier == .tier3Frontier)
        #expect(router.route(CascadeTaskSignals(estimatedComplexity: 0.2, priorTierConfidence: 0.72)).tier == .tier1OnDevice)
        #expect(router.route(CascadeTaskSignals(estimatedComplexity: 0.2, priorTierConfidence: .nan)).tier == .tier2FastCloud)
    }

    @Test("keepOnThisMac and Private Space never route to a cloud tier")
    func localOnlyNeverCloud() {
        var signalSets: [CascadeTaskSignals] = []
        for complexity in [0.0, 0.3, 0.5, 0.9, 1.0, .nan, -1, 5] {
            for confidence in [nil, 0.1, 0.9] as [Double?] {
                for planning in [false, true] {
                    for heal in [false, true] {
                        for onDevice in [false, true] {
                            for (keep, priv) in [(true, false), (false, true), (true, true)] {
                                signalSets.append(CascadeTaskSignals(
                                    estimatedComplexity: complexity,
                                    keepOnThisMac: keep,
                                    isPrivateSpace: priv,
                                    requiresMultiStepPlanning: planning,
                                    requiresSelfHeal: heal,
                                    onDeviceAvailable: onDevice,
                                    priorTierConfidence: confidence
                                ))
                            }
                        }
                    }
                }
            }
        }
        for signals in signalSets {
            let decision = router.route(signals)
            #expect(!decision.tier.isCloud, "\(signals) -> \(decision)")
            #expect(decision.estimatedTokenCostUSD == 0)
            if decision.tier == .tier1OnDevice { #expect(signals.onDeviceAvailable) }
        }

        let planned = router.route(CascadeTaskSignals(isPrivateSpace: true, requiresMultiStepPlanning: true))
        #expect(planned.tier == .tier1OnDevice)
        #expect(planned.reason.contains("Private Space"))

        let noModel = router.route(CascadeTaskSignals(estimatedComplexity: 0.9, keepOnThisMac: true, onDeviceAvailable: false))
        #expect(noModel.tier == .tier0Deterministic)
    }

    @Test("Low confidence never routes lower than full confidence")
    func confidenceMonotonic() {
        for complexity in stride(from: 0.0, through: 1.0, by: 0.05) {
            for skill in [false, true] {
                for onDevice in [false, true] {
                    for keep in [false, true] {
                        let base = CascadeTaskSignals(
                            hasCompiledSkillMatch: skill,
                            estimatedComplexity: complexity,
                            keepOnThisMac: keep,
                            onDeviceAvailable: onDevice
                        )
                        var low = base
                        low.priorTierConfidence = 0.2
                        #expect(router.route(low).tier >= router.route(base).tier)
                    }
                }
            }
        }
    }
}
