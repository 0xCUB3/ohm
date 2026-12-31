import UIKit
import WebKit

enum BrowserPlatformUserAgent {
    // MARK: - Static Variables

    private static let version = ProcessInfo.processInfo.operatingSystemVersion
    private static let safari = "Version/\(version.majorVersion).\(version.minorVersion)"
    private static let mobile = "\(safari) Mobile/15E148 Safari/604.1"
    private static let desktop = "\(safari) Safari/605.1.15"
    @MainActor static let applicationName = applicationName(for: UIDevice.current.userInterfaceIdiom)

    // MARK: - Actions

    static func applicationName(for idiom: UIUserInterfaceIdiom) -> String {
        idiom == .pad ? desktop : mobile
    }

    /// WebKit fixes the application suffix at creation. Override the entire
    /// string only for an explicit request, using Safari's compatibility OS.
    static func customUserAgent(for mode: WKWebpagePreferences.ContentMode, idiom: UIUserInterfaceIdiom) -> String? {
        let device: String
        switch mode {
        case .desktop: device = "Macintosh; Intel Mac OS X 10_15_7"
        case .mobile:
            device = idiom == .pad ? "iPad; CPU OS 18_7 like Mac OS X" : "iPhone; CPU iPhone OS 18_7 like Mac OS X"
        default: return nil
        }
        return "Mozilla/5.0 (\(device)) AppleWebKit/605.1.15 (KHTML, like Gecko) \(mode == .desktop ? desktop : mobile)"
    }
}
