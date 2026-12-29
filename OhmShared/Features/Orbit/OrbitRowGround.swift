import SwiftUI

/// The single selected and hovered row ground shared by tabs, agent tabs, chats, and sidebar rows.
struct OrbitRowGround: View {
    // MARK: - Types

    enum State: Equatable {
        case idle
        case hovered
        case selected
    }

    // MARK: - Variables

    let state: State
    var radius: CGFloat = 10

    @Environment(\.colorScheme) private var colorScheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    // MARK: - Body

    var body: some View {
        switch state {
        case .idle:
            Color.clear
        case .hovered:
            shape.fill(Color.primary.opacity(0.07))
        case .selected:
            let isDark = colorScheme == .dark
            let fill = isDark ? Color.white.opacity(0.15) : Color.white.opacity(0.78)
            let rim = LinearGradient(
                colors: isDark
                    ? [Color.white.opacity(0.34), Color.white.opacity(0.10)]
                    : [Color.white.opacity(0.85), Color.black.opacity(0.10)],
                startPoint: .top,
                endPoint: .bottom
            )
            shape
                .fill(fill)
                .overlay {
                    shape
                        .strokeBorder(rim, lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(isDark ? 0.28 : 0.08), radius: 3, x: 0, y: 1)
        }
    }
}
