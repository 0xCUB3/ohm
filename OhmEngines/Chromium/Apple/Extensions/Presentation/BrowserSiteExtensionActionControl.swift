import SwiftUI

struct BrowserSiteExtensionActionControl: View {
    let action: BrowserExtensionActionPresentation
    let perform: () -> Void
    let togglePinned: () -> Void
    var presentMenu: (BrowserExtensionPopupAnchor?) -> Void = { _ in }

    /// Whether the action can run now, as the pinned tile decides: the page
    /// allows it and the extension has finished loading.
    private var canRun: Bool { action.isEnabled && !action.isLoading }
    @State private var isHovering = false

    var body: some View {
        Button(action: perform) {
            BrowserSiteExtensionActionLabel(action: action)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovering && canRun ? 0.12 : 0.06))
                }
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        // Only running the action waits on the page and on the extension
        // loading: an extension it can't run there still opens its menu and
        // can be pinned.
        .disabled(!canRun)
        .frame(maxWidth: .infinity)
        .overlay {
            BrowserExtensionContextMenuTrigger(presentMenu: presentMenu)
        }
        // VoiceOver reaches the tile here, outside the disabled button, which
        // takes no action at all, so pinning works on any page.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(action.displayName)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("extension-action-\(action.id)")
        .accessibilityAction {
            guard canRun else { return }
            perform()
        }
        .accessibilityAction(
            named: action.isPinned ? "Unpin Extension" : "Pin Extension",
            togglePinned
        )
        .help(action.displayName)
    }
}
