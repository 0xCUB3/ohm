import SwiftUI
import UIKit

/// Keeps the window's pages in step with what the core holds for them.
struct MobileBrowserRootLifecycleModifier: ViewModifier {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @State private var structureRevision = 0
    @State private var iconRevision = 0
    @State private var tabIcons: [UUID: BrowserTabIconSessionItem] = [:]

    // MARK: - Actions - Lifecycle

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
            .onChange(of: model.browser.sessionRevision, initial: true) { model.browser.followSession() }
            .onChange(of: structureRevision, initial: true) { followStructure() }
            .onChange(of: iconRevision, initial: true) { followTabIcons() }
            .modifier(MobileBrowserProtectionObservers(model: model))
    }

    private func followStructure() {
        model.pages.reconcile()
        withObservationTracking {
            BrowserPageReconciliation.observeStructureInputs(of: model.browser.workspaceModel, host: model.pages.host)
        } onChange: { [revision = $structureRevision] in
            MainActor.assumeIsolated { revision.wrappedValue &+= 1 }
        }
    }

    private func followTabIcons() {
        let nextIcons = withObservationTracking {
            BrowserPageReconciliation.residentTabIcons(
                in: model.browser.workspaceModel, host: model.pages.host, images: model.browser.core.state.favicons)
        } onChange: { [revision = $iconRevision] in
            MainActor.assumeIsolated { revision.wrappedValue &+= 1 }
        }
        if nextIcons != tabIcons {
            tabIcons = nextIcons
            model.reconcileTabIcons()
        }
    }
}

/// What the pages may do and show, apart so the compiler can follow it.
private struct MobileBrowserProtectionObservers: ViewModifier {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @State private var protectionRevision = 0
    @State private var contentBlockingState: BrowserContentBlockingSessionState?
    @State private var credentialAccessState: [UUID: Bool]?

    // MARK: - Actions - Lifecycle

    func body(content: Content) -> some View {
        content
            .onChange(of: protectionRevision, initial: true) { followProtection() }
            .onChange(of: model.browser.core.state.contentRuleLists) { model.reloadContentBlocking() }
            .onChange(of: model.browser.core.state.blockingSites) { model.reconcileContentBlocking() }
            .onChange(of: model.lockedSpaceIDs, initial: true) { _, spaceIDs in model.relockProtectedSpaces(spaceIDs) }
    }

    private func followProtection() {
        let (nextBlocking, nextCredentials) = withObservationTracking {
            let workspace = model.browser.workspaceModel
            let policy = model.browser.core.state.contentBlockingPolicy
            return (
                BrowserContentBlockingSessionState(workspace: workspace, policy: policy),
                BrowserRuntimeSessionProjection.credentialAccessState(in: workspace)
            )
        } onChange: { [revision = $protectionRevision] in
            MainActor.assumeIsolated { revision.wrappedValue &+= 1 }
        }
        if nextBlocking != contentBlockingState {
            contentBlockingState = nextBlocking
            model.reconcileContentBlocking()
        }
        if nextCredentials != credentialAccessState {
            credentialAccessState = nextCredentials
            model.reconcileCredentialAccess()
        }
    }
}
