import SwiftUI

/// Crisp 30×30 pt icon-only Orbit chrome control with a 6 pt rounded hover fill,
/// zero resting border, and 0.35 inactive opacity.
struct OrbitButton: View {
    let systemImage: String
    let accessibilityLabel: LocalizedStringKey
    var isEnabled: Bool = true
    var isActive: Bool = false
    var size: CGFloat = OrbitTokens.controlHeight
    var iconSize: CGFloat = 13.5
    var action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        Button {
            guard isEnabled else { return }
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: size, height: size)
                .background {
                    if isActive || (isHovered && isEnabled) {
                        RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)
                            .fill(
                                isActive
                                    ? OrbitTokens.activeTabFill(for: colorScheme)
                                    : OrbitTokens.hoverFill(for: colorScheme)
                            )
                    }
                }
                .scaleEffect(isPressed && isEnabled ? 0.94 : 1.0)
                .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : OrbitTokens.inactiveControlOpacity)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) {
                isHovered = hovering
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard isEnabled, !isPressed else { return }
                    withAnimation(OrbitTokens.microSpring) { isPressed = true }
                }
                .onEnded { _ in
                    guard isPressed else { return }
                    withAnimation(OrbitTokens.microSpring) { isPressed = false }
                }
        )
        .accessibilityLabel(accessibilityLabel)
        .help(Text(accessibilityLabel))
    }

    private var foregroundColor: Color {
        if isActive || (isHovered && isEnabled) {
            return OrbitTokens.primaryInk(for: colorScheme)
        }
        return OrbitTokens.secondaryInk(for: colorScheme)
    }
}

/// Floating 32×32 pt circular Liquid Glass button used beside the Orbit Peek Overlay
/// (`×`, `⤢`, `▯`).
struct OrbitCircularGlassButton: View {
    let systemImage: String
    let accessibilityLabel: LocalizedStringKey
    var action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(isHovered ? 0.98 : 0.88))
                .frame(width: 32, height: 32)
                .background {
                    Circle()
                        .fill(Color.black.opacity(isHovered ? 0.56 : 0.42))
                        .background(.ultraThinMaterial, in: Circle())
                }
                .overlay {
                    Circle()
                        .strokeBorder(
                            Color.white.opacity(isHovered ? 0.34 : 0.22),
                            lineWidth: 0.5
                        )
                }
                .shadow(color: .black.opacity(0.24), radius: 8, y: 2)
                .scaleEffect(isHovered ? 1.05 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) {
                isHovered = hovering
            }
        }
        .accessibilityLabel(accessibilityLabel)
        .help(Text(accessibilityLabel))
    }
}
