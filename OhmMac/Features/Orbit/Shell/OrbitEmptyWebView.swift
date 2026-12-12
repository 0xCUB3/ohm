import SwiftUI

/// Orbit's signature empty / zero-tab canvas: a deeply blurred frosted sheet
/// letting the desktop wallpaper glow softly through, centered on a single
/// monochrome Ohm emblem watermark (~92 pt, ~20% opacity).
///
/// Clicking anywhere opens the Command Palette.
struct OrbitEmptyWebView: View {
    let onOpenCommandPalette: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                (colorScheme == .dark
                    ? Color(red: 34 / 255, green: 34 / 255, blue: 38 / 255)
                    : Color(red: 249 / 255, green: 248 / 255, blue: 246 / 255))
            } else {
                // Distinct `.hudWindow` behind-window card without an opaque double-veil
                // so the rounded empty canvas catches a crisp, luminous edge against chrome.
                OrbitVisualEffectRepresentable(
                    material: .hudWindow,
                    blendingMode: .behindWindow,
                    state: .active
                )
                if colorScheme == .dark {
                    Color(red: 0.05, green: 0.05, blue: 0.07).opacity(0.34)
                }
            }

            OrbitOhmEmblemShape()
                .stroke(
                    OrbitTokens.primaryInk(for: colorScheme).opacity(colorScheme == .dark ? 0.24 : 0.20),
                    style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 92, height: 92)
                .blendMode(colorScheme == .dark ? .plusLighter : .multiply)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                .strokeBorder(
                    OrbitTokens.windowSpecularRim(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.72),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        }
        .shadow(color: OrbitTokens.webCardShadow(for: colorScheme), radius: 4, y: 1)
        .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
        .onTapGesture {
            onOpenCommandPalette()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Empty page")
        .accessibilityHint("Click to open the command palette")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("orbit-empty-canvas")
    }
}

/// Precision minimalist monochrome Ohm (`Ω`) geometric watermark.
struct OrbitOhmEmblemShape: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let originX = rect.midX - side / 2
        let originY = rect.midY - side / 2
        let p: (CGFloat, CGFloat) -> CGPoint = { x, y in
            CGPoint(x: originX + x * side, y: originY + y * side)
        }

        let center = p(0.50, 0.44)
        let radius = side * 0.34
        let baselineY = originY + side * 0.84

        var path = Path()
        // Left foot rising into the open Ohm arc and descending to the right foot.
        path.move(to: p(0.14, 0.84))
        path.addLine(to: p(0.36, 0.84))

        let startAngle = Angle.degrees(124)
        let endAngle = Angle.degrees(56)
        let leftArcPoint = CGPoint(
            x: center.x + cos(startAngle.radians) * radius,
            y: center.y + sin(startAngle.radians) * radius
        )
        path.addQuadCurve(
            to: leftArcPoint,
            control: CGPoint(x: p(0.36, 0.84).x, y: (baselineY + leftArcPoint.y) * 0.52)
        )

        path.addArc(
            center: center,
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )

        let rightArcPoint = CGPoint(
            x: center.x + cos(endAngle.radians) * radius,
            y: center.y + sin(endAngle.radians) * radius
        )
        path.addQuadCurve(
            to: p(0.64, 0.84),
            control: CGPoint(x: p(0.64, 0.84).x, y: (baselineY + rightArcPoint.y) * 0.52)
        )
        path.addLine(to: p(0.86, 0.84))
        return path
    }
}
