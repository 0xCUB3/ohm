import SwiftUI

/// An extension's artwork, or a puzzle piece for one without any.
struct BrowserExtensionIcon: View {
    let image: BrowserExtensionImage?
    let size: CGFloat

    var body: some View {
        if let image {
            #if os(macOS)
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
            #else
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
            #endif
        } else {
            Image(systemName: "puzzlepiece.extension").frame(width: size, height: size)
        }
    }
}
