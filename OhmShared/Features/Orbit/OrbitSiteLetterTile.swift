import SwiftUI

/// The first letter of a site on a gray tile, which stands in for an icon it doesn't have.
struct OrbitSiteLetterTile: View {
    // MARK: - Variables

    let name: String
    let size: CGFloat

    // MARK: - Body

    var body: some View {
        Text(verbatim: String(name.first ?? "•").localizedUppercase)
            .font(.system(size: size * 0.55, weight: .medium, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(.gray, in: .rect(cornerRadius: size * 0.225, style: .continuous))
            // The letter and its tile move as one with the tab they are on.
            .geometryGroup()
    }
}
