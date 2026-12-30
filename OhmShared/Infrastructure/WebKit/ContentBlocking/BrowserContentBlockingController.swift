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
    /// reconciliation. What it answers is read once the rules are ready, so
    /// overlapping reconciliations all answer the latest, and a caller that
    /// waited for one can reload its page.
    func reconcile(
        in workspace: @autoclosure () -> WorkspaceModel?,
        policy: @autoclosure () -> ContentBlockingPolicy
    ) async -> BrowserContentBlockingUpdate {
        var state = BrowserContentBlockingSessionState(workspace: workspace(), policy: policy())
        if state.policiesBySpaceID.values.contains(where: \.blocksContent) {
            await prepare()
            state = BrowserContentBlockingSessionState(workspace: workspace(), policy: policy())
        }
        let update = BrowserContentBlockingUpdate(state: state, previousState: reconciledState)
        reconciledState = state
        return update
    }
}
