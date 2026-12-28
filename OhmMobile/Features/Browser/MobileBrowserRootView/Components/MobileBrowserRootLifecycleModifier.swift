import SwiftUI
import UIKit

/// Keeps the window's pages in step with what the core holds for them.
struct MobileBrowserRootLifecycleModifier: ViewModifier {
    let model: MobileBrowserRootModel

    @State private var projection: BrowserRuntimeSessionProjection
    /// Which tab belongs to which Space and profile. Page residency is what this
    /// drives, so it changes only when a tab is added, removed, or moved — not
    /// when one of them merely finishes a navigation.
    @State private var tabRuntimeAssignments: Set<BrowserTabRuntimeAssignment>

    init(model: MobileBrowserRootModel) {
        self.model = model
        _projection = State(initialValue: model.pages.runtimeProjection)
        _tabRuntimeAssignments = State(initialValue: model.pages.tabRuntimeAssignments)
    }

    func body(content: Content) -> some View {
        content
            .task { model.prepareBrowser() }
            .onChange(of: model.selection) {
                model.selectionChanged()
                guard model.hasPreparedBrowser, !model.presentation.isComposing, !model.presentation.promptWantsFocus
                else { return }
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            .onChange(of: model.selectedSpaceIsLocked, initial: true) { model.selectionChanged() }
            .onChange(of: model.browser.sessionRevision, initial: true) {
                model.browser.followSession()
                projection = model.pages.runtimeProjection
                tabRuntimeAssignments = model.pages.tabRuntimeAssignments
            }
            // Blocking holds for every Space alike, so the device's level
            // reaches the pages without any change to the session.
            .onChange(of: model.browser.core.state.contentBlockingPolicy) {
                projection = model.pages.runtimeProjection
            }
            .onChange(of: tabRuntimeAssignments, initial: true) { model.pages.reconcile() }
            .onChange(of: projection.tabIconState, initial: true) { model.reconcileTabIcons() }
            .modifier(MobileBrowserProtectionObservers(model: model, projection: projection))
    }
}

/// What the pages may do and show, apart so the compiler can follow it.
private struct MobileBrowserProtectionObservers: ViewModifier {
    let model: MobileBrowserRootModel
    let projection: BrowserRuntimeSessionProjection

    func body(content: Content) -> some View {
        content
            .onChange(of: projection.contentBlockingState, initial: true) { model.reconcileContentBlocking() }
            .onChange(of: model.browser.core.state.contentRuleLists) { model.reloadContentBlocking() }
            .onChange(of: model.browser.core.state.blockingSites) { model.reconcileContentBlocking() }
            .onChange(of: projection.credentialAccessState, initial: true) { model.reconcileCredentialAccess() }
            .onChange(of: model.lockedSpaceIDs, initial: true) { _, spaceIDs in model.relockProtectedSpaces(spaceIDs) }
    }
}
