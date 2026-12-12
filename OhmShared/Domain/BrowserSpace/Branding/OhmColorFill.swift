import Foundation

struct OhmGradientKind: Hashable, Sendable {
    static let linear = OhmGradientKind(name: "linear", stored: .linear)
    static let radial = OhmGradientKind(name: "radial", stored: .radial)
    static let angular = OhmGradientKind(name: "angular", stored: .angular)

    let name: String
    let stored: SpaceGradientKind

    init(name: String, stored: SpaceGradientKind) {
        self.name = name
        self.stored = stored
    }

    init(_ kind: SpaceGradientKind?) {
        switch kind {
        case .radial: self = .radial
        case .angular: self = .angular
        default: self = .linear
        }
    }
}

struct OhmColorFill: Equatable, Sendable {
    var colors: [BrandColor]
    var kind: OhmGradientKind
    var degrees: Double

    var isGradient: Bool { colors.count > 1 }

    var shaded: OhmColorFill {
        OhmColorFill(
            colors.map { c in
                BrandColor(
                    red: max(0, c.red * 0.85),
                    green: max(0, c.green * 0.85),
                    blue: max(0, c.blue * 0.85),
                    alpha: c.alpha
                )
            },
            kind: kind,
            degrees: degrees
        )
    }

    init(_ color: BrandColor) {
        self.colors = [color]
        self.kind = .linear
        self.degrees = 90
    }

    init(_ colors: [BrandColor], kind: OhmGradientKind = .linear, degrees: Double = 90) {
        self.colors = colors.isEmpty ? [SpaceBranding.fallbackColor] : colors
        self.kind = kind
        self.degrees = degrees
    }

    func blended(toward other: OhmColorFill, by amount: Double) -> OhmColorFill {
        let t = min(max(amount, 0), 1)
        let count = max(colors.count, other.colors.count)
        let mixed = (0..<count).map { idx -> BrandColor in
            let a = colors[min(idx, colors.count - 1)]
            let b = other.colors[min(idx, other.colors.count - 1)]
            return BrandColor(
                red: a.red + (b.red - a.red) * t,
                green: a.green + (b.green - a.green) * t,
                blue: a.blue + (b.blue - a.blue) * t,
                alpha: a.alpha + (b.alpha - a.alpha) * t
            )
        }
        return OhmColorFill(
            mixed,
            kind: t < 0.5 ? kind : other.kind,
            degrees: degrees + (other.degrees - degrees) * t
        )
    }
}
