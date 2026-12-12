import SwiftUI

/// The count or word an extension shows on its action, on Ohm's red, as a
/// download badge needing attention is.
struct BrowserExtensionBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(OhmTypography.badge)
            .lineLimit(1)
            .browserReadableForeground(over: OhmColor.danger)
            .padding(.horizontal, BrowserExtensionsMetrics.badgeHorizontalPadding)
            .frame(
                minWidth: BrowserExtensionsMetrics.badgeMinimumSize,
                minHeight: BrowserExtensionsMetrics.badgeMinimumSize
            )
            .fixedSize()
            .background(OhmColor.danger, in: .capsule)
            .offset(x: BrowserExtensionsMetrics.badgeOffset, y: -BrowserExtensionsMetrics.badgeOffset)
    }
}

#if DEBUG
    #Preview("Badge lengths") {
        HStack(spacing: 20) {
            BrowserExtensionBadge(text: "3")
            BrowserExtensionBadge(text: "99+")
        }.padding()
    }
#endif
