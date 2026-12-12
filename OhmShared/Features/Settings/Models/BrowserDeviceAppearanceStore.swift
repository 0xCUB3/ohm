import Foundation
import Observation
import SwiftUI

/// Minimal device appearance store for Orbit: system/light/dark color scheme,
/// sidebar side preference, and Picture-in-Picture frame metrics.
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

    @ObservationIgnored private let defaults: UserDefaults

    var mode: BrowserAppearanceMode {
        didSet { defaults.set(mode.name, forKey: Self.modeKey) }
    }

    var sidebarOnRight: Bool {
        didSet { defaults.set(sidebarOnRight, forKey: Self.sidebarOnRightKey) }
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
    }

    func adopt(into core: OhmKernel, environment: BrowserLaunchEnvironment) {
        // Appearance preference stays lightweight and device-local in Orbit.
    }
}
