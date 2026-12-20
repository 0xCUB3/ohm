import SwiftUI

struct BrowserExtensionPinButton: View {
    // MARK: - Static Variables

    private static let size: CGFloat = 14
    private static let glyphSize: CGFloat = 8

    // MARK: - Variables

    let isPinned: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isPinned ? "pin.slash.fill" : "pin.fill")
                .font(.system(size: Self.glyphSize, weight: .semibold))
                .frame(width: Self.size, height: Self.size)
                .background {
                    Circle()
                        .fill(Color.primary.opacity(isHovering ? 0.14 : 0.08))
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(isPinned ? "Unpin Extension" : "Pin Extension")
        .help(isPinned ? "Unpin Extension" : "Pin Extension")
    }
}

#if DEBUG
    #Preview("Pin and unpin") {
        @Previewable @State var pinned = false
        BrowserExtensionPinButton(isPinned: pinned, action: { pinned.toggle() }).padding()
    }
#endif
