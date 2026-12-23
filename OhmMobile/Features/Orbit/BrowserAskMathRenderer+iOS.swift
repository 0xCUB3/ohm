import SwiftUI
import UIKit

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
