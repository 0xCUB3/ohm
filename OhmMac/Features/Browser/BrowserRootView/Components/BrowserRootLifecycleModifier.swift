import Foundation
import SwiftUI

struct BrowserRootLifecycleModifier: ViewModifier {
    let model: BrowserRootModel
    let persistSidebarWidth: @MainActor (Double) -> Void
    @Binding var storedSidebarWidth: Double

    init(
        model: BrowserRootModel,
        storedSidebarWidth: Binding<Double>,
        persistSidebarWidth: @escaping @MainActor (Double) -> Void = { _ in }
    ) {
        self.model = model
        self.persistSidebarWidth = persistSidebarWidth
        _storedSidebarWidth = storedSidebarWidth
    }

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
            .onChange(of: storedSidebarWidth) { _, width in
                persistSidebarWidth(width)
            }
    }
}

private struct BrowserRootSessionFollower: ViewModifier {
    let model: BrowserRootModel
    @State private var runtimeSessionProjection: BrowserRuntimeSessionProjection

    init(model: BrowserRootModel) {
        self.model = model
        _runtimeSessionProjection = State(initialValue: model.pages.runtimeProjection)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: model.browser.sessionRevision, initial: true) {
                model.browser.followSession()
                runtimeSessionProjection = model.pages.runtimeProjection
                model.reconcilePages()
            }
            .onChange(of: model.browser.core.state.contentBlockingPolicy) {
                runtimeSessionProjection = model.pages.runtimeProjection
            }
            .onChange(of: runtimeSessionProjection.tabIconState, initial: true) {
                model.reconcileTabIcons()
            }
            .onChange(of: runtimeSessionProjection.contentBlockingState, initial: true) {
                model.reconcileContentBlocking()
            }
            .onChange(of: model.browser.core.state.contentRuleLists) {
                model.reloadContentBlocking()
            }
            .onChange(of: model.browser.core.state.blockingSites) {
                model.reconcileContentBlocking()
            }
            .onChange(of: runtimeSessionProjection.credentialAccessState, initial: true) {
                model.reconcileCredentialAccess()
            }
    }
}
