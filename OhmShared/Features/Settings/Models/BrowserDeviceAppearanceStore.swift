import Foundation
import Observation
import SwiftUI

/// Default mode the center Command Bar opens in when invoked via `⌘K` / `⌘T`.
enum OrbitCommandBarMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case search
    case ask

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: String(localized: "Search")
        case .ask: String(localized: "Ask")
        }
    }

    var toggled: Self {
        self == .search ? .ask : .search
    }
}

/// Minimal device appearance store for Orbit: system/light/dark color scheme,
/// sidebar side preference, default command bar mode, app icon, and Picture-in-Picture frame metrics.
@MainActor
@Observable
final class BrowserDeviceAppearanceStore {
    struct PictureInPictureAppearance: Equatable, Sendable {
        let borderWidth: CGFloat
        let cornerRadius: CGFloat

        var videoCornerRadius: CGFloat { max(0, cornerRadius - borderWidth) }
    }

    static let shared = BrowserDeviceAppearanceStore()
    static let modeKey = "ohm.appearance.mode"
    static let sidebarOnRightKey = "ohm.appearance.sidebarOnRight"
    static let defaultCommandBarModeKey = "ohm.commandBar.defaultMode"

    @ObservationIgnored private let defaults: UserDefaults

    var mode: BrowserAppearanceMode {
        didSet { defaults.set(mode.name, forKey: Self.modeKey) }
    }

    var sidebarOnRight: Bool {
        didSet { defaults.set(sidebarOnRight, forKey: Self.sidebarOnRightKey) }
    }

    var defaultCommandBarMode: OrbitCommandBarMode {
        didSet { defaults.set(defaultCommandBarMode.rawValue, forKey: Self.defaultCommandBarModeKey) }
    }

    /// What the tab of the app's icon lies on. iOS keeps the choice itself.
    var iconBackground: OhmIconBackground {
        didSet {
            #if os(iOS)
                let name = iconBackground == .ember ? nil : iconBackground.name
                guard name != UIApplication.shared.alternateIconName else { return }
                UIApplication.shared.setAlternateIconName(name) { [weak self] error in
                    guard error != nil else { return }
                    Task { @MainActor in self?.iconBackground = .named(UIApplication.shared.alternateIconName) }
                }
            #else
                defaults.set(iconBackground.name, forKey: OhmIconBackground.preferenceKey)
            #endif
        }
    }

    var shownColorScheme: ColorScheme = .light

    var colorScheme: ColorScheme? { mode.colorScheme }
    var preferredColorScheme: ColorScheme? { mode.colorScheme }
    var allowsFloatingSidebar: Bool { true }
    var previewsTabsOnHover: Bool { false }
    var pictureInPictureAppearance: PictureInPictureAppearance {
        PictureInPictureAppearance(borderWidth: 1, cornerRadius: 12)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.mode = BrowserAppearanceMode.named(defaults.string(forKey: Self.modeKey)) ?? .standard
        self.sidebarOnRight = defaults.bool(forKey: Self.sidebarOnRightKey)
        self.defaultCommandBarMode =
            defaults.string(forKey: Self.defaultCommandBarModeKey).flatMap(OrbitCommandBarMode.init(rawValue:))
            ?? .search
        #if os(iOS)
            let icon = UIApplication.shared.alternateIconName
        #else
            let icon = defaults.string(forKey: OhmIconBackground.preferenceKey)
        #endif
        self.iconBackground = .named(icon)
    }

    /// Reads again what another device set.
    func reload() {
        let stored = Self(defaults: defaults)
        if stored.mode != mode { mode = stored.mode }
        if stored.defaultCommandBarMode != defaultCommandBarMode {
            defaultCommandBarMode = stored.defaultCommandBarMode
        }
    }

    func adopt(into core: OhmKernel, environment: BrowserLaunchEnvironment) {
        // Appearance preference stays lightweight and device-local in Orbit.
    }
}
