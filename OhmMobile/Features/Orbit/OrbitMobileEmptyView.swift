import SwiftUI

/// Orbit's signature frosted Empty State (zero-tab or fresh Start Page):
/// deeply blurred atmospheric glass framing a single centered monochrome Ohm
/// emblem — zero Start Page card clutter, zero permanent search chrome.
struct OrbitMobileEmptyView: View {
    let space: SpaceModel?
    let cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat? = nil
    let emblemSize: CGFloat
    let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var shape: UnevenRoundedRectangle {
        let bottomRadius = bottomCornerRadius ?? cornerRadius
        return UnevenRoundedRectangle(
            topLeadingRadius: cornerRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: cornerRadius,
            style: .continuous
        )
    }

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        let tint = OrbitAtmosphericBackdrop.spaceTintColor(for: space, isDark: palette.isDark)

        ZStack {
            if reduceTransparency {
                shape
                    .fill(
                        palette.isDark
                            ? Color(red: 32 / 255, green: 32 / 255, blue: 36 / 255)
                            : Color(red: 248 / 255, green: 247 / 255, blue: 244 / 255)
                    )
            } else {
                ZStack {
                    RadialGradient(
                        colors: [
                            tint.opacity(palette.isDark ? 0.16 : 0.12),
                            Color.clear,
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 420
                    )
                    Rectangle()
                        .fill(.ultraThinMaterial)
                    palette.isDark
                        ? Color.white.opacity(0.03)
                        : Color.white.opacity(0.24)
                }
                .clipShape(shape)
            }

            OrbitOhmEmblem(size: emblemSize)
                .foregroundStyle(palette.primaryText.opacity(0.20))
        }
        .contentShape(shape)
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Empty page"))
        .accessibilityHint(Text("Tap to open the command palette"))
        .accessibilityAddTraits(.isButton)
    }
}
