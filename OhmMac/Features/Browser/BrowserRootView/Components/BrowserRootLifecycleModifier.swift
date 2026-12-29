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
    @State private var structureRevision = 0
    @State private var metadataRevision = 0
    @State private var lastMetadata: [UUID: BrowserPageReconciliation.ResidentMetadata] = [:]
    @State private var blocking: BrowserContentBlockingSessionState?

    // MARK: - Actions - Lifecycle

    func body(content: Content) -> some View {
        content
            .onChange(of: model.browser.sessionRevision, initial: true) { model.browser.followSession() }
            .onChange(of: structureRevision, initial: true) { followStructure() }
            .onChange(of: metadataRevision, initial: true) { followMetadata() }
            .onChange(of: model.browser.core.state.contentBlockingPolicy) { updateBlocking() }
            .onChange(of: model.browser.core.state.contentRuleLists) { model.reloadContentBlocking() }
            .onChange(of: model.browser.core.state.blockingSites) { model.reconcileContentBlocking() }
    }

    /// Follow structural membership, ownership, lock, and credential changes
    /// separately from resident tab titles and icons.
    private func followStructure() {
        model.reconcilePages()
        updateBlocking()
        withObservationTracking {
            let state = model.browser.core.state
            _ = state.spaceAccess
            BrowserPageReconciliation.observeStructureInputs(of: model.browser.workspaceModel, host: model.pages.host)
        } onChange: { [revision = $structureRevision] in
            MainActor.assumeIsolated { revision.wrappedValue &+= 1 }
        }
    }

    /// Refresh navigation context only for resident tabs whose metadata changed.
    private func followMetadata() {
        let workspace = model.browser.workspaceModel
        let images = model.browser.core.state.favicons
        let nextMetadata = withObservationTracking {
            BrowserPageReconciliation.residentMetadata(in: workspace, host: model.pages.host, images: images)
        } onChange: { [revision = $metadataRevision] in
            MainActor.assumeIsolated { revision.wrappedValue &+= 1 }
        }
        if metadataRevision > 0 {
            for (tabID, metadata) in nextMetadata where lastMetadata[tabID] != metadata {
                guard let runtime = model.pages.host.runtimes[tabID],
                    let tab = workspace?.spaces.model(runtime.page.spaceID)?.shownTab(tabID)
                else { continue }
                runtime.page.updateNavigationContext(tab: BrowserPageTab(tab, images: images))
            }
        }
        lastMetadata = nextMetadata
    }

    private func updateBlocking() {
        let next = BrowserContentBlockingSessionState(
            workspace: model.browser.workspaceModel, policy: model.browser.core.state.contentBlockingPolicy)
        guard next != blocking else { return }
        blocking = next
        model.reconcileContentBlocking()
    }
}
