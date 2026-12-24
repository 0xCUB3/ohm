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
}
