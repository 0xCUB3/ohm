import AppKit
import SwiftUI

/// Draws the icon as Icon Composer exports Ohm's own palettes for the Dock:
/// the 1024-point canvas with macOS's margin, the rounded tile, and the three
/// banners laid over one another, the higher over the lower, each with its
/// shadow and a light catching its upper edges. Liquid Glass belongs to Icon
/// Services and only reaches compiled icons, so the light here stands in for
/// it, as it does in the palettes' exports.
extension BrowserMacCustomAppIcon {
    // MARK: - Static Variables

    /// The size the Dock and its plug-in show the icon at, as the palettes'
    /// exports are, which its pixels fill twice over.
    static let dockSide: CGFloat = 512
    /// The images drawn, by the banners they wear, the tile they lie on and
    /// their size. Settings and the Dock ask for the same few on every pass,
    /// and a person picking colors makes a new one for each step.
    @MainActor private static var drawnImages: [Drawn: NSImage] = [:]

    // MARK: - Types

    /// What a drawn image shows.
    private struct Drawn: Hashable {
        let face: Face
        let colorScheme: ColorScheme
        let side: CGFloat
    }

    // MARK: - Actions - Drawing

    /// The icon on the tile for a light or a dark Dock, `side` points
    /// across: the Dock's size, or the size a view shows it at, which costs
    /// far less to draw while a person picks colors.
    @MainActor
    func image(for colorScheme: ColorScheme, side: CGFloat = dockSide) -> NSImage {
        let drawn = Drawn(face: colorScheme == .dark ? dark : light, colorScheme: colorScheme, side: side)
        if let image = Self.drawnImages[drawn] { return image }
        if Self.drawnImages.count >= BrowserMacCustomAppIconMetrics.keptImages {
            Self.drawnImages.removeAll(keepingCapacity: true)
        }
        let image = Self.draw(drawn.face, on: colorScheme == .dark ? .dark : .light, side: side)
        Self.drawnImages[drawn] = image
        return image
    }

    /// `face`'s banners on `tile`, `side` points across at twice as many
    /// pixels. The artwork is drawn on its 1024-point canvas, scaled to fit.
    private static func draw(_ face: Face, on tile: BrowserMacCustomAppIconTile, side: CGFloat) -> NSImage {
        let metrics = BrowserMacCustomAppIconMetrics.self
        let pixels = max(Int((side * metrics.pixelsPerPoint).rounded()), 1)
        let scale = CGFloat(pixels) / metrics.canvas
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return NSImage() }
        // The artwork's coordinates run down from the top, as its SVGs do.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: metrics.canvas)
        context.scaleBy(x: 1, y: -1)
        drawTile(tile, scale: scale, in: context)
        context.saveGState()
        context.translateBy(x: metrics.tile.minX, y: metrics.tile.minY)
        context.scaleBy(x: metrics.tile.width / metrics.canvas, y: metrics.tile.height / metrics.canvas)
        // The top banner lies over the rest, so each lower one shows as the
        // chevron below the one above it.
        for (index, swatch) in [face.top, face.middle, face.bottom].enumerated().reversed() {
            drawBanner(
                bannerPath(lowered: CGFloat(index) * metrics.bannerStep), swatch, on: tile, scale: scale, in: context)
        }
        context.restoreGState()
        guard let cgImage = context.makeImage() else { return NSImage() }
        return NSImage(cgImage: cgImage, size: NSSize(width: side, height: side))
    }

    /// The rounded tile from its top color to its bottom one, with its
    /// shadow and its rim. Shadows are measured in pixels, whatever the
    /// drawing's scale, so they take `scale` themselves.
    private static func drawTile(_ tile: BrowserMacCustomAppIconTile, scale: CGFloat, in context: CGContext) {
        let metrics = BrowserMacCustomAppIconMetrics.self
        let shape = RoundedRectangle(cornerRadius: metrics.tileCorner, style: .continuous).path(in: metrics.tile)
            .cgPath
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -metrics.tileShadowDrop * scale), blur: metrics.tileShadowBlur * scale,
            color: CGColor(gray: 0, alpha: metrics.tileShadowOpacity))
        context.addPath(shape)
        context.setFillColor(tile.bottom)
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(shape)
        context.clip()
        fillTopLit([tile.top, tile.bottom], over: metrics.tile, in: context)
        context.addPath(shape)
        context.setLineWidth(metrics.rimWidth)
        context.setStrokeColor(CGColor(gray: 1, alpha: tile.rim))
        context.strokePath()
        context.restoreGState()
    }

    /// One banner: its shadow, its color, and the light along its upper
    /// edges.
    private static func drawBanner(
        _ path: CGPath, _ swatch: Swatch, on tile: BrowserMacCustomAppIconTile, scale: CGFloat, in context: CGContext
    ) {
        let metrics = BrowserMacCustomAppIconMetrics.self
        let color = CGColor(srgbRed: swatch.red, green: swatch.green, blue: swatch.blue, alpha: 1)
        let bounds = path.boundingBoxOfPath
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -metrics.bannerShadowDrop * scale),
            blur: metrics.bannerShadowBlur * scale, color: tile.bannerShadow(under: color))
        context.addPath(path)
        context.setFillColor(color)
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(path)
        context.clip()
        fillTopLit(
            [CGColor(gray: 1, alpha: metrics.bannerSheen), CGColor(gray: 1, alpha: 0)],
            over: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height / 2), in: context)
        context.addPath(path)
        context.setLineWidth(metrics.bannerEdgeWidth)
        context.replacePathWithStrokedPath()
        context.clip()
        fillTopLit(
            [CGColor(gray: 1, alpha: metrics.bannerEdgeLight), CGColor(gray: 1, alpha: metrics.bannerEdgeShade)],
            over: bounds, in: context)
        context.restoreGState()
    }

    /// `colors` from the top of `rect` to its bottom, over the clip.
    private static func fillTopLit(_ colors: [CGColor], over rect: CGRect, in context: CGContext) {
        guard let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil) else { return }
        context.drawLinearGradient(
            gradient, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// The banner of `Ohm.icon`'s `BannerButter.svg`, `lowered` points down
    /// the canvas, which is where the other two banners sit.
    private static func bannerPath(lowered: CGFloat) -> CGPath {
        let path = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y + lowered) }
        path.move(to: point(272, 220.8))
        path.addQuadCurve(to: point(316.8, 176), control: point(272, 176))
        path.addLine(to: point(707.2, 176))
        path.addQuadCurve(to: point(752, 220.8), control: point(752, 176))
        path.addLine(to: point(752, 515.2))
        path.addQuadCurve(to: point(716.5, 532.8), control: point(752, 560))
        path.addLine(to: point(547.5, 403.2))
        path.addQuadCurve(to: point(476.5, 403.2), control: point(512, 376))
        path.addLine(to: point(307.5, 532.8))
        path.addQuadCurve(to: point(272, 515.2), control: point(272, 560))
        path.closeSubpath()
        return path
    }
}

/// The custom icon's measures, on its 1024-point canvas.
private enum BrowserMacCustomAppIconMetrics {
    static let canvas: CGFloat = 1024
    /// How many pixels each point of the image holds.
    static let pixelsPerPoint: CGFloat = 2
    /// The tile inside macOS's icon margin, and its corner.
    static let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    static let tileCorner: CGFloat = 185
    /// How far apart the banners sit down the canvas.
    static let bannerStep: CGFloat = 144
    static let tileShadowDrop: CGFloat = 10
    static let tileShadowBlur: CGFloat = 24
    static let tileShadowOpacity: CGFloat = 0.3
    static let rimWidth: CGFloat = 6
    /// The banners' shadows.
    static let bannerShadowDrop: CGFloat = 12
    static let bannerShadowBlur: CGFloat = 30
    /// The light over a banner's upper half, and along its edges from the
    /// top to the bottom.
    static let bannerSheen: CGFloat = 0.12
    static let bannerEdgeWidth: CGFloat = 10
    static let bannerEdgeLight: CGFloat = 0.55
    static let bannerEdgeShade: CGFloat = 0.08
    /// How many drawn images are kept before they are drawn again.
    static let keptImages = 8
}
