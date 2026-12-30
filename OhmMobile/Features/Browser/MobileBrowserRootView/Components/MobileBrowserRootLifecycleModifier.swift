import SwiftUI
import UIKit

/// Keeps the window's pages in step with what the core holds for them.
struct MobileBrowserRootLifecycleModifier: ViewModifier {
    // MARK: - Variables

    let model: MobileBrowserRootModel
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
            .modifier(BrowserWindowSessionFollower(model: model))
            .onChange(of: iconRevision, initial: true) { followTabIcons() }
            .modifier(MobileBrowserProtectionFollower(model: model))
    }

    private func followTabIcons() {
        let nextIcons = $iconRevision.advancing {
            BrowserPageReconciliation.residentTabIcons(
                in: model.browser.workspaceModel, host: model.pages.host, images: model.browser.core.state.favicons)
        }
        if nextIcons != tabIcons {
            tabIcons = nextIcons
            model.reconcileTabIcons()
        }
    }
}

/// Which Spaces' pages may fill in passwords, and which Spaces locked.
private struct MobileBrowserProtectionFollower: ViewModifier {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @State private var revision = 0
    @State private var credentialAccess: [UUID: Bool]?

    // MARK: - Actions - Lifecycle

    func body(content: Content) -> some View {
        content
            .onChange(of: revision, initial: true) { followCredentialAccess() }
            .onChange(of: model.lockedSpaceIDs, initial: true) { _, spaceIDs in model.relockProtectedSpaces(spaceIDs) }
    }

    private func followCredentialAccess() {
        let next = $revision.advancing {
            BrowserRuntimeSessionProjection.credentialAccessState(in: model.browser.workspaceModel)
        }
        guard next != credentialAccess else { return }
        credentialAccess = next
        model.reconcileCredentialAccess()
    }
}
