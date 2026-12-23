import Foundation

/// What the tab in Ohm's icon lies on: a background Ohm ships, or on the Mac
/// a color of the person's own. `Scripts/render-app-icons.swift` makes the
/// shipped ones into icons, so run it after changing them.
struct OhmIconBackground: Hashable, Sendable {
    // MARK: - Static Variables

    static let ember = OhmIconBackground("Ohm", "Ember", [0.46, 0.17, 0.10], tab: [1, 0.70, 0.56])
    static let all = [
        ember,
        OhmIconBackground("OhmOchre", "Ochre", [0.47, 0.31, 0.05], tab: [1, 0.84, 0.48]),
        OhmIconBackground("OhmForest", "Forest", [0.10, 0.30, 0.17], tab: [0.62, 0.92, 0.66]),
        OhmIconBackground("OhmTeal", "Teal", [0.04, 0.33, 0.31], tab: [0.52, 0.92, 0.86]),
        OhmIconBackground("OhmIndigo", "Indigo", [0.22, 0.20, 0.50], tab: [0.74, 0.74, 1]),
        OhmIconBackground("OhmPlum", "Plum", [0.33, 0.12, 0.33], tab: [0.95, 0.68, 0.95]),
        OhmIconBackground("OhmWine", "Wine", [0.40, 0.08, 0.17], tab: [1, 0.66, 0.72]),
        OhmIconBackground("OhmGraphite", "Graphite", [0.13, 0.13, 0.15], tab: [0.86, 0.87, 0.90]),
    ]
    static let preferenceKey = "ohm.appearance.appIcon"
    /// How bright a background can be with the white tab still clear on it.
    private static let brightestGround = 0.55

    // MARK: - Variables

    /// The shipped icon's name, or the color's spelling, such as #752B1A.
    let name: String
    let title: LocalizedStringResource
    /// In sRGB, as picked.
    let color: SIMD3<Double>
    /// What the tab wears on a dark icon, whose background is the system's.
    let tab: SIMD3<Double>

    /// The color as the icon wears it, darkened where the tab would be lost.
    var ground: SIMD3<Double> {
        let brightness = (color * SIMD3(0.2126, 0.7152, 0.0722)).sum()
        return color * min(1, Self.brightestGround / max(brightness, 0.01))
    }

    // MARK: - Initializers

    private init(_ name: String, _ title: LocalizedStringResource, _ color: SIMD3<Double>, tab: SIMD3<Double>) {
        self.name = name
        self.title = title
        self.color = color
        self.tab = tab
    }

    init(color: SIMD3<Double>) {
        let bytes = (color.clamped(lowerBound: .zero, upperBound: .one) * 255).rounded(.toNearestOrAwayFromZero)
        name = String(format: "#%02X%02X%02X", Int(bytes.x), Int(bytes.y), Int(bytes.z))
        title = "Color"
        self.color = bytes / 255
        // As pale beside its background as the shipped ones are.
        tab = bytes.max() > 0 ? 0.5 + 0.5 * bytes / bytes.max() : .one
    }

    // MARK: - Actions - Lookup

    /// The background kept as `name`, or Ember when there is none or Ohm no
    /// longer ships it.
    static func named(_ name: String?) -> OhmIconBackground {
        if let shipped = all.first(where: { $0.name == name }) { return shipped }
        guard let name, name.count == 7, name.hasPrefix("#"), let hex = Int(name.dropFirst(), radix: 16) else {
            return ember
        }
        return OhmIconBackground(color: SIMD3(Double(hex >> 16), Double(hex >> 8 & 255), Double(hex & 255)) / 255)
    }
}

// MARK: - Hashable

extension OhmIconBackground {
    static func == (lhs: OhmIconBackground, rhs: OhmIconBackground) -> Bool {
        lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }
}
