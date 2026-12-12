import AppKit
import SwiftUI

/// Shared by Ohm and its Dock tile plug-in. Palette choices never write system appearance preferences.
enum BrowserMacAppIconAssets {
    static let preferenceKey = "ohm.appearance.appIcon"
    /// Whether every icon follows the system's appearance or keeps to its
    /// light or dark artwork, kept beside the icon choice.
    static let appearancePreferenceKey = "ohm.appearance.appIconAppearance"
    static let preferenceDomainKey = "OhmAppIconPreferenceDomain"
    static let changedNotification = Notification.Name("app.ohm.browser.appIconChanged")
    static let systemAppearanceKey = "AppleIconAppearanceTheme"
    /// The name of the app's own icon's exports, `OhmDockLight` and
    /// `OhmDockDark`.
    private static let ownIconName = "Ohm"

    static var usesSystemAppearance: Bool {
        let theme = UserDefaults.standard.string(forKey: systemAppearanceKey)?.lowercased() ?? ""
        return theme.contains("clear") || theme.contains("tinted") || theme.contains("mono")
    }

    /// The palette images already loaded, by bundle and resource. Settings
    /// asks for every one on each layout pass of its icon grid.
    @MainActor private static var loadedImages: [String: NSImage] = [:]
    @MainActor private static var cachedDefaultIcons: [String: NSImage] = [:]

    @MainActor
    static func defaultIcon(in bundle: Bundle) -> NSImage {
        let key = bundle.bundlePath
        if let cached = cachedDefaultIcons[key] { return cached }
        let image = NSWorkspace.shared.icon(forFile: key)
        cachedDefaultIcons[key] = image
        return image
    }

    @MainActor
    static func invalidateSystemAppearanceCache() {
        cachedDefaultIcons.removeAll(keepingCapacity: true)
    }

    /// The icon `name` names, in the appearance kept in `defaults`, the icon
    /// choice's own: following the system's, or kept light or dark. The
    /// custom icon is drawn from the colors kept there too; the houses'
    /// icons, and Ohm's own when it keeps to one appearance, are their
    /// finished exports. Nil when Icon Services should draw Ohm's own icon.
    @MainActor
    static func image(named name: String, in bundle: Bundle, defaults: UserDefaults) -> NSImage? {
        let appearance = self.appearance(named: defaults.string(forKey: appearancePreferenceKey))
        if name.isEmpty, appearance.colorScheme == nil { return nil }
        let resource = name.isEmpty ? ownIconName : name
        guard isValidPaletteIconName(resource) else { return nil }
        let custom = name == BrowserMacCustomAppIcon.name ? BrowserMacCustomAppIcon.stored(in: defaults) : nil
        guard custom != nil || loadedImage(resource + "DockLight", in: bundle) != nil else { return nil }
        let theme = UserDefaults.standard.string(forKey: systemAppearanceKey)?.lowercased() ?? ""
        // All palette variants deliberately share their monochrome layers. Let Icon
        // Services render Clear and Tinted, including the system's glass treatment.
        if theme.contains("clear") || theme.contains("tinted") || theme.contains("mono") {
            return defaultIcon(in: bundle)
        }
        let colorScheme = colorScheme(for: appearance)
        if let custom { return custom.image(for: colorScheme) }
        // Both exports contain the same macOS margin and explicit 1x/2x images.
        // Use the finished artwork directly in the Dock and settings selector.
        return loadedImage(resource + (colorScheme == .dark ? "DockDark" : "DockLight"), in: bundle)
    }

    /// Whether every icon shows as on a light or a dark Dock in
    /// `appearance`: as kept, or as the system's icon theme is, or as the
    /// application's appearance is when the theme names neither.
    @MainActor
    static func colorScheme(for appearance: BrowserAppearanceMode) -> ColorScheme {
        if let colorScheme = appearance.colorScheme { return colorScheme }
        let theme = UserDefaults.standard.string(forKey: systemAppearanceKey)?.lowercased() ?? ""
        let systemIsDark =
            theme.contains("dark")
            || (!theme.contains("light")
                && NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        return systemIsDark ? .dark : .light
    }

    /// The appearance every icon takes for the kept `name`: the system's
    /// when none is kept or it names none.
    static func appearance(named name: String?) -> BrowserAppearanceMode {
        BrowserAppearanceMode.named(name) ?? .standard
    }

    private static func isValidPaletteIconName(_ name: String) -> Bool {
        guard name != ownIconName else { return true }
        guard name.hasPrefix("Ohm") else { return false }
        let suffix = name.dropFirst(5)
        guard let first = suffix.first, first.isASCII, first.isUppercase else { return false }
        let tail = suffix.dropFirst()
        guard (1...20).contains(tail.count) else { return false }
        return tail.allSatisfy { $0.isASCII && $0.isLowercase }
    }

    @MainActor
    private static func loadedImage(_ resource: String, in bundle: Bundle) -> NSImage? {
        let key = bundle.bundlePath + "/" + resource
        if let image = loadedImages[key] { return image }
        let image = bundle.image(forResource: NSImage.Name(resource))
        loadedImages[key] = image
        return image
    }
}

/// UserDefaults observes the icon preference across processes; the theme notification
/// also covers automatic light/dark transitions. Each owner explicitly stops observing.
@MainActor
final class BrowserMacAppIconAppearanceObserver: NSObject {
    private let changed: () -> Void
    private var isObserving = true

    init(changed: @escaping () -> Void) {
        self.changed = changed
        super.init()
        UserDefaults.standard.addObserver(
            self, forKeyPath: BrowserMacAppIconAssets.systemAppearanceKey,
            options: [], context: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(themeChanged),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    func stop() {
        guard isObserving else { return }
        isObserving = false
        UserDefaults.standard.removeObserver(self, forKeyPath: BrowserMacAppIconAssets.systemAppearanceKey)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    override nonisolated func observeValue(
        forKeyPath keyPath: String?, of object: Any?,
        change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor [weak self] in self?.changed() }
    }

    @objc nonisolated private func themeChanged() {
        Task { @MainActor [weak self] in self?.changed() }
    }
}
