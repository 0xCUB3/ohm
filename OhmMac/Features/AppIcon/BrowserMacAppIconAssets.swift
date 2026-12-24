import AppKit

/// What Ohm and its Dock tile plug-in share about the app's icon.
enum BrowserMacAppIconAssets {
    // MARK: - Static Variables

    static let preferenceDomainKey = "OhmAppIconPreferenceDomain"
    static let changedNotification = Notification.Name("app.ohm.browser.appIconChanged")
    static let systemAppearanceKey = "AppleIconAppearanceTheme"

    /// Such as RegularDark or ClearAutomatic. With none, icons stay light in Dark Mode too.
    private static var systemAppearance: String {
        UserDefaults.standard.string(forKey: systemAppearanceKey) ?? "RegularLight"
    }

    /// Whether icons are Clear or Tinted, which leave no background and take
    /// the system's glass.
    static var usesSystemAppearance: Bool { !systemAppearance.hasPrefix("Regular") }

    // MARK: - Actions - Drawing

    /// The icon on `background`, or nil where Icon Services draws the bundle's
    /// own: for Ember, and in Clear and Tinted.
    @MainActor
    static func image(on background: OhmIconBackground, in bundle: Bundle) -> NSImage? {
        guard background != .ember, !usesSystemAppearance else { return nil }
        let isDark =
            systemAppearance.hasSuffix("Dark")
            || (systemAppearance.hasSuffix("Automatic")
                && UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark")
        guard let image = background.image(dark: isDark, in: bundle) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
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
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(readTheme), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func stop() {
        guard isObserving else { return }
        isObserving = false
        UserDefaults.standard.removeObserver(self, forKeyPath: BrowserMacAppIconAssets.systemAppearanceKey)
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    /// An app in the background hears that the theme changed only once it next
    /// reads it, so read it as the person leaves System Settings.
    @objc private func readTheme() {
        _ = UserDefaults.standard.string(forKey: BrowserMacAppIconAssets.systemAppearanceKey)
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
