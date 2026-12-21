import AppKit
import Foundation
import SwiftUI

/// AppKit-backed platform services shared by Settings panes on macOS.
enum OrbitSettingsPlatform {
    // MARK: - Static Variables

    static let applicationDidBecomeActiveNotification = NSApplication.didBecomeActiveNotification
    static let windowBackgroundColor = Color(nsColor: .windowBackgroundColor)
    static let underPageBackgroundColor = Color(nsColor: .underPageBackgroundColor)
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
}
