import AppKit
import CryptoKit
import OhmPageProbe

// MARK: - Types

/// A picture of a page with its secrets painted over, at every pixel the engine drew.
struct CoveredPicture: Sendable {
    let image: CGImage
    let size: CGSize
    /// Tells whether the page still looks as it did, without keeping what was painted over.
    let fingerprint: SHA256Digest?
}

extension BrowserPage {
    // MARK: - Static Variables

    private static let coverTimeout: Duration = .seconds(2)

    // MARK: - Actions

    /// A picture of the page as it looks now with every card number, security code and password painted over, or nil
    /// when the page won't say where they are.
    func coveredPicture(width: CGFloat) async -> NSImage? {
        await coveredPicture(width: width, for: .anyone).map { NSImage(cgImage: $0.image, size: $0.size) }
    }

    /// The same for `audience`. The page is asked before and after the picture, so what moved in between is covered in
    /// both places.
    func coveredPicture(
        width: CGFloat, for audience: SecretFieldCover.Audience, fingerprints: Bool = false
    ) async -> CoveredPicture? {
        let document = committedNavigationCount
        let viewport = viewportSize
        guard let before = await secretFields(for: audience), document == committedNavigationCount,
            viewport == viewportSize, let (image, size) = await uncoveredPicture(width: width),
            let after = await secretFields(for: audience), document == committedNavigationCount,
            viewport == viewportSize, before.width == after.width, before.height == after.height
        else { return nil }
        let covers = before.covers(in: size) + (after == before ? [] : after.covers(in: size))
        return await Task.detached(priority: .userInitiated) {
            let fingerprint = fingerprints ? Self.fingerprint(of: image) : nil
            guard !covers.isEmpty else { return CoveredPicture(image: image, size: size, fingerprint: fingerprint) }
            return Self.painting(covers, over: image, size: size).map {
                CoveredPicture(image: $0, size: size, fingerprint: fingerprint)
            }
        }.value
    }

    /// What the page looks like now, told apart from any other look without asking the page anything.
    func pictureFingerprint(width: CGFloat) async -> SHA256Digest? {
        guard let (image, _) = await uncoveredPicture(width: width) else { return nil }
        return await Task.detached(priority: .userInitiated) { Self.fingerprint(of: image) }.value
    }

    func secretFields(for audience: SecretFieldCover.Audience = .anyone) async -> SecretFieldCover? {
        let scripts = OhmEnginePageScripts(page: enginePage, timeout: Self.coverTimeout)
        return SecretFieldCover(answer: try? await OhmPageProbeExecutor(page: scripts).evaluate(audience.script))
    }

    // MARK: - Actions - Pixels

    /// WebKit hands its picture over as it is. Another engine's comes as an encoded capture.
    private func uncoveredPicture(width: CGFloat) async -> (image: CGImage, size: CGSize)? {
        let picture: NSImage? = await withCheckedContinuation { continuation in
            if webKitView != nil {
                takePicture(area: nil, width: width) { continuation.resume(returning: $0) }
            } else {
                captureViewport(width: width) { continuation.resume(returning: $0) }
            }
        }
        guard let picture, picture.size.width > 0, picture.size.height > 0,
            let image = BrowserPlatformWebKit.bitmap(of: picture)?.image
        else { return nil }
        return (image, picture.size)
    }

    /// Painted in the picture's own pixels and colors, so covering a field changes nothing around it. The result is a
    /// bitmap of its own, with no copy of the uncovered picture behind it.
    private nonisolated static func painting(_ covers: [CGRect], over image: CGImage, size: CGSize) -> CGImage? {
        let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        guard let space = own ?? CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setBlendMode(.normal)
        context.scaleBy(x: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        // Core Graphics measures from the bottom, the page from the top.
        for cover in covers {
            let radius = min(4, cover.width / 2, cover.height / 2)
            context.addPath(
                CGPath(
                    roundedRect: CGRect(
                        x: cover.minX, y: size.height - cover.maxY, width: cover.width, height: cover.height),
                    cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        context.fillPath()
        return context.makeImage()
    }

    private nonisolated static func fingerprint(of image: CGImage) -> SHA256Digest? {
        guard let data = image.dataProvider?.data as Data?, image.bitsPerPixel >= 8,
            data.count >= image.bytesPerRow * (image.height - 1) + image.width * image.bitsPerPixel / 8
        else { return nil }
        var hash = SHA256()
        withUnsafeBytes(of: (image.width, image.height, image.bitsPerPixel)) { hash.update(bufferPointer: $0) }
        let row = image.width * image.bitsPerPixel / 8
        data.withUnsafeBytes { bytes in
            // What pads a row is not part of the picture.
            for line in 0..<image.height {
                let start = line * image.bytesPerRow
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[start..<start + row]))
            }
        }
        return hash.finalize()
    }
}
