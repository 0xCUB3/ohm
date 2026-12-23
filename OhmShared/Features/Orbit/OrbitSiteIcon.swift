import SwiftUI

/// A website's icon, fetched from the site itself, or the first letter of
/// `name` on a gray tile until there is one.
struct OrbitSiteIcon: View {
    // MARK: - Variables

    let name: String
    /// The sites it may come from, first choice first.
    let sites: [CredentialOrigin]
    let size: CGFloat

    @State private var image: Image?

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.225, style: .continuous) }

    // MARK: - Body

    var body: some View {
        Group {
            if let image {
                // Many icons are dark on nothing, which a dark card would swallow.
                image.resizable().interpolation(.high).scaledToFit().background(.white)
            } else {
                OrbitSiteLetterTile(name: name, size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
        .accessibilityHidden(true)
        .task(id: sites) {
            let data = await BrowserSiteIconStore.shared.icon(forFirstOf: sites)
            guard !Task.isCancelled else { return }
            image = data.flatMap(OrbitSettingsPlatform.image)
        }
    }
}
