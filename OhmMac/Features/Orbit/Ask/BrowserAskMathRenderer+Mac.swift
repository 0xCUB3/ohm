import AppKit
import SwiftUI

extension BrowserAskInlineMathCache {
    // MARK: - Actions

    @MainActor
    static func renderImage<Content: View>(from renderer: ImageRenderer<Content>) -> Image? {
        renderer.nsImage.map(Image.init(nsImage:))
    }
}

extension OrbitAskMarkdownView {
    // MARK: - Actions

    @MainActor
    static func copyString(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Copies `png`, a picture in that format.
    @MainActor
    static func copyImage(_ png: Data) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
    }
}
