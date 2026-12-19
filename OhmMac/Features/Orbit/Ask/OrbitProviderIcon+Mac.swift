import AppKit
import SwiftUI

extension OrbitProviderIcon {
    // MARK: - Actions

    @MainActor
    static func macBrandImage(for kind: String, size: CGFloat, muted: Bool) -> Image? {
        OrbitProviderIconCache.image(for: kind, size: size, muted: muted).map(Image.init(nsImage:))
    }
}

// MARK: - Cached Retina NSImage Renderer

@MainActor
private enum OrbitProviderIconCache {
    // MARK: - Types

    private struct Key: Hashable {
        let kind: String
        let tenthsOfPoint: Int
        let muted: Bool
    }

    // MARK: - Static Variables

    private static var cache: [Key: NSImage] = [:]

    // MARK: - Actions

    static func image(for kind: String, size: CGFloat, muted: Bool) -> NSImage? {
        let key = Key(kind: kind, tenthsOfPoint: Int((size * 10).rounded()), muted: muted)
        if let existing = cache[key] { return existing }

        let isColoredBrand = !muted && (kind == "antigravity" || kind == "claude")
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            switch kind {
            case "antigravity":
                drawAntigravityArch(in: ctx, rect: rect, colored: !muted)
            case "claude":
                let fill =
                    muted
                    ? NSColor.black.cgColor
                    : CGColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)
                ctx.setFillColor(fill)
                for path in OrbitProviderIcon.claudeStarburstPaths(in: rect) {
                    ctx.addPath(path)
                    ctx.fillPath()
                }
            case "codex":
                ctx.setStrokeColor(NSColor.black.cgColor)
                ctx.setLineWidth(max(0.95, min(rect.width, rect.height) * 0.072))
                for path in OrbitProviderIcon.codexRosettePaths(in: rect) {
                    ctx.addPath(path)
                    ctx.strokePath()
                }
            case "pi":
                drawMonogram("π", in: rect)
            case "fx":
                drawMonogram("fx", in: rect)
            default:
                return false
            }
            return true
        }
        image.isTemplate = !isColoredBrand
        cache[key] = image
        return image
    }

    private static func drawAntigravityArch(in ctx: CGContext, rect: CGRect, colored: Bool) {
        ctx.saveGState()
        ctx.addPath(OrbitProviderIcon.antigravityArchPath(in: rect))
        ctx.clip()

        if !colored {
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(rect)
        } else {
            let w = rect.width
            let h = rect.height
            ctx.setFillColor(CGColor(red: 0.24, green: 0.53, blue: 0.98, alpha: 1))
            ctx.fill(rect)

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            drawRadialGlow(
                in: ctx, colorSpace: colorSpace,
                center: CGPoint(x: w * 0.33, y: h * 0.34), radius: w * 0.42,
                color: CGColor(red: 0.20, green: 0.71, blue: 0.36, alpha: 0.95)
            )
            drawRadialGlow(
                in: ctx, colorSpace: colorSpace,
                center: CGPoint(x: w * 0.65, y: h * 0.32), radius: w * 0.40,
                color: CGColor(red: 0.93, green: 0.28, blue: 0.22, alpha: 0.95)
            )
            drawRadialGlow(
                in: ctx, colorSpace: colorSpace,
                center: CGPoint(x: w * 0.49, y: h * 0.18), radius: w * 0.30,
                color: CGColor(red: 0.99, green: 0.76, blue: 0.06, alpha: 0.96)
            )
        }
        ctx.restoreGState()
    }

    private static func drawRadialGlow(
        in ctx: CGContext,
        colorSpace: CGColorSpace,
        center: CGPoint,
        radius: CGFloat,
        color: CGColor
    ) {
        let clear = color.copy(alpha: 0) ?? CGColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard
            let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [color, clear] as CFArray,
                locations: [0, 1]
            )
        else { return }
        ctx.drawRadialGradient(
            gradient,
            startCenter: center, startRadius: 0,
            endCenter: center, endRadius: radius,
            options: []
        )
    }

    private static func drawMonogram(_ text: String, in rect: CGRect) {
        let fontSize = rect.height * (text.count > 1 ? 0.68 : 0.78)
        let baseFont = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let roundedFont =
            baseFont.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: fontSize) }
            ?? baseFont
        let attrs: [NSAttributedString.Key: Any] = [
            .font: roundedFont,
            .foregroundColor: NSColor.black,
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let textSize = attributed.size()
        let drawPoint = CGPoint(
            x: rect.midX - textSize.width / 2,
            y: rect.midY - textSize.height / 2
        )
        attributed.draw(at: drawPoint)
    }
}
