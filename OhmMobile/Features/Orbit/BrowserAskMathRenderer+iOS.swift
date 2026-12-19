import SwiftUI
import UIKit

extension BrowserAskInlineMathCache {
    // MARK: - Actions

    @MainActor
    static func renderImage<Content: View>(from renderer: ImageRenderer<Content>) -> Image? {
        renderer.uiImage.map(Image.init(uiImage:))
    }
}

extension OrbitAskMarkdownView {
    // MARK: - Static Variables

    @MainActor
    static var cardBackground: Color {
        Color(.secondarySystemBackground)
    }

    // MARK: - Actions

    @MainActor
    static func copyString(_ text: String) {
        UIPasteboard.general.string = text
    }
}
