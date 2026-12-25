import Foundation
import UIKit

enum BrowserPlatformUserAgent {
    // MARK: - Static Variables

    @MainActor
    static let applicationName: String? = applicationName(
        version: ProcessInfo.processInfo.operatingSystemVersion,
        idiom: UIDevice.current.userInterfaceIdiom
    )

    // MARK: - Actions

    static func applicationName(
        version: OperatingSystemVersion,
        idiom: UIUserInterfaceIdiom,
        isMobileContentMode: Bool = false
    ) -> String {
        let safariVersion = "\(version.majorVersion).\(version.minorVersion)"
        if idiom == .phone || (idiom == .pad && isMobileContentMode) {
            return "Version/\(safariVersion) Mobile/15E148 Safari/604.1"
        }
        return "Version/\(safariVersion) Safari/605.1.15"
    }
}
