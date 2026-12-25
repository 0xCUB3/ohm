import Foundation
import SwiftUI

struct BrowserRootLifecycleModifier: ViewModifier {
    // MARK: - Variables

    let model: BrowserRootModel

    // MARK: - Actions - Lifecycle

    func body(content: Content) -> some View {
        content
            .task {
                await model.prepareBrowser()
            }
            .onChange(of: model.isWindowFocused, initial: true) { _, isFocused in
                model.hostWindowFocusChanged(isFocused)
            }
            .onChange(of: model.selectionSnapshot) { previous, current in
                if previous.spaceID != current.spaceID {
                    model.synchronizeAfterSpaceChange()
                } else if previous.tabID != current.tabID {
                    model.synchronizeAfterSelectionChange()
                }
            }
            .onChange(of: model.selectedSpaceIsLocked) { _, _ in
                model.synchronizeAfterLockChange()
            }
            .onChange(of: model.browser.shownTab?.url) { model.synchronizePageMetadata() }
            .onChange(of: model.pages.activePage?.live.displayURL) { model.synchronizePageMetadata() }
            .onChange(of: model.pages.peekPage?.live.displayURL) { model.synchronizePageMetadata() }
            .modifier(BrowserRootSessionFollower(model: model))
    }
}

private struct BrowserRootSessionFollower: ViewModifier {
    // MARK: - Variables

    let model: BrowserRootModel
    @State private var runtimeRevision = 0
    @State private var blocking: BrowserContentBlockingSessionState?

    // MARK: - Actions - Lifecycle

    func body(content: Content) -> some View {
        content
            .onChange(of: model.browser.sessionRevision, initial: true) { model.browser.followSession() }
            .onChange(of: runtimeRevision, initial: true) { followRuntime() }
            .onChange(of: model.browser.core.state.contentBlockingPolicy) { updateBlocking() }
            .onChange(of: model.browser.core.state.contentRuleLists) { model.reloadContentBlocking() }
            .onChange(of: model.browser.core.state.blockingSites) { model.reconcileContentBlocking() }
    }

    /// Follow one batch of relevant changes at a time. Selection has its own
    /// observer and a timestamp alone changes no resident page's context.
    private func followRuntime() {
        model.reconcilePages()
        updateBlocking()
        withObservationTracking {
            let state = model.browser.core.state
            _ = state.spaceAccess
            BrowserPageReconciliation.observeInputs(
                of: model.browser.workspaceModel, host: model.pages.host, images: state.favicons)
        } onChange: { [revision = $runtimeRevision] in
            MainActor.assumeIsolated { revision.wrappedValue &+= 1 }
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
