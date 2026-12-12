import CoreGraphics

/// Leading or trailing icon edge on a button or pill, used for optical horizontal padding balance.
public enum OhmOpticalIconEdge: Sendable, Equatable {
    case none
    case leading
    case trailing
}

/// Platform-agnostic optical geometry math shared by macOS, iOS, and iPadOS.
///
/// Encodes three design-engineering laws:
/// 1. 3-step nested corner radius (concentric minus border width, floored at R/2,
///    easing smoothly back to `own` as edge distance moves from R to 2R).
/// 2. Optical icon-button padding (+2 pt bias toward the text side to counter
///    the icon bounding box's internal air).
/// 3. Optical ink-box vertical padding (subtracting cap-height ascender air and
///    alphabetic descender air so card padding measures evenly to the ink).
public enum OhmOpticalMath {
    /// Computes the optical corner radius of a child nested inside a rounded container.
    ///
    /// - Parameters:
    ///   - outer: Outer container's corner radius `R`.
    ///   - padding: Distance between the outer container's inner border edge and the child's outer edge.
    ///   - border: Outer container's border stroke width `b` (defaults to `0`).
    ///   - own: The child's natural standalone corner radius when far from the outer edge (defaults to `outer`).
    public static func nestedRadius(
        outer: CGFloat,
        padding: CGFloat,
        border: CGFloat = 0,
        own: CGFloat? = nil
    ) -> CGFloat {
        let targetOwn = max(0, own ?? outer)
        guard outer > 0 else { return targetOwn }
        let distance = max(0, padding + border)
        let halfOuter = outer / 2

        // Step 1 & 2: Share the center (counting border width) down to half the outer radius.
        if distance <= halfOuter {
            return max(0, outer - distance)
        }
        // Step 3a: Floor at R/2 while edges move from R/2 to R so corners never collapse sharp.
        if distance <= outer {
            return halfOuter
        }
        // Step 3b: Ease back linearly from R/2 to the child's own radius between R and 2R.
        if distance < outer * 2 {
            let progress = (distance - outer) / outer
            return halfOuter + (targetOwn - halfOuter) * progress
        }
        return targetOwn
    }

    /// Balances horizontal button padding optically when a button pairs an icon with text.
    /// Gives the text side `+2 pt` relative to the icon side (keeping total width crisp).
    public static func opticalHorizontalPadding(
        base: CGFloat,
        iconEdge: OhmOpticalIconEdge,
        bias: CGFloat = 2
    ) -> (leading: CGFloat, trailing: CGFloat) {
        let half = bias / 2
        switch iconEdge {
        case .none:
            return (base, base)
        case .leading:
            return (max(0, base - half), base + half)
        case .trailing:
            return (base + half, max(0, base - half))
        }
    }

    /// Trims vertical card padding by the invisible font air above cap-height (`topAir`)
    /// and below the alphabetic baseline (`bottomAir`), snapping to half-point Retina increments.
    public static func opticalVerticalPadding(
        base: CGFloat,
        topAscender: CGFloat,
        topCapHeight: CGFloat,
        bottomDescender: CGFloat
    ) -> (top: CGFloat, bottom: CGFloat) {
        let topAir = max(0, topAscender - topCapHeight)
        let bottomAir = max(0, -bottomDescender)
        let snap: (CGFloat) -> CGFloat = { ($0 * 2).rounded() / 2 }
        return (
            top: max(0, snap(base - topAir)),
            bottom: max(0, snap(base - bottomAir))
        )
    }

    /// Pill-button horizontal padding using π area compensation (`r * (1 - π/4) * (r / pillRadius)`).
    /// - Text ends gain the exact area stolen by the curved corner so optical space matches `px`.
    /// - Icon ends sit at `py` so the icon is concentric all around inside the rounded cap.
    public static func pillHorizontalPadding(
        py: CGFloat,
        px: CGFloat,
        radius: CGFloat,
        pillRadius: CGFloat,
        iconEdge: OhmOpticalIconEdge = .none
    ) -> (leading: CGFloat, trailing: CGFloat) {
        let clampedR = max(0, min(radius, pillRadius))
        let ratio = pillRadius > 0 ? (clampedR / pillRadius) : 0
        let piCompensation = clampedR * (1 - .pi / 4) * ratio
        let snap: (CGFloat) -> CGFloat = { ($0 * 2).rounded() / 2 }
        let textEnd = snap(px + piCompensation)
        let iconEnd = snap(min(px, max(py, px - 2)))
        switch iconEdge {
        case .none:
            return (textEnd, textEnd)
        case .leading:
            return (iconEnd, textEnd)
        case .trailing:
            return (textEnd, iconEnd)
        }
    }

    /// Visual center-of-mass nudge for asymmetric SF Symbols so they sit optically centered
    /// inside circular and square icon buttons rather than box-centered.
    public static func symbolOpticalOffset(for symbolName: String) -> CGPoint {
        switch symbolName {
        case "play.fill", "play":
            return CGPoint(x: 0.75, y: 0)
        case "square.and.pencil":
            return CGPoint(x: 0.5, y: -0.5)
        case "trash", "trash.fill":
            return CGPoint(x: 0, y: -0.25)
        case "paperplane", "paperplane.fill":
            return CGPoint(x: -0.5, y: 0.5)
        case "chevron.left":
            return CGPoint(x: -0.5, y: 0)
        case "chevron.right":
            return CGPoint(x: 0.5, y: 0)
        default:
            return .zero
        }
    }
}
