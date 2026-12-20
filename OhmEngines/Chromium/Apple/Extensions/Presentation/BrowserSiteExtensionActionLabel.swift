import SwiftUI

struct BrowserSiteExtensionActionLabel: View {
    let action: BrowserExtensionActionPresentation

    var body: some View {
        BrowserExtensionActionArtwork(
            action: action,
            glyphSize: BrowserExtensionsMetrics.siteExtensionGlyphSize
        )
        .frame(maxWidth: .infinity)
        .frame(height: BrowserExtensionsMetrics.siteExtensionActionHeight)
        .contentShape(.rect)
    }
}
