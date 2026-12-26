import Foundation

/// Where System Settings shows a permission macOS keeps for Ohm.
enum BrowserSystemSettingsPage {
    // MARK: - Static Variables

    static let camera = url("com.apple.preference.security?Privacy_Camera")
    static let microphone = url("com.apple.preference.security?Privacy_Microphone")
    static let location = url("com.apple.preference.security?Privacy_LocationServices")
    static let notifications = url(
        "com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? ProductIdentity.bundleIdentifier)"
    )
    static let files = url("com.apple.preference.security?Privacy_FilesAndFolders")
    static let fullDiskAccess = url("com.apple.preference.security?Privacy_AllFiles")
    static let localNetwork = url("com.apple.preference.security?Privacy_LocalNetwork")
    static let defaultBrowser = url("com.apple.Desktop-Settings.extension")
    static let privacyAndSecurity = url("com.apple.preference.security?Privacy")

    // MARK: - Actions - URLs

    private static func url(_ pane: String) -> URL? { URL(string: "x-apple.systempreferences:\(pane)") }
}
