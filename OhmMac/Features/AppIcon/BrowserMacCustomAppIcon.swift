import Foundation

/// Ohm's icon in colors a person picked: its three banners, top to bottom,
/// as picked and as they lie on Ohm's light and dark tiles. Ohm draws it
/// while it runs and the Dock tile plug-in draws it while Ohm is closed, so
/// it keeps the colors for both tiles rather than working them out, which the
/// plug-in has no color science for. Both are always worked out again from
/// the picked colors, so fitting them never wears the picks down.
struct BrowserMacCustomAppIcon: Codable, Hashable, Sendable {
    // MARK: - Static Variables

    /// The name the icon choice keeps for this icon, beside the houses'.
    static let name = "OhmCustom"
    /// Where the colors are kept, in the icon choice's own defaults.
    static let preferenceKey = "ohm.appearance.appIcon.custom"

    // MARK: - Types

    /// A banner's color in sRGB, each component from 0 to 1.
    struct Swatch: Codable, Hashable, Sendable {
        var red: Double
        var green: Double
        var blue: Double
    }

    /// The banners' colors on one tile, top to bottom.
    struct Face: Codable, Hashable, Sendable {
        var top: Swatch
        var middle: Swatch
        var bottom: Swatch
    }

    // MARK: - Variables

    /// The banners' colors as the person picked them.
    let picked: Face
    let light: Face
    let dark: Face

    // MARK: - Actions - Persistence

    /// The icon kept in `defaults`, or nil when there is none or it can't be
    /// read. One kept with fields this icon no longer has, such as the
    /// harmony an earlier build kept, reads as the same banners.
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
    /// Ohm's own banners.
    static func forget(in defaults: UserDefaults) {
        defaults.removeObject(forKey: preferenceKey)
    }
}
