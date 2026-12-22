import SwiftUI

/// The icon of an Ask provider: its brand artwork, or a symbol for a provider Ohm has none for.
struct OrbitProviderIcon: View {
    // MARK: - Variables

    @Environment(\.isEnabled) private var isEnabled

    let providerID: String?
    var fallbackSymbol: String = "cpu"
    var size: CGFloat = 15
    var muted: Bool = false

    // MARK: - Body

    var body: some View {
        Group {
            if let artwork = OrbitProviderArtwork.matching(providerID: providerID) {
                artwork.image
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.primary)
                    .saturation(muted ? 0 : 1)
                    .opacity(muted ? 0.7 : 1)
            } else {
                Image(systemName: Self.symbol(for: fallbackSymbol))
                    .font(.system(size: size * 0.82, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size, alignment: .center)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityHidden(true)
    }

    // MARK: - Actions - Menus

    /// An `Image` for a menu row, which ignores a view's frame and draws the artwork at its own 16 points.
    static func menuImage(providerID: String?, fallbackSymbol: String = "cpu") -> Image {
        OrbitProviderArtwork.matching(providerID: providerID)?.image
            ?? Image(systemName: symbol(for: fallbackSymbol))
    }

    private static func symbol(for fallbackSymbol: String) -> String {
        fallbackSymbol == "cpu" ? "terminal" : fallbackSymbol
    }
}
