import AppKit
import SecurityInterface

/// Native presentation operations used by Ohm's existing views. Engine
/// objects and snapshot configuration stay behind the page boundary.
extension BrowserPage {
    var nativeView: NSView { pageEngine.nativeView }
    var viewportSize: CGSize { nativeView.bounds.size }

    /// Issue synchronously so drag pickup can request the current frame before
    /// changing its presentation. A missing image never reveals another page.
    func captureViewport(
        width: CGFloat? = nil,
        completion: @escaping @MainActor (NSImage?) -> Void
    ) {
        enginePage.capture(width: width) { completion($0.flatMap(NSImage.init(data:))) }
    }
}
