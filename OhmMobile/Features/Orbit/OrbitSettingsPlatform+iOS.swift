import UIKit

/// UIKit-backed platform services shared by Settings panes on iOS and iPadOS.
enum OrbitSettingsPlatform {
    // MARK: - Actions - Pasteboard

    static func copyToPasteboard(_ value: String) {
        UIPasteboard.general.string = value
    }
}
