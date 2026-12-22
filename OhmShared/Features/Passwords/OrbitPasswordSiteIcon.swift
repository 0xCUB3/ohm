import SwiftUI

/// An item's website icon, or its first letter on a gray tile until there is one.
struct OrbitPasswordSiteIcon: View {
    // MARK: - Variables

    let item: VaultListItem
    let size: CGFloat

    @State private var image: Image?

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.225, style: .continuous) }

    var body: some View {
        Group {
            if let image {
                // Many icons are dark on nothing, which a dark card would swallow.
                image.resizable().interpolation(.high).scaledToFit().background(.white)
            } else {
                Text(verbatim: String(item.title.first ?? "•").localizedUppercase)
                    .font(.system(size: size * 0.55, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.gray)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
        .accessibilityHidden(true)
        .task(id: item.id) {
            let data = await BrowserSiteIconStore.shared.icon(forFirstOf: item.sites)
            guard !Task.isCancelled else { return }
            image = data.flatMap(OrbitSettingsPlatform.image)
        }
    }
}
