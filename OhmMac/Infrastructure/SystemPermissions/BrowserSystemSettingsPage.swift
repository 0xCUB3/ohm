import Foundation

/// Where System Settings shows a permission macOS keeps for Ohm.
enum BrowserSystemSettingsPage {
    static let camera = url("com.apple.preference.security?Privacy_Camera")
    static let microphone = url("com.apple.preference.security?Privacy_Microphone")
    static let location = url("com.apple.preference.security?Privacy_LocationServices")
    static let notifications = url(
        "com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? ProductIdentity.bundleIdentifier)"
    )
    static let files = url("com.apple.preference.security?Privacy_FilesAndFolders")

    private static func url(_ pane: String) -> URL? { URL(string: "x-apple.systempreferences:\(pane)") }
}
