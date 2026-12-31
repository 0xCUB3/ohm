import UIKit
import WebKit

/// WebKit fixes the application suffix at creation. Leave the native device and
/// compatibility OS tokens to WebKit in mobile mode, and replace the whole
/// string for desktop requests so the two suffixes can never mix.
struct BrowserPlatformUserAgent {
    // MARK: - Static Variables

    private static let version = ProcessInfo.processInfo.operatingSystemVersion
    private static let safari = "Version/\(version.majorVersion).\(version.minorVersion)"
    static let applicationName = "\(safari) Mobile/15E148 Safari/604.1"
    static let mobile = BrowserPlatformUserAgent(contentMode: .mobile, customUserAgent: nil)
    static let desktop = BrowserPlatformUserAgent(
        contentMode: .desktop,
        customUserAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) \(safari) Safari/605.1.15")

    // MARK: - Variables

    let contentMode: WKWebpagePreferences.ContentMode
    let customUserAgent: String?
    var isDesktop: Bool { contentMode == .desktop }

    // MARK: - Actions

    static func recommended(for idiom: UIUserInterfaceIdiom) -> Self {
        idiom == .pad ? .desktop : .mobile
    }
}
