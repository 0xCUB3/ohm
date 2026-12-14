import AppKit
import SwiftUI

/// Draws the two layers of Ohm.icon for colors chosen at runtime. The
/// system renders the compiled monochrome layers for Clear and Tinted.
extension BrowserMacCustomAppIcon {
    // MARK: - Static Variables

    /// The size the Dock and its plug-in show the icon at, as the palettes'
    /// exports are, which its pixels fill twice over.
    static let dockSide: CGFloat = 512
    /// The images drawn, by the colors they wear, the tile they lie on and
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

    /// `face`'s omega on `tile`, `side` points across at twice as many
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
        let folds = CGMutablePath()
        for x in [108, 584] {
            folds.addRoundedRect(in: CGRect(x: x, y: 668, width: 332, height: 160), cornerWidth: 80, cornerHeight: 80)
        }
        let tips = face.bottom.cgColor
        drawLayer(
            folds, colors: [face.middle.shaded, tips], shadow: tile.shadow(under: tips), scale: scale, in: context)
        drawLayer(
            arch, colors: [face.top.cgColor, face.middle.cgColor], shadow: CGColor(gray: 0, alpha: 0.28),
            scale: scale, in: context)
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

    private static func drawLayer(
        _ path: CGPath, colors: [CGColor], shadow: CGColor, scale: CGFloat, in context: CGContext
    ) {
        let metrics = BrowserMacCustomAppIconMetrics.self
        let bounds = path.boundingBoxOfPath
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 24 * scale, color: shadow)
        context.addPath(path)
        context.setFillColor(colors[0])
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(path)
        context.clip()
        fillTopLit(colors, over: bounds, in: context)
        context.addPath(path)
        context.setLineWidth(metrics.rimWidth)
        context.replacePathWithStrokedPath()
        context.clip()
        fillTopLit([CGColor(gray: 1, alpha: 0.6), CGColor(gray: 1, alpha: 0.09)], over: bounds, in: context)
        context.restoreGState()
    }

    /// `colors` from the top of `rect` to its bottom, over the clip.
    private static func fillTopLit(_ colors: [CGColor], over rect: CGRect, in context: CGContext) {
        guard let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil) else { return }
        context.drawLinearGradient(
            gradient, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// The same cubic segments as Arch.svg, in the tile's coordinate space.
    private static var arch: CGPath {
        let path = CGMutablePath()
        func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
        }
        path.move(to: CGPoint(x: 512, y: 160))
        curve(703, 160, 856, 305, 856, 490)
        curve(856, 618, 804, 719, 724, 802)
        curve(708, 819, 687, 828, 664, 828)
        curve(618, 828, 580, 790, 580, 744)
        curve(580, 658, 692, 609, 692, 490)
        curve(692, 394, 614, 318, 512, 318)
        curve(410, 318, 332, 394, 332, 490)
        curve(332, 609, 444, 658, 444, 744)
        curve(444, 790, 406, 828, 360, 828)
        curve(337, 828, 316, 819, 300, 802)
        curve(220, 719, 168, 618, 168, 490)
        curve(168, 305, 321, 160, 512, 160)
        path.closeSubpath()
        return path
    }
}

extension BrowserMacCustomAppIcon.Swatch {
    fileprivate var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    fileprivate var shaded: CGColor {
        CGColor(srgbRed: red * 0.58, green: green * 0.58, blue: blue * 0.58, alpha: 1)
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
    static let tileShadowDrop: CGFloat = 10
    static let tileShadowBlur: CGFloat = 24
    static let tileShadowOpacity: CGFloat = 0.3
    static let rimWidth: CGFloat = 6
    /// How many drawn images are kept before they are drawn again.
    static let keptImages = 8
}
