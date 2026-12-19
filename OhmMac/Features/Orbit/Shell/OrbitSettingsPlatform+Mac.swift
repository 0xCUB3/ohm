import AppKit
import Foundation
import SwiftUI

/// AppKit-backed platform services shared by Settings panes on macOS.
enum OrbitSettingsPlatform {
    // MARK: - Static Variables

    static let applicationDidBecomeActiveNotification = NSApplication.didBecomeActiveNotification
    static let windowBackgroundColor = Color(nsColor: .windowBackgroundColor)
    static let underPageBackgroundColor = Color(nsColor: .underPageBackgroundColor)
    static let controlBackgroundColor = Color(nsColor: .controlBackgroundColor)
    static let separatorColor = Color(nsColor: .separatorColor)

    // MARK: - Actions - Pasteboard & System

    static func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    static func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func openApplePasswordsApp() {
        let passwordsURL = URL(fileURLWithPath: "/System/Applications/Passwords.app")
        guard FileManager.default.fileExists(atPath: passwordsURL.path) else { return }
        NSWorkspace.shared.openApplication(
            at: passwordsURL,
            configuration: NSWorkspace.OpenConfiguration()
        )
    }

    // MARK: - Actions - Appearance

    static func srgbComponents(of color: Color) -> (red: Double, green: Double, blue: Double)? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return (rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
    }

    @MainActor
    static func appIconPreview(
        named name: String,
        custom: BrowserMacCustomAppIcon,
        defaults: UserDefaults
    ) -> Image {
        let image: NSImage
        if name == BrowserMacCustomAppIcon.name, !BrowserMacAppIconAssets.usesSystemAppearance {
            let mode = defaults.string(forKey: BrowserMacAppIconAssets.appearancePreferenceKey)
            let scheme = BrowserMacAppIconAssets.colorScheme(for: BrowserMacAppIconAssets.appearance(named: mode))
            image = custom.image(for: scheme, side: 52)
        } else {
            image =
                BrowserMacAppIconAssets.image(named: name, in: .main, defaults: defaults)
                ?? BrowserMacAppIconAssets.defaultIcon(in: .main)
        }
        return Image(nsImage: image)
    }
}
