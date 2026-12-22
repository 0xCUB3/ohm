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
    // MARK: - Actions

    @MainActor
    static func copyString(_ text: String) {
        UIPasteboard.general.string = text
    }

    /// Copies `png`, a picture in that format.
    @MainActor
    static func copyImage(_ png: Data) {
        UIPasteboard.general.setData(png, forPasteboardType: "public.png")
    }
}
