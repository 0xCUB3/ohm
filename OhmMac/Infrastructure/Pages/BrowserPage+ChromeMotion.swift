import AppKit

extension BrowserPage {
    // MARK: - Static Variables

    /// The longest the page waits for a picture of itself. Without one it is laid out all the same.
    private static let pictureLimit: Duration = .milliseconds(250)
    /// The longest its picture stays whole while the page draws itself again.
    private static let drawingLimit: Duration = .milliseconds(400)

    // MARK: - Actions - Moving Chrome

    /// Lays the page out once for a sidebar that starts to open or close beside it, as Safari does. The sidebar then
    /// slides over a page that stays where it is. Laying the page out for each frame instead wraps its text again and
    /// again, and falls behind the sidebar.
    func settle(insetBy change: NSEdgeInsets) {
        guard let host = nativeView.superview as? BrowserWebHostView, host.presentation == .presented,
            host.window?.isVisible == true
        else { return }
        host.holdLayout(insetBy: change, pictured: self)
    }

    /// What the page shows, ready for the screen. The window would convert it for its display between two frames.
    func picture() async -> CGImage? {
        let shown = await Self.pictureLimit.awaitAnswer { answer in self.takePicture { answer($0) } }
        guard let picture = shown?.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let space = nativeView.window?.screen?.colorSpace?.cgColorSpace
        else { return nil }
        return await Self.convert(picture, to: space)
    }

    @concurrent
    private nonisolated static func convert(_ picture: CGImage, to space: CGColorSpace) async -> CGImage? {
        let context = CGContext(
            data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.setBlendMode(.copy)
        context?.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        return context?.makeImage()
    }

    /// Waits until the page shows itself at the size it has now.
    func drawing() async {
        await Self.drawingLimit.awaitAnswer { answer in self.whenDrawn { answer(()) } }
    }
}
