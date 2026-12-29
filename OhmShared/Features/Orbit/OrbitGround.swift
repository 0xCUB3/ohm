import SwiftUI

/// Neutral raised and flyout grounds shared across Mac, iPad, and iPhone.
enum OrbitGround {
    // MARK: - Static Variables

    static func raised(for colorScheme: ColorScheme) -> Color {
        #if os(macOS)
            colorScheme == .dark ? Color(red: 0x2B / 255, green: 0x2B / 255, blue: 0x2B / 255) : Color.white
        #else
            colorScheme == .dark ? Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255) : Color.white
        #endif
    }

    static func popover(for colorScheme: ColorScheme) -> Color {
        #if os(macOS)
            colorScheme == .dark ? Color(red: 0x1E / 255, green: 0x1E / 255, blue: 0x1E / 255) : Color.white
        #else
            colorScheme == .dark ? Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255) : Color.white
        #endif
    }
}

extension EnvironmentValues {
    /// The active accent color on the current platform, set once at the iOS root and its sheets.
    @Entry var ohmAccent: Color = .accentColor
}
