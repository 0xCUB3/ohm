import Foundation

/// The three stops of the folded omega. Keep the original keys so saved
/// colors work in both the app and the Dock plug-in after an upgrade.
struct BrowserMacCustomAppIcon: Codable, Hashable, Sendable {
    // MARK: - Static Variables

    /// The name the icon choice keeps for this icon, beside the houses'.
    static let name = "OhmCustom"
    /// Where the colors are kept, in the icon choice's own defaults.
    static let preferenceKey = "ohm.appearance.appIcon.custom"

    static let standard = BrowserMacCustomAppIcon(
        colors: Face(
            top: Swatch(red: 1, green: 0.592, blue: 0.11),
            middle: Swatch(red: 0.925, green: 0.082, blue: 0.224),
            bottom: Swatch(red: 1, green: 0.388, blue: 0.133)))

    // MARK: - Types

    /// A color in sRGB, each component from 0 to 1.
    struct Swatch: Codable, Hashable, Sendable {
        var red: Double
        var green: Double
        var blue: Double

        /// Leave enough contrast for very pale or very dark picks on either tile.
        func fitted(dark: Bool) -> Swatch {
            let brightness = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            let amount =
                dark
                ? max(0, (0.42 - brightness) / max(1 - brightness, 0.01))
                : max(0, (brightness - 0.72) / max(brightness, 0.01))
            let target = dark ? 1.0 : 0.0
            func mix(_ component: Double) -> Double { component + (target - component) * amount }
            return Swatch(red: mix(red), green: mix(green), blue: mix(blue))
        }
    }

    /// The crown, the arch ends and the two folded tips.
    struct Face: Codable, Hashable, Sendable {
        var top: Swatch
        var middle: Swatch
        var bottom: Swatch
    }

    // MARK: - Variables

    /// The original colors before adjusting them for contrast.
    let picked: Face
    let light: Face
    let dark: Face

    // MARK: - Initializers

    init(colors: Face) {
        picked = colors
        func fitted(dark: Bool) -> Face {
            Face(
                top: colors.top.fitted(dark: dark), middle: colors.middle.fitted(dark: dark),
                bottom: colors.bottom.fitted(dark: dark))
        }
        light = fitted(dark: false)
        dark = fitted(dark: true)
    }

    // MARK: - Actions - Persistence

    /// The icon kept in `defaults`, or nil when there is none or it can't be
    /// read. One kept with fields this icon no longer has, such as the
    /// harmony an earlier build kept, keeps the same colors.
    static func stored(in defaults: UserDefaults) -> BrowserMacCustomAppIcon? {
        decoded(from: defaults.data(forKey: preferenceKey))
    }

    /// The icon `data` holds, as `store(in:)` writes it.
    static func decoded(from data: Data?) -> BrowserMacCustomAppIcon? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(BrowserMacCustomAppIcon.self, from: data)
    }

    /// Keeps the icon in `defaults`, where the Dock tile plug-in reads it.
    func store(in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.preferenceKey)
    }

    /// Forgets the icon kept in `defaults`, so the next one starts from
    /// Ohm's own colors.
    static func forget(in defaults: UserDefaults) {
        defaults.removeObject(forKey: preferenceKey)
    }
}
