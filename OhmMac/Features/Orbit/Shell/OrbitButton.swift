import SwiftUI

/// Shared native press (and optional hover fill) button style respecting Reduce Motion.
struct OrbitPressButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96
    var cornerRadius: CGFloat = OrbitTokens.controlCornerRadius
    var showsHoverFill: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        OrbitPressButtonBody(
            configuration: configuration,
            pressedScale: pressedScale,
            cornerRadius: cornerRadius,
            showsHoverFill: showsHoverFill
        )
    }
}

private struct OrbitPressButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let pressedScale: CGFloat
    let cornerRadius: CGFloat
    let showsHoverFill: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .background {
                if showsHoverFill, isEnabled, isHovered || configuration.isPressed {
                    shape.fill(OrbitTokens.hoverFill(for: colorScheme))
                }
            }
            .scaleEffect(isEnabled && configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .contentShape(shape)
            .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: configuration.isPressed)
            .onHover { hovering in
                guard showsHoverFill else { return }
                withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                    isHovered = hovering
                }
            }
    }
}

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

    var body: some View {
        Button {
            guard isEnabled else { return }
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(
                    isActive || (isHovered && isEnabled)
                        ? OrbitTokens.primaryInk(for: colorScheme)
                        : OrbitTokens.secondaryInk(for: colorScheme)
                )
                .frame(width: size, height: size)
                .background {
                    if isActive {
                        RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)
                            .fill(OrbitTokens.activeTabFill(for: colorScheme))
                    }
                }
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94, showsHoverFill: !isActive))
        .onHover { isHovered = $0 }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : OrbitTokens.inactiveControlOpacity)
        .accessibilityLabel(accessibilityLabel)
        .help(Text(accessibilityLabel))
    }
}

/// Floating 32×32 pt circular Liquid Glass button used beside the Orbit Peek Overlay
/// (`×`, `⤢`, `▯`).
struct OrbitCircularGlassButton: View {
    let systemImage: String
    let accessibilityLabel: LocalizedStringKey
    var action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                .frame(width: 32, height: 32)
                .orbitGlassSurface(in: Circle(), interactive: true)
                .overlay {
                    Circle()
                        .strokeBorder(
                            OrbitTokens.windowSpecularRim(for: colorScheme),
                            lineWidth: 0.5
                        )
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.24 : 0.10), radius: 8, y: 2)
                .scaleEffect(isHovered && !reduceMotion ? 1.05 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                isHovered = hovering
            }
        }
        .accessibilityLabel(accessibilityLabel)
        .help(Text(accessibilityLabel))
    }
}
