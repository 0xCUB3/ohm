import SwiftUI

/// Shared press style for Favorites tiles that honors Reduce Motion.
struct OrbitFavoriteTileButtonStyle: ButtonStyle {
    static let pressAnimation = Animation.spring(duration: 0.13, bounce: 0)
    var pressedScale: CGFloat = CGFloat(DesignMotion.entranceScale)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(reduceMotion ? nil : Self.pressAnimation, value: configuration.isPressed)
    }
}

/// Start Page favorite tile: 44×44 rounded icon card with a truncated title below.
struct OrbitStartFavoriteTileView<Icon: View>: View {
    let title: String
    let fill: Color
    let borderColor: Color
    var hoveredBorderColor: Color? = nil
    var titleColor: Color = .secondary
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OrbitSidebarFavoriteTileChrome.cornerRadius, style: .continuous)
        let border = isHovered ? (hoveredBorderColor ?? borderColor) : borderColor
        Button(action: action) {
            VStack(spacing: 7) {
                icon()
                    .frame(width: 44, height: 44)
                    .background(
                        shape.fill(fill).shadow(
                            color: .black.opacity(isHovered ? 0.10 : 0.05), radius: isHovered ? 6 : 3, y: 1.5)
                    )
                    .overlay(shape.strokeBorder(border, lineWidth: 0.5))
                    .offset(y: isHovered && !reduceMotion ? -1.5 : 0)
                Text(verbatim: title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.94))
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitFavoriteTileButtonStyle.pressAnimation) { isHovered = hovering }
        }
        .accessibilityLabel(Text(verbatim: title))
    }
}

/// Shared 10 pt continuous corner radius, fill, and active specular rim for Sidebar Favorites tiles.
struct OrbitSidebarFavoriteTileChrome: ViewModifier {
    static let cornerRadius: CGFloat = 10
    let height: CGFloat
    let fill: Color
    var activeRim: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        content.frame(maxWidth: .infinity).frame(height: height)
            .background(shape.fill(fill))
            .overlay { if let activeRim { shape.strokeBorder(activeRim, lineWidth: 0.5) } }
            .contentShape(shape)
    }
}

extension View {
    func orbitSidebarFavoriteTileChrome(height: CGFloat, fill: Color, activeRim: Color? = nil) -> some View {
        modifier(OrbitSidebarFavoriteTileChrome(height: height, fill: fill, activeRim: activeRim))
    }
}
