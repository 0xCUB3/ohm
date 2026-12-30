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
            .modifier(BrowserWindowSessionFollower(model: model))
            .modifier(BrowserRootMetadataFollower(model: model))
    }
}

/// Refreshes the navigation context of the resident tabs whose titles, icons or saved addresses change.
private struct BrowserRootMetadataFollower: ViewModifier {
    // MARK: - Variables

    let model: BrowserRootModel
    @State private var revision = 0
    @State private var lastMetadata: [UUID: BrowserPageReconciliation.ResidentMetadata] = [:]

    // MARK: - Actions - Lifecycle

    func body(content: Content) -> some View {
        content.onChange(of: revision, initial: true) { followMetadata() }
    }

    private func followMetadata() {
        let workspace = model.browser.workspaceModel
        let images = model.browser.core.state.favicons
        let nextMetadata = $revision.advancing {
            BrowserPageReconciliation.residentMetadata(in: workspace, host: model.pages.host, images: images)
        }
        if revision > 0 {
            for (tabID, metadata) in nextMetadata where lastMetadata[tabID] != metadata {
                guard let runtime = model.pages.host.runtimes[tabID],
                    let tab = workspace?.spaces.model(runtime.page.spaceID)?.shownTab(tabID)
                else { continue }
                runtime.page.updateNavigationContext(tab: BrowserPageTab(tab, images: images))
            }
        }
        lastMetadata = nextMetadata
    }
}
