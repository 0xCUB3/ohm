import Observation
import WebKit

/// One page owner's view of WebKit's built-in content blocking: the rules
/// WebKit's binding compiled for every page it builds, and which Spaces of the
/// owner's workspace changed their protection since the owner last applied it.
@MainActor
@Observable
final class BrowserContentBlockingController {
    // MARK: - Variables

    @ObservationIgnored private let rules: WebKitContentRules
    @ObservationIgnored private var reconciledState: BrowserContentBlockingSessionState?
    @ObservationIgnored private var reconcileGeneration: UInt64 = 0

    /// Why the rules could not be compiled, when they could not.
    var errorDescription: String? { rules.errorDescription }
    /// The compiled rules a Space that blocks content applies, once compiled.
    var balancedRuleLists: [WKContentRuleList]? { rules.balancedRuleLists }

    // MARK: - Initializers

    /// A view of `rules`, or of no rules where no WebKit binding compiles any.
    init(rules: WebKitContentRules?) {
        self.rules = rules ?? WebKitContentRules(provider: nil)
    }

    // MARK: - Actions - Rules

    func prepare() async {
        await rules.prepare()
    }

    func invalidateRuleLists() {
        rules.invalidate()
    }

    /// Prepares the rule lists the Spaces of `workspace` need under the
    /// device's `policy`, and answers what changed since the last
    /// reconciliation, or nil when a newer reconciliation superseded this one.
    func reconcile(
        in workspace: @autoclosure () -> WorkspaceModel?,
        policy: @autoclosure () -> ContentBlockingPolicy
    ) async -> BrowserContentBlockingUpdate? {
        reconcileGeneration &+= 1
        let turn = reconcileGeneration
        var state = BrowserContentBlockingSessionState(workspace: workspace(), policy: policy())
        if state.policiesBySpaceID.values.contains(where: \.blocksContent) {
            await prepare()
            guard reconcileGeneration == turn else { return nil }
            state = BrowserContentBlockingSessionState(workspace: workspace(), policy: policy())
        }
        let update = BrowserContentBlockingUpdate(state: state, previousState: reconciledState)
        reconciledState = state
        return update
    }

    func ruleLists(for policy: ContentBlockingPolicy) -> [WKContentRuleList] {
        rules.ruleLists(for: policy)
    }
}
