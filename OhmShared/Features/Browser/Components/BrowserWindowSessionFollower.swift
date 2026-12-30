import SwiftUI

/// Keeps a window's pages in step with what the core holds for them, on the Mac as on iPhone and iPad. What else a
/// page takes from its tab, each platform's own lifecycle follows.
struct BrowserWindowSessionFollower<Root: BrowserWindowRootModel>: ViewModifier {
    // MARK: - Variables

    let model: Root
    @State private var structureRevision = 0
    @State private var blocking: BrowserContentBlockingSessionState?

    // MARK: - Body

    func body(content: Content) -> some View {
        let state = model.browser.core.state
        content
            .onChange(of: model.browser.sessionRevision, initial: true) { model.browser.followSession() }
            .onChange(of: structureRevision, initial: true) { followStructure() }
            .onChange(of: state.contentBlockingPolicy) { updateBlocking() }
            .onChange(of: state.contentRuleLists) { model.reloadContentBlocking() }
            .onChange(of: state.blockingSites) { model.reconcileContentBlocking() }
    }

    // MARK: - Actions

    /// Follows structural membership, ownership, lock, and credential changes separately from resident tab titles and
    /// icons.
    private func followStructure() {
        model.pages.reconcile()
        updateBlocking()
        $structureRevision.advancing {
            _ = model.browser.core.state.spaceAccess
            BrowserPageReconciliation.observeStructureInputs(of: model.browser.workspaceModel, host: model.pages.host)
        }
    }

    private func updateBlocking() {
        let next = BrowserContentBlockingSessionState(
            workspace: model.browser.workspaceModel, policy: model.browser.core.state.contentBlockingPolicy)
        guard next != blocking else { return }
        blocking = next
        model.reconcileContentBlocking()
    }
}

extension Binding<Int> {
    /// What `read` gives. The revision goes up once anything it read changes.
    @MainActor
    @discardableResult
    func advancing<Reading>(_ read: () -> Reading) -> Reading {
        withObservationTracking(read) {
            MainActor.assumeIsolated { wrappedValue &+= 1 }
        }
    }
}
