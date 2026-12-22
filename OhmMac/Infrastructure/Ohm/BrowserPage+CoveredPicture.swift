import AppKit
import OhmPageProbe

extension BrowserPage {
    // MARK: - Static Variables

    private static let coverTimeout: Duration = .seconds(2)

    // MARK: - Actions

    /// A picture of the page as it looks now with every card number, security code and password painted over, or nil
    /// when the page won't say where they are. The page is asked before and after the picture, so what moved in between
    /// is covered in both places. With `columns`, only that much of the page's width, around what is in use.
    func coveredPicture(width: CGFloat, columns: Double? = nil) async -> NSImage? {
        let document = committedNavigationCount
        guard let before = await secretFields() else { return nil }
        let zoom = columns.map { max(1, before.width / $0) } ?? 1
        let picture = await withCheckedContinuation { continuation in
            captureViewport(width: width * zoom) { continuation.resume(returning: $0) }
        }
        guard let picture, picture.size.width > 0, let after = await secretFields(),
            document == committedNavigationCount
        else { return nil }
        let size = picture.size
        let covers = before.covers(in: size) + (after == before ? [] : after.covers(in: size))
        let part = columns.map { after.closeUp(columns: $0, in: size) } ?? CGRect(origin: .zero, size: size)
        guard !covers.isEmpty || part.size != size else { return picture }
        // Drawn into a bitmap now, so no copy of the uncovered picture stays behind the result.
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(part.width.rounded()), pixelsHigh: Int(part.height.rounded()),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        // AppKit measures from the bottom, the page from the top.
        context.cgContext.translateBy(x: -part.minX, y: -(size.height - part.maxY))
        picture.draw(in: CGRect(origin: .zero, size: size))
        NSColor.gray.setFill()
        for cover in covers {
            NSBezierPath(
                roundedRect: CGRect(
                    x: cover.minX, y: size.height - cover.maxY, width: cover.width, height: cover.height),
                xRadius: 4, yRadius: 4
            ).fill()
        }
        context.flushGraphics()
        let covered = NSImage(size: part.size)
        covered.addRepresentation(bitmap)
        return covered
    }

    private func secretFields() async -> SecretFieldCover? {
        let scripts = OhmEnginePageScripts(page: enginePage, timeout: Self.coverTimeout)
        return SecretFieldCover(
            answer: try? await OhmPageProbeExecutor(page: scripts).evaluate(SecretFieldCover.script))
    }
}
