import SwiftUI

/// Crisp, zero-asset native brand icons for Ohm's CLI harnesses (Claude, Codex,
/// Antigravity, Pi, OpenCode, Cursor, Grok Build, Kiro, Muse Code, fx, Custom ACP).
///
/// On macOS, custom marks are rendered into cached Retina `NSImage` instances so they
/// display reliably inside AppKit-backed `Menu` labels and dropdown items (where SwiftUI
/// `Canvas` views are otherwise dropped).
struct OrbitProviderIcon: View {
    @Environment(\.isEnabled) private var isEnabled

    let providerID: String?
    var fallbackSymbol: String = "cpu"
    var size: CGFloat = 15
    var muted: Bool = false

    static func canonicalID(for providerID: String?) -> String {
        let lower = (providerID ?? "").lowercased()
        if lower.hasPrefix("claude") { return "claude" }
        if lower.hasPrefix("codex") || lower.contains("openai") || lower.contains("gpt") { return "codex" }
        if lower.hasPrefix("antigravity") || lower.hasPrefix("agy") || lower.contains("gemini") {
            return "antigravity"
        }
        if lower.hasPrefix("pi") { return "pi" }
        if lower.hasPrefix("opencode") { return "opencode" }
        if lower.hasPrefix("cursor") { return "cursor" }
        if lower.hasPrefix("grok") { return "grok" }
        if lower.hasPrefix("kiro") { return "kiro" }
        if lower.hasPrefix("muse") { return "muse" }
        if lower.hasPrefix("fx") { return "fx" }
        return lower
    }

    private var canonical: String { Self.canonicalID(for: providerID) }

    /// Direct `Image` suitable for AppKit `NSMenuItem` icons inside SwiftUI `Menu` rows.
    @MainActor
    static func menuImage(
        providerID: String?,
        fallbackSymbol: String = "cpu",
        size: CGFloat = 14,
        muted: Bool = false
    ) -> Image {
        let kind = canonicalID(for: providerID)
        #if os(macOS)
            if ["claude", "codex", "antigravity", "pi", "fx"].contains(kind),
                let image = Self.macBrandImage(for: kind, size: size, muted: muted)
            {
                return image
            }
        #endif
        switch kind {
        case "opencode":
            return Image(systemName: "chevron.left.forwardslash.chevron.right")
        case "cursor":
            return Image(systemName: "cursorarrow.rays")
        case "grok":
            return Image(systemName: "bolt.fill")
        case "kiro":
            return Image(systemName: "diamond.fill")
        case "muse":
            return Image(systemName: "wand.and.stars")
        default:
            return Image(systemName: fallbackSymbol == "cpu" ? "terminal" : fallbackSymbol)
        }
    }

    var body: some View {
        Group {
            switch canonical {
            case "claude", "codex", "antigravity", "pi", "fx":
                #if os(macOS)
                    if let image = Self.macBrandImage(for: canonical, size: size, muted: muted) {
                        image
                            .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    }
                #else
                    Self.brandView(for: canonical, size: size, muted: muted)
                #endif
            case "opencode":
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: size * 0.72, weight: .semibold))
                    .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            case "cursor":
                Image(systemName: "cursorarrow.rays")
                    .font(.system(size: size * 0.85, weight: .medium))
                    .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            case "grok":
                Image(systemName: "bolt.fill")
                    .font(.system(size: size * 0.82, weight: .semibold))
                    .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            case "kiro":
                Image(systemName: "diamond.fill")
                    .font(.system(size: size * 0.78, weight: .medium))
                    .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            case "muse":
                Image(systemName: "wand.and.stars")
                    .font(.system(size: size * 0.80, weight: .medium))
                    .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            default:
                Image(systemName: fallbackSymbol == "cpu" ? "terminal" : fallbackSymbol)
                    .font(.system(size: size * 0.82, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size, alignment: .center)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityHidden(true)
    }

    // MARK: - Shared Vector Geometry

    static func antigravityArchPath(in rect: CGRect) -> CGPath {
        let w = rect.width
        let h = rect.height
        let path = CGMutablePath()
        // Smooth curved A-arch matching Antigravity's brand mark.
        path.move(to: CGPoint(x: w * 0.14, y: h * 0.87))
        path.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.13),
            control1: CGPoint(x: w * 0.30, y: h * 0.72),
            control2: CGPoint(x: w * 0.35, y: h * 0.13)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.86, y: h * 0.87),
            control1: CGPoint(x: w * 0.65, y: h * 0.13),
            control2: CGPoint(x: w * 0.70, y: h * 0.72)
        )
        path.addQuadCurve(
            to: CGPoint(x: w * 0.75, y: h * 0.87),
            control: CGPoint(x: w * 0.81, y: h * 0.89)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.56),
            control1: CGPoint(x: w * 0.66, y: h * 0.69),
            control2: CGPoint(x: w * 0.60, y: h * 0.56)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.25, y: h * 0.87),
            control1: CGPoint(x: w * 0.40, y: h * 0.56),
            control2: CGPoint(x: w * 0.34, y: h * 0.69)
        )
        path.addQuadCurve(
            to: CGPoint(x: w * 0.14, y: h * 0.87),
            control: CGPoint(x: w * 0.19, y: h * 0.89)
        )
        path.closeSubpath()
        return path
    }

    static func claudeStarburstPaths(in rect: CGRect) -> [CGPath] {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outerR = min(rect.width, rect.height) * 0.46
        let innerR = outerR * 0.20
        let rays = 10
        let halfWidth = 0.14
        var paths: [CGPath] = (0..<rays).map { i in
            let angle = (Double(i) / Double(rays)) * 2.0 * .pi - .pi / 2
            let ray = CGMutablePath()
            ray.move(
                to: CGPoint(
                    x: center.x + CGFloat(cos(angle - halfWidth)) * innerR,
                    y: center.y + CGFloat(sin(angle - halfWidth)) * innerR
                ))
            ray.addLine(
                to: CGPoint(
                    x: center.x + CGFloat(cos(angle)) * outerR,
                    y: center.y + CGFloat(sin(angle)) * outerR
                ))
            ray.addLine(
                to: CGPoint(
                    x: center.x + CGFloat(cos(angle + halfWidth)) * innerR,
                    y: center.y + CGFloat(sin(angle + halfWidth)) * innerR
                ))
            ray.closeSubpath()
            return ray
        }
        let hub = CGRect(
            x: center.x - innerR * 1.15, y: center.y - innerR * 1.15,
            width: innerR * 2.3, height: innerR * 2.3
        )
        paths.append(CGPath(ellipseIn: hub, transform: nil))
        return paths
    }

    static func codexRosettePaths(in rect: CGRect) -> [CGPath] {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let minSide = min(rect.width, rect.height)
        let r = minSide * 0.22
        let orbit = minSide * 0.21
        return (0..<6).map { i in
            let angle = (Double(i) / 6.0) * 2.0 * .pi - .pi / 6
            let cx = center.x + CGFloat(cos(angle)) * orbit
            let cy = center.y + CGFloat(sin(angle)) * orbit
            let petalRect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            return CGPath(roundedRect: petalRect, cornerWidth: r * 0.85, cornerHeight: r * 0.85, transform: nil)
        }
    }

    /// Shared SwiftUI brand mark renderer usable directly on iOS or rasterized
    /// via `ImageRenderer` for AppKit menus on macOS.
    @ViewBuilder
    static func brandView(for kind: String, size: CGFloat, muted: Bool) -> some View {
        Group {
            switch kind {
            case "pi":
                MonogramBadgeIcon(text: "π", size: size, muted: muted)
            case "fx":
                MonogramBadgeIcon(text: "fx", size: size, muted: muted)
            default:
                Canvas { ctx, canvasSize in
                    let rect = CGRect(origin: .zero, size: canvasSize)
                    #if os(macOS)
                        let mutedColor = Color.black
                    #else
                        let mutedColor = Color.secondary
                    #endif
                    switch kind {
                    case "claude":
                        let color = muted ? mutedColor : Color(red: 0.85, green: 0.47, blue: 0.34)
                        for cgPath in Self.claudeStarburstPaths(in: rect) {
                            ctx.fill(Path(cgPath), with: .color(color))
                        }
                    case "codex":
                        let color = muted ? mutedColor : Color.primary.opacity(0.86)
                        let strokeWidth = max(1.15, size * 0.095)
                        for cgPath in Self.codexRosettePaths(in: rect) {
                            ctx.stroke(Path(cgPath), with: .color(color), lineWidth: strokeWidth)
                        }
                    case "antigravity":
                        let path = Path(Self.antigravityArchPath(in: rect))
                        if muted {
                            ctx.fill(path, with: .color(mutedColor))
                        } else {
                            let gradient = Gradient(colors: [
                                Color(red: 0.20, green: 0.71, blue: 0.36),
                                Color(red: 0.99, green: 0.76, blue: 0.06),
                                Color(red: 0.93, green: 0.28, blue: 0.22),
                                Color(red: 0.24, green: 0.53, blue: 0.98),
                            ])
                            ctx.fill(
                                path,
                                with: .linearGradient(
                                    gradient,
                                    startPoint: CGPoint(x: rect.width * 0.18, y: rect.height * 0.15),
                                    endPoint: CGPoint(x: rect.width * 0.82, y: rect.height * 0.88)
                                )
                            )
                        }
                    default:
                        break
                    }
                }
            }
        }
        .frame(width: size, height: size, alignment: .center)
    }
}

// MARK: - Monogram Badge

private struct MonogramBadgeIcon: View {
    let text: String
    let size: CGFloat
    let muted: Bool

    var body: some View {
        #if os(macOS)
            let mutedColor = Color.black
        #else
            let mutedColor = Color.secondary
        #endif
        Text(verbatim: text)
            .font(.system(size: size * 0.76, weight: .bold, design: .rounded))
            .foregroundStyle(muted ? mutedColor : Color.primary)
    }
}
