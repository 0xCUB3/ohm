import AppKit
import Foundation

enum BrowserPlatformUserAgent {
    // MARK: - Static Variables

    private static let safariBundleIdentifier = "com.apple.Safari"
    private static let safariVersionKey = "CFBundleShortVersionString"

    static let applicationName: String? = {
        let safariVersion =
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: safariBundleIdentifier)
            .flatMap(Bundle.init(url:))
            .flatMap { $0.object(forInfoDictionaryKey: safariVersionKey) as? String }
        return applicationName(safariVersion: safariVersion)
    }()

    // MARK: - Actions

    static func applicationName(
        safariVersion: String?,
        fallbackOSVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String {
        let version =
            normalizedSafariVersion(safariVersion)
            ?? "\(fallbackOSVersion.majorVersion).\(fallbackOSVersion.minorVersion)"
        return "Version/\(version) Safari/605.1.15"
    }

    private static func normalizedSafariVersion(_ value: String?) -> String? {
        guard let value else { return nil }
        let version = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !components.isEmpty,
            components.allSatisfy({ component in
                !component.isEmpty && component.allSatisfy(\.isNumber)
            })
        else {
            return nil
        }
        return version
    }
}
