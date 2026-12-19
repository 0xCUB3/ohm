import SwiftUI

/// Crisp, zero-asset native SwiftUI brand icons for Ohm's CLI harnesses (Claude, Codex,
/// Antigravity, Pi, OpenCode, Cursor, Grok Build, Kiro, Muse Code, fx, Custom ACP).
struct OrbitProviderIcon: View {
    let providerID: String?
    var fallbackSymbol: String = "cpu"
    var size: CGFloat = 15
    var muted: Bool = false

    private var canonical: String {
        let lower = (providerID ?? "").lowercased()
        if lower.hasPrefix("claude") { return "claude" }
        if lower.hasPrefix("codex") || lower.contains("openai") || lower.contains("gpt") { return "codex" }
        if lower.hasPrefix("antigravity") || lower.hasPrefix("agy") || lower.contains("gemini") || lower == "acp" {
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

    var body: some View {
        Group {
            switch canonical {
            case "claude":
                ClaudeStarburstIcon(size: size, muted: muted)
            case "codex":
                CodexKnotIcon(size: size, muted: muted)
            case "antigravity":
                AntigravityChevronIcon(size: size, muted: muted)
            case "pi":
                MonogramBadgeIcon(text: "π", tint: Color(red: 0.05, green: 0.65, blue: 0.91), size: size, muted: muted)
            case "opencode":
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: size * 0.72, weight: .semibold))
                    .foregroundStyle(
                        muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(red: 0.39, green: 0.40, blue: 0.95)))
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
                    .foregroundStyle(
                        muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(red: 0.49, green: 0.23, blue: 0.93)))
            case "muse":
                Image(systemName: "wand.and.stars")
                    .font(.system(size: size * 0.80, weight: .medium))
                    .foregroundStyle(
                        muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(red: 0.93, green: 0.28, blue: 0.60)))
            case "fx":
                MonogramBadgeIcon(text: "fx", tint: Color(red: 0.55, green: 0.36, blue: 0.96), size: size, muted: muted)
            default:
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.85, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size, alignment: .center)
        .accessibilityHidden(true)
    }
}

/// Anthropic Claude warm terracotta 10-ray starburst.
private struct ClaudeStarburstIcon: View {
    let size: CGFloat
    let muted: Bool

    var body: some View {
        Canvas { ctx, canvasSize in
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let outerR = min(canvasSize.width, canvasSize.height) * 0.46
            let innerR = outerR * 0.20
            let rays = 10
            let color = muted ? Color.secondary : Color(red: 0.85, green: 0.47, blue: 0.34)

            for i in 0..<rays {
                let angle = (Double(i) / Double(rays)) * 2.0 * .pi - .pi / 2
                let halfWidth = 0.14
                var path = Path()
                path.move(
                    to: CGPoint(
                        x: center.x + CGFloat(cos(angle - halfWidth)) * innerR,
                        y: center.y + CGFloat(sin(angle - halfWidth)) * innerR
                    ))
                path.addLine(
                    to: CGPoint(
                        x: center.x + CGFloat(cos(angle)) * outerR,
                        y: center.y + CGFloat(sin(angle)) * outerR
                    ))
                path.addLine(
                    to: CGPoint(
                        x: center.x + CGFloat(cos(angle + halfWidth)) * innerR,
                        y: center.y + CGFloat(sin(angle + halfWidth)) * innerR
                    ))
                path.closeSubpath()
                ctx.fill(path, with: .color(color))
            }
            let hub = CGRect(
                x: center.x - innerR * 1.15, y: center.y - innerR * 1.15, width: innerR * 2.3, height: innerR * 2.3)
            ctx.fill(Path(ellipseIn: hub), with: .color(color))
        }
    }
}

/// OpenAI / Codex geometric 6-petal rosette mark.
private struct CodexKnotIcon: View {
    let size: CGFloat
    let muted: Bool

    var body: some View {
        Canvas { ctx, canvasSize in
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let r = min(canvasSize.width, canvasSize.height) * 0.25
            let orbit = min(canvasSize.width, canvasSize.height) * 0.20
            let strokeWidth = max(1.15, size * 0.095)
            let color = muted ? Color.secondary : Color.primary.opacity(0.86)

            for i in 0..<6 {
                let angle = (Double(i) / 6.0) * 2.0 * .pi - .pi / 6
                let cx = center.x + CGFloat(cos(angle)) * orbit
                let cy = center.y + CGFloat(sin(angle)) * orbit
                let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                let path = Path(roundedRect: rect, cornerRadius: r * 0.85)
                ctx.stroke(path, with: .color(color), lineWidth: strokeWidth)
            }
        }
    }
}

/// Antigravity multicolor A-chevron prism mark.
private struct AntigravityChevronIcon: View {
    let size: CGFloat
    let muted: Bool

    var body: some View {
        Canvas { ctx, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            var path = Path()
            path.move(to: CGPoint(x: w * 0.16, y: h * 0.84))
            path.addQuadCurve(
                to: CGPoint(x: w * 0.50, y: h * 0.14),
                control: CGPoint(x: w * 0.34, y: h * 0.28)
            )
            path.addQuadCurve(
                to: CGPoint(x: w * 0.84, y: h * 0.84),
                control: CGPoint(x: w * 0.66, y: h * 0.28)
            )
            path.addQuadCurve(
                to: CGPoint(x: w * 0.50, y: h * 0.58),
                control: CGPoint(x: w * 0.66, y: h * 0.62)
            )
            path.addQuadCurve(
                to: CGPoint(x: w * 0.16, y: h * 0.84),
                control: CGPoint(x: w * 0.34, y: h * 0.62)
            )
            path.closeSubpath()

            if muted {
                ctx.fill(path, with: .color(.secondary))
            } else {
                let gradient = Gradient(colors: [
                    Color(red: 0.26, green: 0.52, blue: 0.96),
                    Color(red: 0.20, green: 0.66, blue: 0.33),
                    Color(red: 0.98, green: 0.74, blue: 0.02),
                    Color(red: 0.92, green: 0.26, blue: 0.21),
                ])
                ctx.fill(
                    path,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: w * 0.15, y: h * 0.15),
                        endPoint: CGPoint(x: w * 0.85, y: h * 0.85)
                    )
                )
            }
        }
    }
}

private struct MonogramBadgeIcon: View {
    let text: String
    let tint: Color
    let size: CGFloat
    let muted: Bool

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: size * 0.76, weight: .bold, design: .rounded))
            .foregroundStyle(muted ? Color.secondary : tint)
    }
}
