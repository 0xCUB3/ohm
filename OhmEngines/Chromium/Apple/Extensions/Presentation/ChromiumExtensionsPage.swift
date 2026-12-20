import SwiftUI

/// Site Controls' Extensions page: every extension that acts on the page,
/// which runs from its row and whose context menu holds the rest, then
/// Manage Extensions, and Install Extension on a Chrome Web Store page.
struct ChromiumExtensionsPage: View {
    let page: ChromiumNativePage
    /// The page's Space in the read model.
    let space: SpaceModel
    let url: URL?
    let dismiss: () -> Void
    private var store: ChromiumExtensionStore { ChromiumComposition.extensions }
    @Environment(BrowserExtensionSidePanelHost.self) private var sidePanel: BrowserExtensionSidePanelHost?

    var body: some View {
        let actions = store.actions(for: page)
        VStack(alignment: .leading, spacing: 12) {
            if !actions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("On this page")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                    VStack(spacing: 2) {
                        ForEach(actions) { action in
                            ChromiumExtensionsPageRow(
                                action: action,
                                perform: { anchor in run(action, anchor: anchor) },
                                togglePinned: { store.togglePin(action, space: space.identity) },
                                presentMenu: { anchor in presentMenu(action, anchor: anchor) })
                        }
                    }
                    .padding(4)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    }
                }
            }
            VStack(spacing: 2) {
                if store.mayChange(space.identity), let id = ChromiumNativePage.webStoreExtensionID(url) {
                    ChromiumExtensionsPageActionRow(title: "Install Extension…", symbol: "plus.app") {
                        afterDismiss { store.install(id, in: space.identity, anchor: page.surface) }
                    }
                }
                ChromiumExtensionsPageActionRow(
                    title: "Manage Extensions…",
                    symbol: "puzzlepiece.extension",
                    tint: .accentColor
                ) {
                    afterDismiss { ChromiumComposition.openExtensionSettings() }
                }
                .accessibilityIdentifier("site-control-manage-extensions")
            }
            .padding(4)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            }
        }
    }

    private func run(_ action: BrowserExtensionActionPresentation, anchor: BrowserExtensionPopupAnchor?) {
        let retained = anchor?.replacingSourceWindow(page.surface.window)
        afterDismiss { page.runExtension(action.id, anchor: retained) }
    }

    /// Site Controls stay open under the menu, and close only for an item
    /// that leads elsewhere.
    private func presentMenu(_ action: BrowserExtensionActionPresentation, anchor: BrowserExtensionPopupAnchor?) {
        store.presentMenu(
            action, space: space.identity, anchor: anchor,
            openSidePanel: BrowserExtensionSidePanelHost.opener(action, page: page, host: sidePanel),
            closeSource: dismiss)
    }

    private func afterDismiss(_ action: @escaping @MainActor () -> Void) {
        dismiss()
        Task { @MainActor in
            await Task.yield()
            action()
        }
    }
}

/// One extension as the Extensions page lists it: its artwork, name and
/// whether it is pinned, running from the row, with its pin and context menu.
private struct ChromiumExtensionsPageRow: View {
    private static let glyphSize: CGFloat = 18
    private static let rowHeight: CGFloat = 32
    private static let rowInset: CGFloat = 5

    let action: BrowserExtensionActionPresentation
    let perform: (BrowserExtensionPopupAnchor?) -> Void
    let togglePinned: () -> Void
    let presentMenu: (BrowserExtensionPopupAnchor?) -> Void

    @State private var popupAnchor: BrowserExtensionPopupAnchor?
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                perform(popupAnchor)
            } label: {
                HStack(spacing: 8) {
                    BrowserExtensionActionArtwork(action: action, glyphSize: Self.glyphSize)
                        .frame(width: Self.glyphSize + 4, height: Self.glyphSize + 4)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: action.displayName)
                            .font(.callout)
                            .lineLimit(1)
                        if action.isPinned {
                            Text("Pinned to the toolbar")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, Self.rowInset)
                .frame(minHeight: Self.rowHeight)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovering && action.isEnabled && !action.isLoading ? 0.08 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .disabled(!action.isEnabled || action.isLoading)
            .background { BrowserExtensionPopupAnchorReader(popupAnchor: $popupAnchor) }
            .overlay { BrowserExtensionContextMenuTrigger(presentMenu: presentMenu) }
            BrowserExtensionPinButton(isPinned: action.isPinned, action: togglePinned)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("extension-row-\(action.id)")
    }
}

private struct ChromiumExtensionsPageActionRow: View {
    let title: LocalizedStringKey
    let symbol: String
    var tint: Color?
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint ?? .primary)
                    .frame(width: 22)
                Text(title)
                    .font(.callout)
                    .foregroundStyle(tint ?? .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 30)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.08 : 0))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
