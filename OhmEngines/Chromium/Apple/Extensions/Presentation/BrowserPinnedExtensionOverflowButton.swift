import SwiftUI

/// The pinned extension actions that do not fit a Quick Window's toolbar,
/// behind one button that drops them down as the same buttons in a column.
struct BrowserPinnedExtensionOverflowButton: View {
    // MARK: - Static Variables

    private static let spacing: CGFloat = 2

    // MARK: - Variables

    let actions: [BrowserExtensionActionPresentation]
    let prepare: (BrowserExtensionActionPresentation) -> Void
    /// Moves a chosen action out to the toolbar to run there, answering
    /// whether it could.
    let choose: (BrowserExtensionActionPresentation) -> Bool
    let perform: (BrowserExtensionActionPresentation, BrowserExtensionPopupAnchor?) -> Void
    /// Shows an action's menu, as its button in the toolbar does.
    var presentMenu: (BrowserExtensionActionPresentation, BrowserExtensionPopupAnchor?) -> Void = { _, _ in }

    @Environment(\.colorScheme) private var colorScheme
    @State private var isPresented = false
    @State private var isHovering = false
    @State private var popupAnchor: BrowserExtensionPopupAnchor?

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "chevron.forward.2")
                .frame(width: 24, height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovering ? 0.08 : 0))
                }
                .contentShape(.rect)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .background { BrowserExtensionPopupAnchorReader(popupAnchor: $popupAnchor) }
        .accessibilityLabel("More Pinned Extensions")
        .help("More Pinned Extensions")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            overflowContent
                .orbitPopoverSurface(colorScheme: colorScheme)
        }
    }

    private var overflowContent: some View {
        let buttons = actions.map { action in
            (
                id: action.id,
                view: BrowserPinnedExtensionActionButton(
                    action: action,
                    perform: { _ in run(action) },
                    prepare: { prepare(action) },
                    presentMenu: { _ in showMenu(of: action) }
                )
            )
        }
        return VStack(spacing: Self.spacing) {
            ForEach(buttons, id: \.id) { @Sendable button in
                button.view
            }
        }
        .padding(6)
    }

    // MARK: - Actions - Extensions

    /// Closes the overflow and runs `action` from the toolbar, or from this
    /// button when the toolbar has no place for it: a popup anchored inside
    /// the overflow would close with it.
    private func run(_ action: BrowserExtensionActionPresentation) {
        isPresented = false
        guard !choose(action) else { return }
        let anchor = popupAnchor
        DispatchQueue.main.async { perform(action, anchor) }
    }

    /// Closes the overflow and shows `action`'s menu from this button, which
    /// stays on screen, as a popup run from here does.
    private func showMenu(of action: BrowserExtensionActionPresentation) {
        isPresented = false
        let anchor = popupAnchor
        DispatchQueue.main.async { presentMenu(action, anchor) }
    }
}
