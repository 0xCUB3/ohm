import SwiftUI

/// The icon of an Ask provider: its brand artwork, or a symbol for a provider Ohm has none for.
struct OrbitProviderIcon: View {
    // MARK: - Variables

    @Environment(\.isEnabled) private var isEnabled

    let providerID: String?
    var fallbackSymbol: String = "cpu"
    var size: CGFloat = 15
    var muted: Bool = false
    var monochrome: Bool = false

    // MARK: - Body

    var body: some View {
        Group {
            if let artwork = OrbitProviderArtwork.matching(providerID: providerID) {
                (monochrome ? artwork.monochromeImage : artwork.image)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.primary)
                    .saturation(monochrome || muted ? 0 : 1)
                    .opacity(monochrome ? 0.68 : 1)
            } else {
                Image(systemName: Self.symbol(for: fallbackSymbol))
                    .font(.system(size: size * 0.82, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size, alignment: .center)
        .opacity(muted ? 0.7 : 1)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityHidden(true)
    }

    // MARK: - Actions - Menus

    /// An `Image` for a menu row, which ignores a view's frame and draws the artwork at 16 points.
    static func menuImage(providerID: String?, fallbackSymbol: String = "cpu") -> Image {
        guard let artwork = OrbitProviderArtwork.matching(providerID: providerID) else {
            return Image(systemName: symbol(for: fallbackSymbol))
        }
        #if os(macOS)
            if let image = NSImage(named: artwork.assetName)?.copy() as? NSImage {
                image.size = NSSize(width: 16, height: 16)
                return Image(nsImage: image)
            }
        #endif
        return artwork.image
    }

    private static func symbol(for fallbackSymbol: String) -> String {
        fallbackSymbol == "cpu" ? "terminal" : fallbackSymbol
    }
}
