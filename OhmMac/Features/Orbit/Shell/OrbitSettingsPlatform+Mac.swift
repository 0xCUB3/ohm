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

    /// Shows a Space's passwords in the Passwords window.
    @MainActor static var openPasswords: (UUID) -> Void = { _ in }

    // MARK: - Actions - Images

    static func image(_ data: Data) -> Image? { NSImage(data: data).map(Image.init(nsImage:)) }

    // MARK: - Actions - Pasteboard & System

    static func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    /// Copies a secret so clipboard managers leave it alone, and takes it back after two minutes unless
    /// something else was copied.
    static func copySecret(_ value: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(value, forType: .string)
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let change = board.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            if board.changeCount == change { board.clearContents() }
        }
    }

    /// Opens a website in Ohm, whatever the default browser is.
    static func openInOhm(_ url: URL) {
        NSWorkspace.shared.open(
            [url], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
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
