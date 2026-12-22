import SwiftUI

/// An extension's artwork, or a puzzle piece for one without any.
struct BrowserExtensionIcon: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
        } else {
            Image(systemName: "puzzlepiece.extension").frame(width: size, height: size)
        }
    }
}
